#!/usr/bin/env python3
"""Hourly unattended settlement from the public darts results feed."""
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
import urllib.error
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import date, timedelta

BASE = os.environ["SUPABASE_URL"].rstrip("/")
KEY = os.environ["SUPABASE_SERVICE_ROLE_KEY"]
FEED = "https://live2sport.com/api/v1/matches"


def request(url, method="GET", payload=None, timeout=20, attempts=3):
    body = None if payload is None else json.dumps(payload).encode()
    headers = {"Accept": "application/json", "User-Agent": "PerezDarts-Settlement/1.0"}
    # Never send the Supabase service-role key to the public sports feed.
    if url.startswith(BASE + "/"):
        headers["apikey"] = KEY
        headers["Authorization"] = "Bearer " + KEY
    if body is not None:
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=body, headers=headers, method=method)
    last_error = None
    for attempt in range(attempts):
        try:
            with urllib.request.urlopen(req, timeout=timeout) as res:
                raw = res.read()
                return json.loads(raw) if raw else {}
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
            last_error = exc
            if attempt + 1 < attempts:
                time.sleep(2 ** attempt)
    raise RuntimeError(f"Request failed after {attempts} attempts: {url}: {last_error}")


def score_pair(value):
    if isinstance(value, list) and len(value) >= 2:
        a, b = value[0], value[1]
    elif isinstance(value, dict):
        a = value.get("home", value.get("home_score", value.get("player1", value.get("p1", value.get("0")))))
        b = value.get("away", value.get("away_score", value.get("player2", value.get("p2", value.get("1")))))
    elif isinstance(value, str):
        match = re.search(r"(\d+)\s*[-–:]\s*(\d+)", value)
        if not match:
            return None
        a, b = match.group(1), match.group(2)
    else:
        return None
    try:
        return int(a), int(b)
    except (TypeError, ValueError):
        return None


def event_name(match):
    home = match.get("home_team") or match.get("homeTeam") or "TBC"
    away = match.get("away_team") or match.get("awayTeam") or "TBC"
    return (match.get("league") or "Darts") + " · " + home + " vs " + away


def fetch_day(day):
    url = FEED + "?" + urllib.parse.urlencode({
        "sport": "darts", "date": day.isoformat(), "limit": 250
    })
    payload = request(url, timeout=20, attempts=2)
    raw = payload.get("matches", payload.get("data", [])) if isinstance(payload, dict) else payload
    return raw if isinstance(raw, list) else []


def main():
    query = urllib.parse.urlencode({"status": "eq.Pending", "select": "event"})
    try:
        rows = request(BASE + "/rest/v1/virtual_bets?" + query, timeout=25, attempts=3)
    except Exception as exc:
        raise RuntimeError("Could not read pending bets from Supabase: " + str(exc)) from exc

    events = {str(row.get("event") or "").strip() for row in rows if row.get("event")}
    if not events:
        print("No pending bets. Nothing to settle.")
        return

    today = date.today()
    dates = [today - timedelta(days=i) for i in range(15)]
    matches = []
    feed_failures = []
    # Parallel date lookups prevent one slow feed response from consuming the whole job.
    with ThreadPoolExecutor(max_workers=5) as pool:
        futures = {pool.submit(fetch_day, day): day for day in dates}
        for future in as_completed(futures):
            day = futures[future]
            try:
                matches.extend(future.result())
            except Exception as exc:
                feed_failures.append((day.isoformat(), str(exc)))
                print("Feed unavailable for", day.isoformat(), ":", exc)

    if not matches:
        raise RuntimeError(
            f"Results feed returned no usable match data for all {len(dates)} dates; "
            "leaving every pending bet unchanged for the next run."
        )

    pending_keys = {event.casefold() for event in events}
    by_event = {}
    for match in matches:
        if str(match.get("status", "")).lower() != "finished":
            continue
        event = event_name(match)
        if event.casefold() not in pending_keys:
            continue
        score = match.get("score") or {}
        pair = score_pair(score.get("final") or score.get("live"))
        if pair and pair[0] != pair[1]:
            by_event[event.casefold()] = (event, match, pair)

    settled = 0
    for event, match, pair in by_event.values():
        winner = (
            match.get("home_team") or match.get("homeTeam")
            if pair[0] > pair[1]
            else match.get("away_team") or match.get("awayTeam")
        )
        if not winner:
            continue
        result = request(
            BASE + "/rest/v1/rpc/settle_pending_match_from_feed",
            "POST",
            {"p_event": event, "p_winner": winner},
            timeout=25,
            attempts=3,
        )
        count = int(result.get("bets_settled", 0))
        settled += count
        print(f"{event}: {winner} won; settled {count} virtual bets.")

    print(
        f"Checked {len(events)} pending match names across {len(dates)} dates; "
        f"settled {settled} bets; feed date failures: {len(feed_failures)}."
    )


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print("Worker failed:", exc, file=sys.stderr)
        sys.exit(1)
