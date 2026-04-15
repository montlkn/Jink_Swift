import requests
import json
from collections import defaultdict

SUPABASE_URL = "https://cglsuoymdcchrxyzofjb.supabase.co"
SUPABASE_KEY = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImNnbHN1b3ltZGNjaHJ4eXpvZmpiIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NTk2NzYyNTIsImV4cCI6MjA3NTI1MjI1Mn0.4GqCKT3fe8HTDTx_O5BTYe7m4TXOWgKYkAdmZfl4jG0"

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
