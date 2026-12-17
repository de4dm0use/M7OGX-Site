#!/usr/bin/env python3
"""Hourly unattended settlement from confirmed Live2Sport darts results.

Only exact player-pair matches and final, non-drawn scores are settled.
The public feed is rate-limited to one request per five seconds.
"""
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
    headers = {"Accept": "application/json"}
    # Never send the Supabase service-role key to the public sports feed.
    if url.startswith(BASE + "/"):
        headers["apikey"] = KEY
        headers["Authorization"] = "Bearer " + KEY
    if body is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    with urllib.request.urlopen(req, timeout=timeout) as res:
        raw = res.read()
        return json.loads(raw) if raw else {}


def score_pair(value):
    if isinstance(value, list) and len(value) >= 2:
        a, b = value[0], value[1]
    elif isinstance(value, dict):
        a = value.get("home", value.get("home_score", value.get("player1", value.get("p1", value.get("0")))))
        b = value.get("away", value.get("away_score", value.get("player2", value.get("p2", value.get("1")))))
    elif isinstance(value, str):
        m = re.search(r"(\d+)\s*[-–:]\s*(\d+)", value)
        if not m:
            return None
        a, b = m.group(1), m.group(2)
    else:
        return None
    try:
        return int(a), int(b)
    except (TypeError, ValueError):
        return None


def player_pair(event):
    # Stored values look like "Competition · Player A vs Player B".
    text = str(event or "").strip()
    if "·" in text:
        text = text.rsplit("·", 1)[1].strip()
    elif ":" in text:
        text = text.rsplit(":", 1)[1].strip()
    parts = re.split(r"\s+vs\s+", text, flags=re.IGNORECASE)
    if len(parts) != 2:
        return None
    clean = tuple(re.sub(r"\s+", " ", p).strip().casefold() for p in parts)
    return tuple(sorted(clean))


def main():
    print("Loading pending virtual bets from Supabase...", flush=True)
    query = urllib.parse.urlencode({"status": "eq.Pending", "select": "event"})
    rows = request(BASE + "/rest/v1/virtual_bets?" + query, timeout=30)
    events = {str(x.get("event") or "").strip() for x in rows if x.get("event")}
    if not events:
        print("No pending virtual bets. Nothing to settle.", flush=True)
        return

    pending_by_pair = {}
    for event in events:
        pair = player_pair(event)
        if pair:
            pending_by_pair.setdefault(pair, []).append(event)
    print(f"Found {len(events)} pending event names ({len(pending_by_pair)} player pairs).", flush=True)

    today = date.today()
    dates = [today - timedelta(days=i) for i in range(15)]
    by_event = {}
    successful_feed_days = 0
    for index, day in enumerate(dates):
        if index:
            time.sleep(5.1)
        params = urllib.parse.urlencode({
            "sport": "darts", "date": day.isoformat(),
            "status": "finished", "limit": 250
        })
        try:
            payload = request(FEED + "?" + params, timeout=12)
            raw = payload.get("matches", payload.get("data", [])) if isinstance(payload, dict) else payload
            if not isinstance(raw, list):
                print(f"Unexpected feed response for {day}: not a match list.", flush=True)
                continue
            successful_feed_days += 1
            for match in raw:
                home = match.get("home_team") or match.get("homeTeam")
                away = match.get("away_team") or match.get("awayTeam")
                if not home or not away:
                    continue
                pair_key = player_pair(f"{home} vs {away}")
                if not pair_key or pair_key not in pending_by_pair:
                    continue
                score = match.get("score") or {}
                if isinstance(score, str):
                    score = {"final": score}
                pair = score_pair(score.get("final") or score.get("live"))
                if not pair or pair[0] == pair[1]:
                    continue
                winner = home if pair[0] > pair[1] else away
                for stored_event in pending_by_pair[pair_key]:
                    by_event[stored_event.casefold()] = (stored_event, winner)
        except Exception as exc:
            print(f"Results feed unavailable for {day}: {exc}", flush=True)

    settled = 0
    for event_key, (event, winner) in by_event.items():
        try:
            result = request(
                BASE + "/rest/v1/rpc/settle_pending_match_from_feed",
                "POST",
                {"p_event": event, "p_winner": winner},
                timeout=30,
            )
            count = int((result or {}).get("bets_settled", 0))
            settled += count
            print(f"{event}: confirmed winner {winner}; settled {count} virtual bets.", flush=True)
        except Exception as exc:
            print(f"Settlement failed for {event}: {exc}", flush=True)

    print(
        f"Checked {len(events)} pending event names across {successful_feed_days}/{len(dates)} result-feed dates; "
        f"settled {settled} virtual bets.",
        flush=True,
    )
    if successful_feed_days == 0:
        raise RuntimeError("The results feed was unavailable for every date; no bets were settled.")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print("Worker failed:", exc, file=sys.stderr, flush=True)
        sys.exit(1)
