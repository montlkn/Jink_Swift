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


def get_google_maps_key() -> str:
    """Google Maps / 3D Tiles key.

    Env var only. MAPS_API_KEY was deliberately removed from Secrets.xcconfig
    on 2026-07-27 (it was dead code in the app and its value had been committed
    to a tracked doc), so scripts that still need it must supply it explicitly:

        MAPS_API_KEY=... python3 scripts/fetch_3d_tiles.py
    """
    return os.environ.get("MAPS_API_KEY") or os.environ.get("GOOGLE_MAPS_API_KEY", "")


# Back-compat shim: the lore pipeline migrated from Gemini to Grok.
# Existing seed scripts call get_gemini_key() and pass it as `gemini_key=` —
# both surfaces now resolve to the Grok key without touching every script.
def get_gemini_key() -> str:
    return get_grok_key()
