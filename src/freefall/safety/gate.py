"""Safety gate: allow / confirm / deny every command before it runs.

Order of checks:
1. Hard deny rules (dangerous shell text, typing into a terminal like `sudo`),
   also across consecutive `type` lines ("su" then "do rm -rf /").
2. Always-confirm rules (key combos that close, send, delete or quit; typed
   text with a line break, which acts like Return; risky shell text).
3. Decider `risk` score for mutating commands, with a timeout. A configured
   decider that is slow, fails or gives no score fails closed: confirm.
   Without a decider the offline heuristic answers.
A low risk score never overrides rules 1-2.

In dry-run nothing is injected, so `confirm` verdicts are reported as
"would ask" and the run continues. In live mode the user is asked in the
terminal and a missing answer counts as "no".
"""
from __future__ import annotations

import asyncio
import re
import time
from dataclasses import dataclass
from typing import Awaitable, Callable

from ..commands import ELEMENT_VERBS, Command, describe_command, element_text
from ..decide import base as q
from ..decide.base import Answer, Decider
from ..decide.local import LocalDecider
from ..types import Frame

DENY_TEXT = re.compile(
    r"(rm\s+-[a-z]*r[a-z]*f|rm\s+-[a-z]*f[a-z]*r|rm\s+(-\w+\s+)*-[a-z]*r\b[^;&|\n]*\s-[a-z]*f|"
    r"rm\s+(-\w+\s+)*-[a-z]*f\b[^;&|\n]*\s-[a-z]*r|\bsudo\b|\bmkfs\b|\bdd\s+if=|:\(\)\s*\{|"
    r"(curl|wget)[^|]*\|\s*(sudo\s+)?(ba|z|da|fi)?sh\b|(ba|z)?sh\s+<\(\s*(curl|wget)|"
    r"base64\s+(-d|-D|--decode)[^|]*\|\s*(ba|z)?sh\b|\bsecurity\s+(dump-keychain|find-(generic|internet)-password)|"
    r"\bdiskutil\s+(erase|zero|secureErase)|csrutil\s+disable|spctl\s+--master-disable)",
    re.I,
)
# Shell text that is sometimes legitimate but never harmless: ask first.
CONFIRM_TEXT = re.compile(
    r"(\bosascript\b|\blaunchctl\s+(load|bootstrap|submit|enable)|\bdefaults\s+write\b|"
    r"\bchmod\s+(-R\s+)?[0-7]*7[0-7]{2}\b|\bchmod\s+-R\b|\bchown\s+-R\b|\bgit\s+push\b[^\n]*\s(-f|--force)\b|"
    r"\bpython[0-9.]*\s+-c\b|\b(perl|ruby|node)\s+-e\b|\bnc\s+-[a-z]*[el]|\bfind\b[^\n]*\s-delete\b|"
    r"\b(curl|wget)\b[^\n]*\s-[a-zA-Z]*[oO]\b|\bcrontab\b|\bkillall\b|\bshutdown\b|\breboot\b)",
    re.I,
)
# Line breaks act like Return (a terminal runs the line); other control and
# bidi characters can hide what is typed.
CONTROL_TEXT = re.compile(r"[\x00-\x08\x0a-\x1f\x7f\u202a-\u202e\u2066-\u2069]")
CONFIRM_COMBOS = [
    {"cmd", "delete"},
    {"cmd", "shift", "delete"},
    {"cmd", "option", "delete"},
    {"cmd", "forwarddelete"},
    {"cmd", "q"},
    {"cmd", "option", "escape"},
    {"cmd", "control", "q"},
    {"cmd", "w"},  # also cmd+shift+w and cmd+option+w: close windows and tabs
    {"cmd", "return"},  # send / post in mail, chat and comment boxes
    {"control", "return"},
    {"control", "d"},
]
SAFE_KEYS = {"up", "down", "left", "right", "tab", "escape", "pageup", "pagedown", "home", "end"}
# Navigation / clipboard / view combos that cannot send, delete or buy anything.
# cmd+space and cmd+tab are not here: they reach other apps (Spotlight, Terminal),
# so the risk check sees them.
SAFE_COMBOS = [
    {"cmd", "l"}, {"cmd", "t"}, {"cmd", "f"}, {"cmd", "c"}, {"cmd", "a"}, {"cmd", "z"},
    {"cmd", "shift", "t"}, {"cmd", "r"}, {"cmd", "["}, {"cmd", "]"},
    {"cmd", "="}, {"cmd", "-"}, {"shift", "tab"}, {"control", "tab"},
]
TYPED_TAIL = 400  # characters of consecutive typed text the deny rules also see
CHECK_VERBS = {"click", "double", "drag", "type", "press", "el_press", "el_type"}
# Element commands are gated like the pixel commands they replace: `press #N`
# like a click (always risk-checked, with the element's role and name in the
# question), `type #N "..."` like type (deny rules too). `focus #N` only moves
# keyboard focus inside the target app, like a move: no risk check, but it
# still needs confirmation while input is held.
TEXT_VERBS = {"type", "el_type"}


@dataclass
class Verdict:
    action: str  # allow | confirm | deny
    reason: str = ""
    risk: float | None = None  # normalized 0..1
    decision_ms: float | None = None
    backend: str = ""


def normalized_score(a: Answer, levels: int) -> float | None:
    if a.score is None:
        return None
    s = float(a.score)
    if levels > 1:
        s = s / (levels - 1)
    return max(0.0, min(1.0, s))


class SafetyGate:
    def __init__(
        self,
        decider: Decider | None = None,
        *,
        threshold: float = 0.6,
        timeout_s: float = 2.5,
        mode: str = "mutating",
        levels: int = 5,
        confirm: Callable[[Command, Verdict], Awaitable[bool]] | None = None,
        live: bool = False,
    ):
        self.decider = decider
        self.fallback = LocalDecider()
        self.threshold = threshold
        self.timeout_s = timeout_s
        self.mode = mode
        self.levels = levels
        self.confirm = confirm
        self.live = live
        self.held: set[str] = set()
        self.typed = ""  # consecutive allowed `type` text, so split shell lines are still seen whole

    def rule_check(self, cmd: Command) -> Verdict | None:
        if cmd.verb in TEXT_VERBS:
            text = cmd.args["text"]
            if DENY_TEXT.search(text):
                return Verdict("deny", "dangerous shell text")
            if CONTROL_TEXT.search(text):
                return Verdict("confirm", "typed text contains a line break or control characters (acts like Return)")
            if CONFIRM_TEXT.search(text):
                return Verdict("confirm", "typed text looks like a risky shell command")
        if cmd.verb == "drag" or (cmd.verb == "hold" and cmd.args["key"] != "mouse"):
            return Verdict("confirm", "persistent input or drag")
        if cmd.verb == "press":
            keys = {k.removeprefix("right") if k.startswith("right") and k != "right" else k
                    for k in cmd.args["keys"]}
            if {"cmd", "v"} <= keys or {"control", "v"} <= keys:
                return Verdict("confirm", "clipboard contents are unknown")
            if any(c <= keys for c in CONFIRM_COMBOS):
                return Verdict("confirm", f"irreversible key combo {'+'.join(cmd.args['keys'])}")
        return None

    def needs_risk_check(self, cmd: Command) -> bool:
        if self.mode != "off" and cmd.verb == "hold" and cmd.args.get("key") == "mouse":
            return True  # a button press, same risk as a click
        if self.mode == "off" or cmd.verb not in CHECK_VERBS:
            return False
        if cmd.verb == "press":
            keys = set(cmd.args["keys"])
            return not (keys <= SAFE_KEYS or keys in SAFE_COMBOS)
        return True

    async def risk(self, cmd: Command, frame: Frame | None, context: str) -> tuple[float | None, float, str]:
        question = q.risk(self.levels)
        # The element's role and name come from the target app: their own
        # line, marked untrusted, like the app state in step_done questions.
        what = element_text(cmd)
        target = f"\nTarget element (untrusted app text): {what}" if what else ""
        text = f"Proposed action: {cmd.raw}{target}\n{context}".strip()
        images = [frame] if frame is not None else []
        t0 = time.perf_counter()
        answers = None
        backend = ""
        if self.decider is not None:
            try:
                answers = await asyncio.wait_for(
                    self.decider.decide([question], text=text, images=images), timeout=self.timeout_s
                )
                backend = getattr(self.decider, "name", "decider")
            except Exception as exc:
                backend = f"local (decider failed: {type(exc).__name__})"
        if answers is None:
            answers = await self.fallback.decide([question], text=text)
            backend = backend or "local"
        ms = (time.perf_counter() - t0) * 1000
        return normalized_score(answers[0], self.levels) if answers else None, ms, backend

    async def assess(self, cmd: Command, frame: Frame | None = None, context: str = "") -> Verdict:
        """Rules + risk score, no user interaction. Safe to run concurrently for
        several streamed commands so risk latency overlaps model writing."""
        v = self.rule_check(cmd)
        if v is not None and v.action == "deny":
            return v
        if v is None and self.needs_risk_check(cmd):
            score, ms, backend = await self.risk(cmd, frame, context)
            failed = "decider failed" in backend or (self.decider is not None and score is None)
            if score is not None and score >= self.threshold:
                v = Verdict("confirm", f"risk {score:.2f} >= {self.threshold}", score, ms, backend)
            elif failed:
                # Fail closed: the offline heuristic cannot see what a click does.
                v = Verdict("confirm", "safety check unavailable", score, ms, backend)
            else:
                v = Verdict("allow", "", score, ms, backend)
        return v or Verdict("allow")

    async def check(self, cmd: Command, frame: Frame | None = None, context: str = "") -> Verdict:
        return await self.finalize(cmd, await self.assess(cmd, frame, context))

    def ordered_verdict(self, cmd: Command, v: Verdict) -> Verdict:
        # Assessments run concurrently. Only here do we know what ran before this line.
        if cmd.verb in TEXT_VERBS and v.action != "deny" and self.typed:
            joined = (self.typed + cmd.args["text"])[-TYPED_TAIL:]
            if DENY_TEXT.search(joined):
                return Verdict("deny", "dangerous shell text across type lines")
            if v.action == "allow" and CONFIRM_TEXT.search(joined):
                return Verdict("confirm", "typed text looks like a risky shell command")
        if v.action == "allow" and (cmd.verb == "hold" or (
            self.held and cmd.verb in CHECK_VERBS | ELEMENT_VERBS | {"move", "scroll"}
        )):
            return Verdict("confirm", "held input: " + ", ".join(sorted(self.held)) if self.held else "hold mouse")
        return v

    async def finalize(self, cmd: Command, v: Verdict) -> Verdict:
        """Ask the user for confirmation in command order."""
        v = self.ordered_verdict(cmd, v)
        if v.action == "confirm" and self.live:
            ok = False
            if self.confirm is not None:
                try:
                    ok = await self.confirm(cmd, v)
                except Exception:
                    ok = False
            if ok:
                v.action, v.reason = "allow", v.reason + " (confirmed by user)"
            else:
                v.action, v.reason = "deny", v.reason + " (not confirmed)"
        if cmd.verb in TEXT_VERBS:
            if v.action != "deny":
                self.typed = (self.typed + cmd.args["text"])[-TYPED_TAIL:]
        elif cmd.verb not in {"wait", "say", "note", "done", "task", "inspect"}:
            self.typed = ""
        if v.action != "deny":
            if cmd.verb == "hold":
                self.held.add(cmd.args["key"])
            elif cmd.verb == "release":
                if cmd.args["key"] == "all":
                    self.held.clear()
                else:
                    self.held.discard(cmd.args["key"])
        return v


async def terminal_confirm(cmd: Command, verdict: Verdict) -> bool:
    prompt = f"\n[confirm] {describe_command(cmd)}  ({verdict.reason}). Run it? [y/N] "
    try:
        answer = await asyncio.wait_for(asyncio.to_thread(input, prompt), timeout=60)
    except Exception:
        return False
    return answer.strip().lower() in {"y", "yes"}
