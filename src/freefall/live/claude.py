"""Claude as a live backend. Anthropic has no realtime audio model, so this
one is cascaded: the client recognizes speech on the Mac and sends each
finished utterance as text (`live.text`), Claude answers over the Messages API
with text and tool calls, and the reply is spoken on the Mac: by the app itself
when it asks for that (`voice: client`, much faster), else by macOS `say` here.
The voice never leaves the Mac; each request carries the transcript so far and
only the newest screen frame.

Spec: `claude:<model>` (default claude-haiku-5-5), key ANTHROPIC_API_KEY.
"""
from __future__ import annotations

import asyncio
import json
import os
import re
import shutil
import tempfile
import wave
from typing import AsyncIterator, Sequence

from ..providers._http import client, post_json
from ..providers.base import ProviderError
from ..redact import redact
from ..types import Frame, ToolSpec
from .base import LiveEvent, Usage, resample_pcm16

DEFAULT_MODEL = "claude-haiku-5-5"
API_VERSION = "2023-06-01"
INTERRUPTED = {"ok": False, "error": "interrupted: the user spoke again"}

VOICE_NOTE = """

This session is voice over text. The user's words arrive transcribed on their Mac, so expect small recognition errors and read them generously. Answer by writing plain text: it is spoken aloud with text-to-speech. Reply in the user's language in one short sentence, or write nothing when the action speaks for itself. The say tool only shows text on screen: answer in plain text instead. A user turn that starts with [Freefall note] comes from Freefall, not the user; never write such notes yourself. Every user turn and every tool result comes with the newest screenshot of the screen."""

NOTE = re.compile(r"^\s*\[Freefall note\]", re.I)

HANGUL = re.compile(r"[\uac00-\ud7a3]")


class ClaudeLiveBackend:
    max_fps = 1.0
    audio_rate = 24_000
    prefers_crops = False
    takes_text = True  # the client sends recognized text, not audio
    idle_s = 0.0  # no idle timeout to keep away

    def __init__(
        self,
        model: str,
        *,
        api_key: str | None,
        base_url: str,
        max_steps: int = 6,
        max_tokens: int = 700,
        keep_messages: int = 30,
        speak: bool = True,
        prewarm: bool = False,
        **_,
    ):
        if not api_key:
            raise ProviderError("no Anthropic API key (set ANTHROPIC_API_KEY)")
        self.model = model or DEFAULT_MODEL
        self.name = f"claude:{self.model}"
        self._key = api_key
        self.base_url = base_url.rstrip("/")
        self.max_steps = max_steps
        self.max_tokens = max_tokens
        self.keep_messages = keep_messages
        self.speak = speak and shutil.which("say") is not None
        self.prewarm = prewarm
        self.warming: asyncio.Task | None = None
        self.system = ""
        self.tools: list[dict] = []
        self.messages: list[dict] = []
        self.frame: Frame | None = None
        self.pending: dict[str, dict | None] = {}
        self.results = asyncio.Event()
        self.turn: asyncio.Task | None = None
        self.voices: set[asyncio.Task] = set()
        self.q: asyncio.Queue[LiveEvent] = asyncio.Queue()
        self.requests = 0

    # --------------------------------------------------------------- protocol
    async def connect(self, system: str, tools: Sequence[ToolSpec]) -> None:
        self.system = system + VOICE_NOTE
        self.tools = [{"name": t.name, "description": t.description, "input_schema": t.parameters} for t in tools]
        if self.prewarm:
            self.warming = asyncio.create_task(self._warm())

    async def _warm(self) -> None:
        """Open the TLS connection now (a bare HEAD, no key, no tokens) and look
        up the Korean voice, so the first reply does not pay for either."""
        try:
            await client(self.base_url).head(self.base_url, timeout=5)
        except Exception:
            pass
        if self.speak:
            await korean_voice()

    async def send_audio(self, pcm: bytes, rate: int) -> None:
        return  # speech is recognized on the client; audio is not sent anywhere

    async def send_frame(self, frame: Frame, note: str = "") -> bool:
        self.frame = frame  # only the newest one goes out, with the next request
        return True

    async def send_text(self, text: str) -> None:
        """A finished user utterance (or a Freefall note): starts a turn, and
        cuts off a turn still running (barge-in)."""
        text = text.strip()
        if not text:
            return
        if self.turn is not None and not self.turn.done():
            self.turn.cancel()
            await self.q.put(LiveEvent("interrupted"))
        self._stop_voice()
        self._trim()
        self._push_user(self._close_pending() + [{"type": "text", "text": text}])
        self.turn = asyncio.create_task(self._run())

    async def send_tool_result(self, call_id: str, name: str, result: dict) -> None:
        if call_id not in self.pending:
            return  # a call the user talked over
        self.pending[call_id] = result
        self.results.set()

    async def events(self) -> AsyncIterator[LiveEvent]:
        while True:
            ev = await self.q.get()
            yield ev
            if ev.kind == "closed":
                return

    async def close(self) -> None:
        if self.turn is not None:
            self.turn.cancel()
        if self.warming is not None:
            self.warming.cancel()
        self._stop_voice()
        await self.q.put(LiveEvent("closed"))

    # ------------------------------------------------------------------ turns
    async def _run(self) -> None:
        said = False
        try:
            for _ in range(self.max_steps):
                reply = await self._request()
                blocks = [b for b in reply.get("content") or [] if b.get("type") in ("text", "tool_use")]
                self.messages.append({"role": "assistant", "content": blocks or [{"type": "text", "text": "…"}]})
                u = reply.get("usage") or {}
                await self.q.put(LiveEvent("usage", usage=Usage(in_text=int(u.get("input_tokens") or 0), out_text=int(u.get("output_tokens") or 0))))
                # Never voice a note the model wrote in Freefall's name.
                text = " ".join(b["text"].strip() for b in blocks
                                if b["type"] == "text" and b.get("text", "").strip() and not NOTE.match(b["text"]))
                if text:
                    # The agent joins a turn's pieces as they come: keep a space between steps.
                    await self.q.put(LiveEvent("transcript_out", text=(" " if said else "") + text))
                    said = True
                    self._voice(text)
                calls = [b for b in blocks if b["type"] == "tool_use"]
                if not calls:
                    break
                self.pending = {c["id"]: None for c in calls}
                for c in calls:  # one at a time, so a check sees the act before it done
                    self.results.clear()
                    await self.q.put(LiveEvent("tool_call", call_id=c["id"], name=c["name"], args=dict(c.get("input") or {})))
                    while self.pending.get(c["id"]) is None:
                        await self.results.wait()
                        self.results.clear()
                self._push_user(self._close_pending())
        except asyncio.CancelledError:
            raise
        except Exception as exc:
            msg = redact(f"{type(exc).__name__}: {exc}", [self._key])[:200]
            await self.q.put(LiveEvent("error", text=msg))
            await self.q.put(LiveEvent("transcript_out", text=f"(Claude: {msg})"))
        await self.q.put(LiveEvent("turn_complete"))

    async def _request(self) -> dict:
        msgs = [{"role": m["role"], "content": list(m["content"])} for m in self.messages]
        if self.frame is not None and msgs and msgs[-1]["role"] == "user":
            msgs[-1]["content"].append(
                {"type": "image", "source": {"type": "base64", "media_type": self.frame.mime, "data": self.frame.b64()}}
            )
        payload = {"model": self.model, "max_tokens": self.max_tokens, "system": self.system, "tools": self.tools, "messages": msgs}
        headers = {"x-api-key": self._key, "anthropic-version": API_VERSION, "content-type": "application/json"}
        self.requests += 1
        return await post_json(f"{self.base_url}/messages", headers=headers, payload=payload, base_url=self.base_url, timeout=60)

    def _push_user(self, content: list[dict]) -> None:
        if not content:
            return
        if self.messages and self.messages[-1]["role"] == "user":
            self.messages[-1]["content"].extend(content)  # a turn cut off before Claude answered
        else:
            self.messages.append({"role": "user", "content": content})

    def _close_pending(self) -> list[dict]:
        """tool_result blocks for the open calls (unanswered ones say they were interrupted)."""
        out = []
        for cid, res in self.pending.items():
            res = res if res is not None else INTERRUPTED
            out.append({"type": "tool_result", "tool_use_id": cid, "content": json.dumps(res, ensure_ascii=False)[:4000], "is_error": not res.get("ok", True)})
        self.pending = {}
        self.results.set()
        return out

    def _trim(self) -> None:
        """Keep the last `keep_messages`, cut where a user turn starts fresh (no tool results)."""
        if len(self.messages) <= self.keep_messages:
            return
        for i in range(len(self.messages) - self.keep_messages, len(self.messages)):
            m = self.messages[i]
            if m["role"] == "user" and not any(b.get("type") == "tool_result" for b in m["content"]):
                self.messages = self.messages[i:]
                return

    # ------------------------------------------------------------------ voice
    def _voice(self, text: str) -> None:
        if not self.speak:
            return
        t = asyncio.create_task(self._say(text))
        self.voices.add(t)
        t.add_done_callback(self.voices.discard)

    def _stop_voice(self) -> None:
        for t in list(self.voices):
            t.cancel()

    async def _say(self, text: str) -> None:
        pcm = await synthesize(text)
        for i in range(0, len(pcm), 9600):  # 200 ms chunks
            await self.q.put(LiveEvent("audio_out", audio=pcm[i : i + 9600]))


_ko_voice: str | None = None


async def korean_voice() -> str | None:
    """A Korean macOS voice (Yuna when installed), looked up once."""
    global _ko_voice
    if _ko_voice is None:
        proc = await asyncio.create_subprocess_exec("say", "-v", "?", stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
        out, _ = await proc.communicate()
        # "Yuna (Korean (South Korea)) ko_KR   # ..." on recent macOS, "Yuna    ko_KR  # ..." before
        names = [re.split(r"\s{2,}| \(", ln.strip())[0] for ln in out.decode(errors="replace").splitlines() if " ko_KR " in ln]
        _ko_voice = "Yuna" if "Yuna" in names else (names[0] if names else "")
    return _ko_voice or None


async def synthesize(text: str, rate: int = 24_000) -> bytes:
    """Speech for `text` as PCM16 mono at `rate`, with macOS `say`. The text
    goes in on stdin, never as an argument, so it cannot become an option."""
    voice = await korean_voice() if HANGUL.search(text) else None
    with tempfile.TemporaryDirectory(prefix="freefall-say-") as d:
        out = os.path.join(d, "v.wav")
        argv = ["say", "-o", out, f"--data-format=LEI16@{rate}"] + (["-v", voice] if voice else [])
        proc = await asyncio.create_subprocess_exec(*argv, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL)
        try:
            await asyncio.wait_for(proc.communicate(text[:600].encode()), timeout=15)
        except BaseException:
            if proc.returncode is None:
                proc.kill()
            raise
        if proc.returncode != 0 or not os.path.exists(out):
            return b""
        with wave.open(out, "rb") as w:
            pcm = w.readframes(w.getnframes())
            if w.getnchannels() != 1 or w.getsampwidth() != 2:
                return b""
            return resample_pcm16(pcm, w.getframerate(), rate)


def create(model: str, config, **kw) -> ClaudeLiveBackend:
    return ClaudeLiveBackend(
        model or DEFAULT_MODEL,
        api_key=config.api_key("anthropic"),
        base_url=config.base_url("anthropic") or "https://api.anthropic.com/v1",
        prewarm=True,
        **kw,
    )
