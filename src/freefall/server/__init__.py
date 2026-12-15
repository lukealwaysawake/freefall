"""WebSocket sessions and an owner-only local control channel.

Every WebSocket session starts with a mutual challenge: the client proves it
knows the brain token, and the brain proves it knows it too, before any frame,
audio or command moves. The token comes from FREEFALL_BRAIN_TOKEN (the app
passes a fresh one to the brain it starts) or is generated at start, and is
written to ~/.freefall/brain-<port>.token (0600) for local clients.
"""

import asyncio
import hashlib
import hmac
import json
import os
import re
import secrets
import struct
from pathlib import Path

from websockets.asyncio.server import serve as listen
from websockets.exceptions import ConnectionClosed

from .dispatch import DryRunOnly
from .session import Session


def socket_path(port):
    directory = Path.home() / ".freefall"
    directory.mkdir(mode=0o700, exist_ok=True)
    info = directory.stat()
    if info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise PermissionError("~/.freefall must be private (0700)")
    return directory / f"control-{port}.sock"


TOKEN_ENV = "FREEFALL_BRAIN_TOKEN"
NONCE = re.compile(r"[0-9a-f]{32,128}")


class AuthError(ValueError):
    """A client that cannot prove it knows the brain token."""


def token_path(port):
    """~/.freefall/brain-<port>.token, next to the control socket (same 0700 check)."""
    return socket_path(port).with_name(f"brain-{port}.token")


def valid_token(token):
    return isinstance(token, str) and 32 <= len(token) <= 256 and token.isascii() and token.isprintable() and " " not in token


def brain_token():
    """The token the app handed us (and drop it from our environment), else a fresh one."""
    given = os.environ.pop(TOKEN_ENV, "")
    if given and not valid_token(given):
        raise ValueError(f"{TOKEN_ENV} must be 32-256 printable ASCII characters without spaces")
    return given or secrets.token_hex(32)


def proof(token, role, client_nonce, brain_nonce):
    """HMAC-SHA256 over both nonces; `role` is "brain" or "client" so neither proof replays as the other."""
    message = f"freefall-{role}\n{client_nonce}\n{brain_nonce}".encode()
    return hmac.new(token.encode(), message, hashlib.sha256).hexdigest()


def write_token(path, token):
    """Owner-only (0600), replaced atomically so a reader never sees half a token."""
    tmp = path.with_name(path.name + f".{os.getpid()}.tmp")
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        os.write(fd, token.encode())
    finally:
        os.close(fd)
    os.replace(tmp, path)


def remove_token(path, token):
    """Remove our token file, never one a newer brain on the same port wrote."""
    try:
        if path.read_text() == token:
            path.unlink()
    except OSError:
        pass


class Hub:
    def __init__(self, cfg, token=None):
        self.cfg = cfg
        self.sessions = set()
        # None only for in-process tests over a private Unix socket; serve() always sets one.
        self.token = token

    async def authenticate(self, s, ws, data):
        auth = data.get("auth")
        client_nonce = auth.get("nonce") if isinstance(auth, dict) else None
        if not isinstance(client_nonce, str) or not NONCE.fullmatch(client_nonce):
            raise AuthError("authentication required")
        brain_nonce = secrets.token_hex(32)
        await s.emit("session.challenge", nonce=brain_nonce,
                     proof=proof(self.token, "brain", client_nonce, brain_nonce))
        raw = await asyncio.wait_for(ws.recv(), 10)
        reply = json.loads(raw) if isinstance(raw, str) else None
        if not isinstance(reply, dict) or reply.get("type") != "session.auth" or not isinstance(reply.get("data"), dict):
            raise AuthError("expected session.auth")
        got = reply["data"].get("proof")
        want = proof(self.token, "client", client_nonce, brain_nonce)
        if not isinstance(got, str) or not hmac.compare_digest(got.encode(), want.encode()):
            raise AuthError("wrong proof")

    async def websocket(self, ws):
        if ws.request.path != "/v1/session":
            await ws.close(1008, "expected /v1/session")
            return
        s = Session(self.cfg, ws)
        try:
            raw = await asyncio.wait_for(ws.recv(), 10)
            if not isinstance(raw, str):
                raise ValueError
            first = json.loads(raw)
            if not isinstance(first["data"], dict):
                raise ValueError
            if first["type"] != "session.create":
                raise ValueError
            if self.token is not None:
                await self.authenticate(s, ws, first["data"])
            await s.create({k: v for k, v in first["data"].items() if k != "auth"})
            self.sessions.add(s)
            async for msg in ws:
                try:
                    await s.receive(msg)
                except DryRunOnly as exc:
                    await s.emit("error", code="dry_run_only", message=str(exc))
                except (
                    ValueError,
                    TypeError,
                    KeyError,
                    AttributeError,
                    RecursionError,
                    OverflowError,
                    SyntaxError,
                    struct.error,
                    OSError,
                ):
                    await s.emit(
                        "error",
                        code="bad_event",
                        message="Invalid event or busy session",
                    )
        except AuthError:
            await ws.close(1008, "authentication failed")
        except (ValueError, TypeError, KeyError, IndexError, RecursionError, TimeoutError):
            await ws.close(1008, "invalid session.create or missing consent")
        except ConnectionClosed:
            pass
        finally:
            self.sessions.discard(s)
            await s.close()

    async def control(self, reader, writer):
        try:
            req = json.loads(await asyncio.wait_for(reader.readline(), 5))
            if not self.sessions:
                result = {"offline": True}
            elif len(self.sessions) > 1:
                raise ValueError("connect only one app for MCP control")
            else:
                result = {"value": await next(iter(self.sessions)).call(**req)}
        except ValueError as exc:
            result = {"error": str(exc)}
        except Exception:
            result = {"error": "control request failed"}
        try:
            writer.write(json.dumps(result).encode() + b"\n")
            await writer.drain()
        finally:
            writer.close()


async def serve(host, port, cfg, token=None):
    hub = Hub(cfg, token=token or brain_token())
    async with listen(hub.websocket, host, port, max_size=8 << 20, origins=[None]) as listener:
        bound = listener.sockets[0].getsockname()[1] if port == 0 else port
        async with await asyncio.start_unix_server(hub.control, socket_path(port)):
            # Written only after the port is ours, so a brain that failed to
            # bind never overwrites the token of the one that did.
            path = token_path(bound)
            write_token(path, hub.token)
            try:
                await asyncio.Future()
            finally:
                remove_token(path, hub.token)
