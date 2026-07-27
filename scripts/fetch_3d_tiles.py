#!/usr/bin/env python3
"""
fetch_3d_tiles.py
-----------------
Fetches Google Photorealistic 3D Tiles for a specific lat/lng and saves
the GLB meshes locally for import into Blender.

Usage:
    python3 scripts/fetch_3d_tiles.py

Requires: pip install requests
"""

import requests
import json
import os
import math
from urllib.parse import urljoin, urlparse, parse_qs, urlencode, urlunparse

# ── Config ────────────────────────────────────────────────────────────────────
from config import get_google_maps_key

API_KEY = get_google_maps_key()
if not API_KEY:
    raise SystemExit(
        "MAPS_API_KEY is not set. Run as:\n"
        "    MAPS_API_KEY=... python3 scripts/fetch_3d_tiles.py"
    )
ROOT_URL   = "https://tile.googleapis.com/v1/3dtiles/root.json"

# Target: 82-92 Beaver Street — The Cocoa Exchange Building, FiDi NYC
TARGET_LAT = 40.70528
TARGET_LNG = -74.00833

BUILDING_SLUG = "cocoa_exchange_82_beaver"
OUTPUT_DIR    = f"output/3d_tiles/{BUILDING_SLUG}"

# Stop refining when tile geometric error is below this (meters).
# 5m = block level, 2m = building level, 0.5m = facade level
MAX_ERROR  = 2.0
# Hard cap on tiles downloaded (safety)
MAX_TILES  = 40

# ─────────────────────────────────────────────────────────────────────────────
os.makedirs(OUTPUT_DIR, exist_ok=True)
session    = requests.Session()
tile_count = 0


def add_key(url: str) -> str:
    """Append or replace the API key in a URL, unless it's a pre-signed Google URL."""
    if "/files/" in url:
        return url
    parsed = urlparse(url)
    params = parse_qs(parsed.query)
    params["key"] = [API_KEY]
    new_query = urlencode({k: v[0] for k, v in params.items()})
    return urlunparse(parsed._replace(query=new_query))


def fetch_json(url: str) -> dict:
    resp = session.get(add_key(url), timeout=30)
    resp.raise_for_status()
    return resp.json()


def download_file(url: str, path: str) -> int:
    resp = session.get(add_key(url), timeout=60, stream=True)
    resp.raise_for_status()
    with open(path, "wb") as f:
        for chunk in resp.iter_content(8192):
            f.write(chunk)
    return os.path.getsize(path)


def point_in_region(lat: float, lng: float, region: list) -> bool:
    """Region = [west, south, east, north, minH, maxH] in RADIANS."""
    w, s, e, n = region[0], region[1], region[2], region[3]
    lat_r = math.radians(lat)
    lng_r = math.radians(lng)
    return s <= lat_r <= n and w <= lng_r <= e


def resolve(base: str, uri: str) -> str:
    if uri.startswith("http"):
        return uri
    # Ensure base ends with / to treat it as a directory
    if not base.endswith("/"):
        base += "/"
    return urljoin(base, uri)


def process_tileset(url: str, depth: int = 0):
    """Entry point: fetch a tileset JSON and walk its root tile."""
    indent = "  " * depth
    print(f"{indent}↓ Tileset: {url[:80]}...")
    try:
        data = fetch_json(url)
    except Exception as e:
        print(f"{indent}  ✗ Failed: {e}")
        return

    root = data.get("root", {})
    base = url.rsplit("/", 1)[0] + "/"
    walk_tile(root, base, depth)


def walk_tile(tile: dict, base: str, depth: int):
    global tile_count
    if tile_count >= MAX_TILES:
        return

    indent       = "  " * depth
    geo_error    = tile.get("geometricError", 9999)
    bv           = tile.get("boundingVolume", {})
    children     = tile.get("children", [])
    content      = tile.get("content", {})
    content_uri  = content.get("uri", content.get("url", ""))

    # ── Bounding-volume check (only for region type — most common at top levels)
    if "region" in bv:
        if not point_in_region(TARGET_LAT, TARGET_LNG, bv["region"]):
            return  # outside our target area — skip entire subtree

    # ── Download content if present
    if content_uri:
        full_url = resolve(base, content_uri)
        ext = content_uri.split("?")[0].split(".")[-1].lower()

        if ext == "json":
            # External sub-tileset (very common in Google's tree)
            process_tileset(full_url, depth + 1)
            return

        elif ext in ("glb", "b3dm", "cmpt"):
            if geo_error <= MAX_ERROR or not children:
                fname = f"d{depth:02d}_{tile_count:03d}.glb"
                out   = os.path.join(OUTPUT_DIR, fname)
                print(f"{indent}  ✓ GLB  err={geo_error:.1f}m  →  {fname}")
                try:
                    size = download_file(full_url, out)
                    print(f"{indent}    {size/1024:.0f} KB saved")
                    tile_count += 1
                except Exception as e:
                    print(f"{indent}    ✗ {e}")
                return  # don't recurse further once we have this tile
        else:
            print(f"{indent}  ? Unknown content type: {ext}")

    # ── Recurse into children if we still need more detail
    if geo_error > MAX_ERROR:
        for child in children:
            walk_tile(child, base, depth + 1)


# ── Main ──────────────────────────────────────────────────────────────────────
print("=" * 60)
print(f"Google Photorealistic 3D Tiles — Test Fetch")
print(f"Building : {BUILDING_SLUG}")
print(f"Target   : {TARGET_LAT}, {TARGET_LNG}")
print(f"Max error: {MAX_ERROR}m  |  Max tiles: {MAX_TILES}")
print(f"Output   : {OUTPUT_DIR}/")
print("=" * 60)

process_tileset(ROOT_URL)

print("=" * 60)
if tile_count == 0:
    print("⚠️  No tiles downloaded.")
    print("   → Check that 'Map Tiles API' is enabled in Google Cloud Console")
    print("   → APIs & Services → Enable APIs → search 'Map Tiles API'")
else:
    print(f"✅  Done — {tile_count} tile(s) saved to {OUTPUT_DIR}/")
    print()
    print("Next steps:")
    print("  1. Open Blender")
    print("  2. File → Import → glTF 2.0 (.glb)")
    print(f"  3. Select all files in {OUTPUT_DIR}/")
    print("  4. Box-select surrounding buildings → Delete")
    print("  5. Set camera: Orthographic, bearing=45°, pitch=55°")
    print("  6. Render → Save PNG")
