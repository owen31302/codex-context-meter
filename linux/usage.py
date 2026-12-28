"""Local preferences and numeric usage history."""

from collections import defaultdict
from contextlib import closing
from datetime import datetime, timedelta
from decimal import Decimal, InvalidOperation
import json
import os
from pathlib import Path
import sqlite3
from tempfile import NamedTemporaryFile
import time

from meter import HOME

STATE = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "codex-context-meter"
SETTINGS = Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")) / "codex-context-meter.json"


def thresholds():
    try:
        data = json.loads(SETTINGS.read_text())
        yellow, red = data["yellow"], data["red"]
        if type(yellow) is int and type(red) is int and 1 <= yellow < red <= 100:
            return yellow, red
    except (OSError, ValueError, KeyError, TypeError):
        pass
    return 75, 90


def write_atomic(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as temp:
        temp.write(text)
    Path(temp.name).replace(path)


def database():
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    db = sqlite3.connect(STATE / "usage.sqlite3", timeout=3)
    db.execute("""CREATE TABLE IF NOT EXISTS quota
                  (sampled INTEGER PRIMARY KEY, used REAL, resets INTEGER)""")
    db.execute("CREATE TABLE IF NOT EXISTS spend (sampled INTEGER PRIMARY KEY, data TEXT)")
    return db


def spending(window):
    if not window:
        return None
    try:
        used = Decimal(str(window["used"]))
        cap = Decimal(str(window["limit"])) if window.get("limit") is not None else None
        reset = window["resetsAt"]
        if not used.is_finite() or used < 0 or type(reset) is not int:
            return None
        if cap is not None and (not cap.is_finite() or cap < 0):
            return None
        return used, cap, reset, window.get("unit") or "credit"
    except (InvalidOperation, KeyError, TypeError):
        return None


def save_sample(window, sampled, spend=None):
    with closing(database()) as db, db:
        if window and isinstance(window.get("resetsAt"), int):
            db.execute("INSERT OR REPLACE INTO quota VALUES (?, ?, ?)",
                       (int(sampled), window["usedPercent"], window["resetsAt"]))
        if spending(spend):
            db.execute("INSERT OR REPLACE INTO spend VALUES (?, ?)", (int(sampled), json.dumps(spend)))
        cutoff = time.time() - 90 * 86400
        db.execute("DELETE FROM quota WHERE sampled < ?", (cutoff,))
        db.execute("DELETE FROM spend WHERE sampled < ?", (cutoff,))


def spend_history():
    with closing(database()) as db:
        samples = db.execute("SELECT sampled, data FROM spend ORDER BY sampled").fetchall()
    return [(sampled, value) for sampled, raw in samples if (value := spending(json.loads(raw)))]


def history(days):
    current = datetime.now().astimezone().date()
    start = current - timedelta(days=days - 1)
    totals = defaultdict(lambda: [0, 0, 0, 0])
    sources = [*HOME.glob("sessions/*/*/*/rollout-*.jsonl"),
               *HOME.glob("archived_sessions/rollout-*.jsonl")]
    seen = set()
    for path in sources:
        if path.name in seen:
            continue
        seen.add(path.name)
        previous = (0, 0, 0, 0)
        try:
            if datetime.fromtimestamp(path.stat().st_mtime).date() < start:
                continue
            with path.open("rb") as stream:
                for line in stream:
                    if b'"token_count"' not in line or b'"total_token_usage"' not in line:
                        continue
                    try:
                        record = json.loads(line)
                        payload = record["payload"]
                        if record["type"] != "event_msg" or payload["type"] != "token_count":
                            continue
                        raw = payload["info"]["total_token_usage"]
                        date = datetime.fromisoformat(record["timestamp"]).astimezone().date()
                        numbers = tuple(raw.get(key, 0) for key in (
                            "cached_input_tokens", "input_tokens", "output_tokens", "total_tokens"))
                        if any(type(value) is not int or value < 0 for value in numbers):
                            continue
                    except (ValueError, TypeError, KeyError, AttributeError):
                        continue
                    if previous[3] == numbers[3]:
                        continue
                    before = previous if previous[3] <= numbers[3] else (0, 0, 0, 0)
                    previous = numbers
                    cached, inputs, output, total = (max(0, new - old) for new, old in zip(numbers, before))
                    cached = min(cached, inputs)
                    if start <= date <= current:
                        for index, count in enumerate((cached, inputs - cached, output,
                                                       max(0, total - inputs - output))):
                            totals[date][index] += count
        except OSError:
            continue
    with closing(database()) as db:
        samples = db.execute("SELECT sampled, used, resets FROM quota WHERE sampled >= ? ORDER BY sampled",
                             (datetime.combine(start, datetime.min.time()).timestamp(),)).fetchall()
    return [(start + timedelta(days=index), totals[start + timedelta(days=index)])
            for index in range(days)], samples
