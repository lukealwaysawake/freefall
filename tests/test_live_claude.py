"""Claude live backend: offline (Messages API and `say` mocked)."""
import asyncio
import json
import os
import wave

import pytest

from freefall.config import Config
from freefall.live import live_missing_key, make_backend
from freefall.live import claude as claude_mod
from freefall.live.claude import INTERRUPTED, ClaudeLiveBackend
from freefall.live.agent import TOOLS
from freefall.providers.base import ProviderError
from freefall.types import Frame

from test_live import local_session, jpeg


def replies(*items):
    """post_json stand-in: returns the scripted replies in order, records payloads."""
    sent = []
    script = list(items)

    async def post_json(url, *, headers, payload, base_url="", timeout=None):
        sent.append((url, headers, json.loads(json.dumps(payload))))
        return script.pop(0)

    return post_json, sent


def text(t):
    return {"type": "text", "text": t}


def tool(i, name, **args):
    return {"type": "tool_use", "id": i, "name": name, "input": args}


def reply(*blocks):
    return {"content": list(blocks), "usage": {"input_tokens": 10, "output_tokens": 3}}


async def drain(b, until="turn_complete", n=1):
    out = []
    while True:
        ev = await asyncio.wait_for(b.q.get(), 2)
        out.append(ev)
        if ev.kind == until:
            n -= 1
            if n == 0:
                return out


def test_a_turn_speaks_calls_tools_and_sends_results_with_the_newest_frame(monkeypatch):
    post, sent = replies(reply(text("찾아볼게요"), tool("tu1", "act", lines=['click @"search field"'])), reply(text("됐어요")))
    monkeypatch.setattr(claude_mod, "post_json", post)
    spoken = []

    async def synth(t, rate=24000):
        spoken.append(t)
        return b"\1\0" * 4800

    monkeypatch.setattr(claude_mod, "synthesize", synth)

    async def run():
        b = ClaudeLiveBackend("claude-haiku-5-5", api_key="sk-test", base_url="https://api.anthropic.com/v1", speak=True)
        b.speak = True
        await b.connect("SYSTEM", TOOLS)
        await b.send_frame(Frame(jpeg(), 1280, 831, 0.0))
        await b.send_text("검색창 눌러 줘")
        first = []
        while not any(e.kind == "tool_call" for e in first):
            first.append(await asyncio.wait_for(b.q.get(), 2))
        await b.send_frame(Frame(jpeg(640, 400), 640, 400, 1.0))
        await b.send_tool_result("tu1", "act", {"ok": True, "done": ["click 1 2"]})
        rest = await drain(b)
        await b.close()
        return b, first + rest

    b, events = asyncio.run(run())
    kinds = [e.kind for e in events]
    assert kinds.count("tool_call") == 1 and kinds[-1] == "turn_complete"
    call = next(e for e in events if e.kind == "tool_call")
    assert call.call_id == "tu1" and call.name == "act" and call.args == {"lines": ['click @"search field"']}
    assert [e.text for e in events if e.kind == "transcript_out"] == ["찾아볼게요", " 됐어요"]  # spaced: the agent joins them
    assert any(e.kind == "audio_out" for e in events) and spoken[0] == "찾아볼게요"
    url, headers, p1 = sent[0]
    assert url == "https://api.anthropic.com/v1/messages" and headers["x-api-key"] == "sk-test"
    assert p1["system"].startswith("SYSTEM") and "voice over text" in p1["system"]
    assert [t["name"] for t in p1["tools"]] == [t.name for t in TOOLS]
    assert p1["messages"][0]["content"][0] == text("검색창 눌러 줘")
    assert p1["messages"][0]["content"][-1]["type"] == "image"
    p2 = sent[1][2]
    assert [m["role"] for m in p2["messages"]] == ["user", "assistant", "user"]
    last = p2["messages"][-1]["content"]
    assert last[0]["type"] == "tool_result" and last[0]["tool_use_id"] == "tu1" and not last[0]["is_error"]
    assert last[-1]["type"] == "image"  # the newest frame rides on the newest user turn only
    images = [c for m in p2["messages"] for c in m["content"] if c.get("type") == "image"]
    assert len(images) == 1
    assert all(c.get("type") != "image" for m in b.messages for c in m["content"])  # history keeps no images


def test_talking_over_a_turn_closes_its_open_calls(monkeypatch):
    post, sent = replies(reply(tool("tu1", "act", lines=["press enter"])), reply(text("네")))
    monkeypatch.setattr(claude_mod, "post_json", post)

    async def run():
        b = ClaudeLiveBackend("m", api_key="k", base_url="https://x/v1", speak=False)
        await b.connect("S", TOOLS)
        await b.send_text("엔터")
        evs = []
        while not any(e.kind == "tool_call" for e in evs):
            evs.append(await asyncio.wait_for(b.q.get(), 2))
        await b.send_text("아니 멈춰")  # before the tool answered
        evs += await drain(b)
        await b.send_tool_result("tu1", "act", {"ok": True})  # late: ignored
        await b.close()
        return evs

    evs = asyncio.run(run())
    assert "interrupted" in [e.kind for e in evs]
    msgs = sent[1][2]["messages"]
    assert [m["role"] for m in msgs] == ["user", "assistant", "user"]
    res, said = msgs[-1]["content"][0], msgs[-1]["content"][1]
    assert res["tool_use_id"] == "tu1" and res["is_error"] and json.loads(res["content"]) == INTERRUPTED
    assert said == text("아니 멈춰")


def test_errors_are_shown_without_the_key(monkeypatch):
    async def post(url, **kw):
        # Not a ProviderError (which scrubs token shapes itself), and a key with no known shape.
        raise RuntimeError("HTTP 401: invalid x-api-key plainsecretvalue123")

    monkeypatch.setattr(claude_mod, "post_json", post)

    async def run():
        b = ClaudeLiveBackend("m", api_key="plainsecretvalue123", base_url="https://x/v1", speak=False)
        await b.connect("S", TOOLS)
        await b.send_text("hi")
        return await drain(b)

    evs = asyncio.run(run())
    shown = [e.text for e in evs if e.kind in ("error", "transcript_out")]
    assert shown and all("plainsecretvalue123" not in t for t in shown) and "401" in shown[0]


def test_claude_live_needs_the_anthropic_key(monkeypatch):
    monkeypatch.delenv("ANTHROPIC_API_KEY", raising=False)
    with pytest.raises(ProviderError):
        make_backend("claude:claude-haiku-5-5", Config())
    assert live_missing_key("claude:claude-haiku-5-5", Config()) == "ANTHROPIC_API_KEY"
    monkeypatch.setenv("ANTHROPIC_API_KEY", "sk-x")
    b = make_backend("anthropic:", Config())
    assert isinstance(b, ClaudeLiveBackend) and b.name == "claude:claude-haiku-5-5" and b.takes_text


def test_say_gets_the_text_on_stdin_never_as_an_argument(monkeypatch):
    calls = []

    class Proc:
        returncode = 0

        def __init__(self, argv):
            self.argv = argv

        async def communicate(self, data=None):
            calls.append((self.argv, data))
            if "-o" in self.argv:
                out = self.argv[self.argv.index("-o") + 1]
                with wave.open(out, "wb") as w:
                    w.setnchannels(1)
                    w.setsampwidth(2)
                    w.setframerate(22050)
                    w.writeframes(b"\1\0" * 2205)
                return b"", b""
            return b"Yuna (Korean (South Korea)) ko_KR    # \xec\x95\x88\xeb\x85\x95\n", b""

    async def exec_(*argv, **kw):
        return Proc(list(argv))

    monkeypatch.setattr(claude_mod.asyncio, "create_subprocess_exec", exec_)
    monkeypatch.setattr(claude_mod, "_ko_voice", None)
    pcm = asyncio.run(claude_mod.synthesize("-v 안녕하세요"))
    argv, data = calls[-1]
    assert data == "-v 안녕하세요".encode() and "-v 안녕하세요" not in argv
    assert argv[argv.index("-v") + 1] == "Yuna" and "--data-format=LEI16@24000" in argv
    assert len(pcm) == 2400 * 2  # 0.1 s resampled to 24 kHz


async def no_warm(self):
    warmed.append(self.base_url)  # no network in tests


warmed = []


def test_live_text_reaches_the_model_through_the_session(monkeypatch):
    """Session + LiveAgent + Claude backend: the recognized words go in, the
    model's act call runs against the fixture, and the result goes back."""
    post, sent = replies(
        reply(tool("tu1", "act", lines=['click @"search field"', 'type "Jev"', "press enter"])),
        reply(text("검색했어요")),
    )
    monkeypatch.setattr(claude_mod, "post_json", post)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "sk-x")
    monkeypatch.setattr(ClaudeLiveBackend, "_warm", no_warm)

    async def run():
        s, _ = local_session()
        await s.live_start("claude:claude-haiku-5-5")
        await s.receive(json.dumps({"type": "live.text", "data": {"text": "Jev 검색해 줘"}}))
        for _ in range(100):
            if len(sent) >= 2:
                break
            await asyncio.sleep(0.05)
        trace = list(s.live.trace)
        await s.live_stop()
        return trace

    trace = asyncio.run(run())
    assert trace[0]["user"] == "Jev 검색해 줘"
    act = next(t for t in trace if t.get("tool") == "act")
    assert act["result"]["ok"] and act["result"]["done"][0].startswith("click 1036 568")
    res = sent[1][2]["messages"][-1]["content"][0]
    assert res["type"] == "tool_result" and json.loads(res["content"])["ok"]


def test_live_text_needs_a_live_session():
    async def run():
        s, _ = local_session()
        with pytest.raises(ValueError):
            await s.receive(json.dumps({"type": "live.text", "data": {"text": "hi"}}))

    asyncio.run(run())


def test_tool_calls_run_one_after_another(monkeypatch):
    post, sent = replies(reply(tool("a", "act", lines=['type "Jev"']), tool("c", "check", question="Jev typed?")), reply(text("ok")))
    monkeypatch.setattr(claude_mod, "post_json", post)

    async def run():
        b = ClaudeLiveBackend("m", api_key="k", base_url="https://x/v1", speak=False)
        await b.connect("S", TOOLS)
        await b.send_text("Jev 입력")
        calls = []
        while not calls:
            ev = await asyncio.wait_for(b.q.get(), 2)
            calls += [ev] if ev.kind == "tool_call" else []
        await asyncio.sleep(0.05)
        early = [e for e in list(b.q._queue) if e.kind == "tool_call"]  # nothing more until the act answers
        await b.send_tool_result("a", "act", {"ok": True})
        while len(calls) < 2:
            ev = await asyncio.wait_for(b.q.get(), 2)
            calls += [ev] if ev.kind == "tool_call" else []
        await b.send_tool_result("c", "check", {"ok": True, "answer": True})
        await drain(b)
        await b.close()
        return early, calls

    early, calls = asyncio.run(run())
    assert early == [] and [c.name for c in calls] == ["act", "check"]
    results = sent[1][2]["messages"][-1]["content"]
    assert [r["tool_use_id"] for r in results if r["type"] == "tool_result"] == ["a", "c"]


class Wire:
    """A websocket stand-in that keeps what the session sends."""

    def __init__(self):
        self.out = []

    async def send(self, raw):
        self.out.append(json.loads(raw))


def test_client_voice_sends_the_words_to_speak_and_keeps_say_quiet(monkeypatch):
    post, sent = replies(reply(text("찾아볼게요"), tool("tu1", "say", text="hi")), reply(text("됐어요")))
    monkeypatch.setattr(claude_mod, "post_json", post)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "sk-x")
    monkeypatch.setattr(ClaudeLiveBackend, "_warm", no_warm)
    spoken = []

    async def synth(t, rate=24000):
        spoken.append(t)
        return b"\1\0" * 4800

    monkeypatch.setattr(claude_mod, "synthesize", synth)

    async def run(voice):
        s, _ = local_session()
        s.ws = Wire()
        await s.receive(json.dumps({"type": "live.start", "data": {"provider": "claude:claude-haiku-5-5", **voice}}))
        speak = s.live.backend.speak
        await s.receive(json.dumps({"type": "live.text", "data": {"text": "찾아 줘"}}))
        for _ in range(100):
            if any(e["type"] == "live.transcript" and e["data"].get("final") and e["data"]["role"] == "agent" for e in s.ws.out):
                break
            await asyncio.sleep(0.02)
        await s.live_stop()
        return speak, s.ws.out

    sent.clear()
    speak, out = asyncio.run(run({"voice": "client"}))
    state = next(e["data"] for e in out if e["type"] == "live.state" and e["data"]["on"])
    agent = [e["data"] for e in out if e["type"] == "live.transcript" and e["data"]["role"] == "agent"]
    assert speak is False and state["client_voice"] is True and spoken == []
    assert [a.get("say") for a in agent if not a["final"]] == ["찾아볼게요", "됐어요"]
    assert agent[-1]["final"] and agent[-1]["text"] == "찾아볼게요 됐어요" and "say" not in agent[-1]

    # Without the request (an older app) the brain speaks, and no `say` goes out.
    post2, _ = replies(reply(text("네")))
    monkeypatch.setattr(claude_mod, "post_json", post2)
    speak, out = asyncio.run(run({}))
    state = next(e["data"] for e in out if e["type"] == "live.state" and e["data"]["on"])
    assert state["client_voice"] is False
    assert all("say" not in e["data"] for e in out if e["type"] == "live.transcript")


def test_connect_prewarms_without_the_key_and_connections_stay_open(monkeypatch):
    heads, voices = [], []

    class FakeClient:
        async def head(self, url, timeout=None):
            heads.append(url)

    async def voice():
        voices.append(1)
        return "Yuna"

    monkeypatch.setattr(claude_mod, "client", lambda base_url="": FakeClient())
    monkeypatch.setattr(claude_mod, "korean_voice", voice)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "sk-secret-x")

    async def run(b):
        await b.connect("S", TOOLS)
        if b.warming:
            await b.warming
        await b.close()

    b = make_backend("claude:claude-haiku-5-5", Config())
    b.speak = True
    asyncio.run(run(b))
    assert b.prewarm and heads == ["https://api.anthropic.com/v1"] and voices == [1]
    heads.clear()
    asyncio.run(run(ClaudeLiveBackend("m", api_key="k", base_url="https://x/v1", speak=False)))
    assert heads == []  # only backends made by create() warm up (tests build their own)

    from freefall.providers import _http

    made = []
    monkeypatch.setattr(_http.httpx, "AsyncClient", lambda **kw: made.append(kw) or FakeClient())
    monkeypatch.setattr(_http, "_clients", {})
    _http.client("https://keepalive.test/v1")
    assert made[0]["limits"].keepalive_expiry == 60


def test_a_note_the_model_writes_in_freefalls_name_is_not_voiced(monkeypatch):
    post, sent = replies(reply(text("[Freefall note] The user greeted me."), text("네, 들려요")))
    monkeypatch.setattr(claude_mod, "post_json", post)

    async def run():
        b = ClaudeLiveBackend("m", api_key="k", base_url="https://x/v1", speak=False)
        await b.connect("S", TOOLS)
        await b.send_text("들려?")
        evs = await drain(b)
        await b.close()
        return b, evs

    b, evs = asyncio.run(run())
    assert [e.text for e in evs if e.kind == "transcript_out"] == ["네, 들려요"]
    assert "answer in plain text instead" in b.system and "never write such notes" in b.system
