import os
import sys
import requests
import json
from collections import defaultdict

SUPABASE_URL = os.environ.get("BUILDINGS_SUPABASE_URL", "")
SUPABASE_KEY = os.environ.get("BUILDINGS_SUPABASE_ANON_KEY", "")
if not SUPABASE_URL or not SUPABASE_KEY:
    sys.exit("Set BUILDINGS_SUPABASE_URL and BUILDINGS_SUPABASE_ANON_KEY env vars.")

HEADERS = {
    "apikey": SUPABASE_KEY,
    "Authorization": f"Bearer {SUPABASE_KEY}",
    "Content-Type": "application/json",
}

def analyze_duplicates():
    url = f"{SUPABASE_URL}/rest/v1/buildings_full_merge_scanning"
    
    print("--- 1. Checking BBL 1008630081 (Row 20) ---")
    r = requests.get(url, headers=HEADERS, params={"bbl": "eq.1008630081.0"})
    if r.status_code == 200:
        rows = r.json()
        for row in rows:
            print(f"ID: {row['id']}, BIN: {row['bin']}, Address: {row['address']}, Name: {row['building_name']}")
    
    print("\n--- 2. Checking BIN 1015862 (ESB) ---")
    r = requests.get(url, headers=HEADERS, params={"bin": "eq.1015862.0"})
    if r.status_code == 200:
        rows = r.json()
        for row in rows:
            print(f"ID: {row['id']}, BIN: {row['bin']}, Address: {row['address']}, Name: {row['building_name']}")

    print("\n--- 3. Checking for Address duplicates for '350 Fifth Avenue' ---")
    r = requests.get(url, headers=HEADERS, params={"address": "eq.350 Fifth Avenue"})
    if r.status_code == 200:
        rows = r.json()
        for row in rows:
            print(f"ID: {row['id']}, BIN: {row['bin']}, BBL: {row['bbl']}, Name: {row['building_name']}")

if __name__ == "__main__":
    analyze_duplicates()
