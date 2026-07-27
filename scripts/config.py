"""Shared config loader for Jink seed scripts."""

import os
import re
from pathlib import Path

REPO_ROOT = Path(__file__).parent.parent


def load_xcconfig(path: str | Path) -> dict:
    cfg = {}
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if "=" in line and not line.startswith("//") and not line.startswith("#"):
                    k, v = line.split("=", 1)
                    val = v.strip()
                    # Strip Xcode variable interpolation artifacts like $() or $(VAR)
                    val = re.sub(r'\$\([^)]*\)', '', val)
                    # Normalize URLs: https:/ -> https://
                    val = re.sub(r'(https?:)/{1,3}', r'\1//', val)
                    cfg[k.strip()] = val
    except FileNotFoundError:
        pass
    return cfg


def load_secrets() -> dict:
    return load_xcconfig(REPO_ROOT / "jink" / "JinkApp" / "Secrets.xcconfig")


def get_supabase_creds() -> tuple[str, str]:
    """Returns (url, key) using service key if available, else anon key."""
    secrets = load_secrets()
    url = os.environ.get("SUPABASE_URL") or secrets.get("SUPABASE_URL", "")
    key = (
        os.environ.get("SUPABASE_SERVICE_KEY")
        or secrets.get("SUPABASE_SERVICE_KEY")
        or os.environ.get("SUPABASE_ANON_KEY")
        or secrets.get("SUPABASE_ANON_KEY", "")
    )
    return url, key


def get_buildings_supabase_creds() -> tuple[str, str]:
    """Returns (url, key) for the buildings Supabase project."""
    secrets = load_secrets()
    url = os.environ.get("BUILDINGS_SUPABASE_URL") or secrets.get("BUILDINGS_SUPABASE_URL", "")
    key = (
        os.environ.get("BUILDINGS_SUPABASE_SERVICE_KEY")
        or secrets.get("BUILDINGS_SUPABASE_SERVICE_KEY")
        or os.environ.get("BUILDINGS_SUPABASE_ANON_KEY")
        or secrets.get("BUILDINGS_SUPABASE_ANON_KEY", "")
    )
    return url, key


def get_grok_key() -> str:
    """Grok / xAI API key — used by the LoreInserter quality gate and Jink-voice rewrite."""
    secrets = load_secrets()
    return (
        os.environ.get("GROK_API_KEY")
        or os.environ.get("XAI_API_KEY")
        or secrets.get("GROK_API_KEY", "")
    )


# No Google key accessor here on purpose. Google Maps / 3D Tiles / Gemini were
# all removed from Jink on 2026-07-27 — MAPS_API_KEY and GEMINI_API_KEY were
# dead weight in the app, and the Maps key had leaked into a tracked doc and a
# tracked script. Google Sign-In is the only remaining Google dependency and it
# carries no secret (public OAuth client ID). Don't reintroduce a key loader
# here without a live caller.


# Back-compat shim: the lore pipeline migrated from Gemini to Grok.
# Existing seed scripts call get_gemini_key() and pass it as `gemini_key=` —
# both surfaces now resolve to the Grok key without touching every script.
def get_gemini_key() -> str:
    return get_grok_key()


# ── LLM call ──────────────────────────────────────────────────────────────────
# Single place the seed scripts talk to an LLM. Until 2026-07-27 nine of them
# each built their own Google endpoint URL with the key in a query string, while
# get_gemini_key() had already been switched to return the *Grok* key — so every
# one of those calls was dead, and running one would have sent our xAI key to
# Google. Replaced with this shared helper; don't reintroduce a per-script URL.

GROK_URL = "https://api.x.ai/v1/chat/completions"
GROK_MODEL = "grok-3-mini"


async def grok_complete(client, prompt: str, *, max_tokens: int = 350,
                        temperature: float = 0.4, key: str | None = None) -> str:
    """POST a single-turn prompt to xAI, return the response text ("" on failure).

    `client` is an httpx.AsyncClient. Mirrors the payload shape in
    lore_insert.py, which is the known-good caller. The key travels in an
    Authorization header, never a URL.
    """
    api_key = key or get_grok_key()
    if not api_key:
        raise SystemExit("ERROR: Missing GROK_API_KEY")
    resp = await client.post(
        GROK_URL,
        json={
            "model": GROK_MODEL,
            "messages": [{"role": "user", "content": prompt}],
            "max_tokens": max_tokens,
            "temperature": temperature,
        },
        headers={"Authorization": f"Bearer {api_key}",
                 "Content-Type": "application/json"},
        timeout=30,
    )
    return resp.json()["choices"][0]["message"]["content"].strip()
