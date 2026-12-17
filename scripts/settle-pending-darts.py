#!/usr/bin/env python3
"""Hourly unattended settlement from confirmed Live2Sport darts results."""
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
from datetime import date, timedelta

BASE = os.environ["SUPABASE_URL"].rstrip("/")
KEY = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
FEED = "https://live2sport.com/api/v1/matches"


def request(url, method="GET", payload=None, timeout=25):
    body = None if payload is None else json.dumps(payload).encode()
    headers = {"Accept": "application/json", "User-Agent": "PerezDarts-Settlement/1.0"}
    if url.startswith(BASE + "/"):
        headers["apikey"] = KEY
        headers["Authorization"] = "Bearer " + KEY
    if body is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as response:
        raw = response.read()
        return json.loads(raw) if raw else {}


def score_pair(value):
    if isinstance(value, list) and len(value) >= 2:
        a, b = value[0], value[1]
    elif isinstance(value, dict):
        a = value.get("home", value.get("home_score", value.get("player1", value.get("p1", value.get("0")))))
        b = value.get("away", value.get("away_score", value.get("player2", value.get("p2", value.get("1")))))
    elif isinstance(value, str):
        found = re.search(r"(\d+)\s*[-–:]\s*(\d+)", value)
        if not found:
            return None
        a, b = found.group(1), found.group(2)
    else:
        return None
    try:
        return int(a), int(b)
    except (TypeError, ValueError):
        return None


def pair_key(value):
    text = str(value or "").strip()
    if "·" in text:
        text = text.rsplit("·", 1)[1].strip()
    elif ":" in text:
        text = text.rsplit(":", 1)[1].strip()
    parts = re.split(r"\s+vs\s+", text, flags=re.IGNORECASE)
    if len(parts) != 2:
        return None
    normalized = [re.sub(r"\s+", " ", part).strip().casefold() for part in parts]
    return tuple(sorted(normalized))


def main():
    print("Loading pending virtual bets from Supabase...", flush=True)
    query = urllib.parse.urlencode({"status": "eq.Pending", "select": "event"})
    rows = request(BASE + "/rest/v1/virtual_bets?" + query, timeout=30)
    events = {str(row.get("event") or "").strip() for row in rows if row.get("event")}
    if not events:
        print("No pending virtual bets. Nothing to settle.", flush=True)
        return

    pending_by_pair = {}
    for event in events:
        key = pair_key(event)
        if key:
            pending_by_pair.setdefault(key, []).append(event)
    print(f"Found {len(events)} pending event names.", flush=True)

    # Live2Sport asks clients to poll no faster than once every five seconds.
    dates = [date.today() - timedelta(days=i) for i in range(15)]
    by_event = {}
    feed_successes = 0
    for index, day in enumerate(dates):
        if index:
            time.sleep(5.1)
        params = urllib.parse.urlencode({
            "sport": "darts", "date": day.isoformat(),
            "status": "finished", "limit": 250,
        })
        try:
            payload = request(FEED + "?" + params, timeout=12)
            matches = payload.get("matches", payload.get("data", [])) if isinstance(payload, dict) else payload
            if not isinstance(matches, list):
                print(f"Unexpected results response for {day.isoformat()}; skipped.", flush=True)
                continue
            feed_successes += 1
            for match in matches:
                home = match.get("home_team") or match.get("homeTeam")
                away = match.get("away_team") or match.get("awayTeam")
                if not home or not away:
                    continue
                key = pair_key(f"{home} vs {away}")
                if key not in pending_by_pair:
                    continue
                score = match.get("score") or {}
                if isinstance(score, str):
                    score = {"final": score}
                final_score = score_pair(score.get("final"))
                if not final_score or final_score[0] == final_score[1]:
                    continue
                winner = home if final_score[0] > final_score[1] else away
                for stored_event in pending_by_pair[key]:
                    by_event[stored_event] = winner
        except Exception as exc:
            print(f"Results feed unavailable for {day.isoformat()}: {exc}", flush=True)

    settled = 0
    for event, winner in by_event.items():
        try:
            result = request(
                BASE + "/rest/v1/rpc/settle_pending_match_from_feed",
                "POST", {"p_event": event, "p_winner": winner}, timeout=30,
            )
            count = int((result or {}).get("bets_settled", 0))
            settled += count
            print(f"{event}: {winner} won; settled {count} virtual bets.", flush=True)
        except Exception as exc:
            print(f"Settlement failed for {event}: {exc}", flush=True)

    print(
        f"Checked {len(events)} pending events across {feed_successes}/{len(dates)} dates; "
        f"settled {settled} virtual bets.",
        flush=True,
    )
    if feed_successes == 0:
        raise RuntimeError("Results feed unavailable for every date; pending bets were left unchanged.")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print("Worker failed:", exc, file=sys.stderr, flush=True)
        sys.exit(1)
