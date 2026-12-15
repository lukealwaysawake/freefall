"""Live mode: one always-on realtime session (voice + screen) that acts
through Freefall line commands. See the Live mode section of the README."""
from __future__ import annotations

import importlib

from ..config import split_spec
from .agent import LIVE_PROMPT, TOOLS, LiveAgent
from .base import PRICES, LiveBackend, LiveEvent, Usage
from .resolve import Found, ProviderGrounder, Resolver, match_ax

__all__ = [
    "LIVE_PROMPT", "TOOLS", "LiveAgent", "LiveBackend", "LiveEvent", "Usage", "PRICES",
    "Found", "ProviderGrounder", "Resolver", "match_ax", "make_backend", "DEFAULT_LIVE", "live_missing_key",
]

DEFAULT_LIVE = "gemini-live:gemini-4-live"
LIVE_VENDORS = {
    "gemini-live": "gemini",
    "gemini": "gemini",
    "openai-realtime": "openai",
    "realtime": "openai",
    "openai": "openai",
    "qwen": "qwen",
    "qwen-omni": "qwen",
    "dashscope": "qwen",
    "fake": "fake",
    "claude": "claude",
    "anthropic": "claude",
}


# The config vendor whose key each backend module reads.
KEY_VENDORS = {"gemini": "gemini", "openai": "openai", "qwen": "dashscope", "claude": "anthropic"}


def live_missing_key(spec: str | None, config) -> str | None:
    """Name of the env var the live provider needs when no key is set, else None."""
    vendor, _ = split_spec(spec or DEFAULT_LIVE)
    key_vendor = KEY_VENDORS.get(LIVE_VENDORS.get(vendor, ""))
    if key_vendor is None or config.api_key(key_vendor):
        return None
    envs = config.key_envs.get(key_vendor) or [f"{key_vendor.upper()}_API_KEY"]
    return envs[0]


def make_backend(spec: str | None, config, **kw) -> LiveBackend:
    vendor, model = split_spec(spec or DEFAULT_LIVE)
    mod = LIVE_VENDORS.get(vendor)
    if mod is None:
        raise ValueError(f"unknown live provider {vendor!r}; known: {', '.join(sorted(LIVE_VENDORS))}")
    module = importlib.import_module(f"{__name__}.{mod}")
    return module.create(model, config, **kw)
