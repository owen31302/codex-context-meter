#!/usr/bin/python3
import argparse
from contextlib import closing
from datetime import datetime
import json
import math
import os
from pathlib import Path
import selectors
import sqlite3
import subprocess
import time

HOME = Path(os.environ.get("CODEX_HOME", Path.home() / ".codex")).expanduser()


def latest_context(path):
    path = Path(path).resolve()
    roots = [(HOME / directory).resolve() for directory in ("sessions", "archived_sessions")]
    if path.suffix != ".jsonl" or not any(path.is_relative_to(root) for root in roots):
        return None
    with path.open("rb") as file:
        offset = file.seek(0, os.SEEK_END)
        carry = b""
        trailing = True
        while offset:
            size = min(offset, 65536)
            offset -= size
            file.seek(offset)
            lines = (file.read(size) + carry).split(b"\n")
            carry = lines.pop(0) if offset else b""
            for line in reversed(lines):
                if trailing:
                    trailing = False
                    continue
                if b'"token_count"' not in line and b'"compacted"' not in line:
                    continue
                try:
                    record = json.loads(line)
                except (ValueError, UnicodeError):
                    continue
                if record.get("type") == "compacted":
                    return None
                payload = record.get("payload") or {}
                info = payload.get("info")
                if record.get("type") == "event_msg" and payload.get("type") == "token_count" and info:
                    used = (info.get("last_token_usage") or {}).get("total_tokens")
                    limit = info.get("model_context_window")
                    return (used, limit) if type(used) is int and type(limit) is int and 0 <= used and limit > 0 else None
    return None


def recent():
    uri = (HOME / "state_5.sqlite").resolve().as_uri() + "?mode=ro"
    with closing(sqlite3.connect(uri, uri=True, timeout=2)) as db:
        rows = db.execute("""
            SELECT id, COALESCE(NULLIF(name,''),NULLIF(title,''),'Untitled conversation'), rollout_path
            FROM threads
            WHERE source = 'vscode' AND originator = 'Codex Desktop'
              AND archived = 0 AND attached_thread_parent_id IS NULL AND preview <> ''
            ORDER BY recency_at_ms DESC, id DESC LIMIT 3
        """).fetchall()
    conversations = []
    for thread_id, title, path in rows:
        try:
            reading = latest_context(path)
        except (OSError, TypeError, ValueError):
            reading = None
        conversations.append((thread_id, title, reading))
    return conversations


def quotas(include_spend=False):
    with subprocess.Popen(["codex", "app-server", "--listen", "stdio://"],
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process, selectors.DefaultSelector() as selector:
        buffer = b""
        deadline = time.monotonic() + 12
        selector.register(process.stdout, selectors.EVENT_READ)

        def send(message):
            process.stdin.write(json.dumps(message).encode() + b"\n")
            process.stdin.flush()

        def receive(request_id):
            nonlocal buffer
            while time.monotonic() < deadline:
                while b"\n" in buffer:
                    line, buffer = buffer.split(b"\n", 1)
                    response = json.loads(line)
                    if response.get("id") == request_id:
                        if "result" not in response:
                            raise RuntimeError("Codex declined the request")
                        return response["result"]
                if not selector.select(max(0, deadline - time.monotonic())):
                    break
                chunk = os.read(process.stdout.fileno(), 65536)
                if not chunk or len(buffer) > 2_000_000:
                    break
                buffer += chunk
            raise RuntimeError("No account response from Codex")

        try:
            send({"id": 1, "method": "initialize", "params": {
                "clientInfo": {"name": "codex_context_meter_popos", "version": "0.1.0"}}})
            receive(1)
            send({"method": "initialized"})
            send({"id": 2, "method": "account/rateLimits/read"})
            result = receive(2)
        finally:
            if process.poll() is None:
                process.kill()
    rate = (result.get("rateLimitsByLimitId") or {}).get("codex") or result.get("rateLimits") or {}
    windows = {window["windowDurationMins"]: window for key in ("primary", "secondary")
            if (window := rate.get(key)) and isinstance(window.get("usedPercent"), (int, float))
            and window.get("windowDurationMins") in (300, 10080)}
    if include_spend:
        spend = rate.get("individualLimit")
        if isinstance(spend, dict) and spend.get("unit", "credit") in ("usd", "credit"):
            windows["spend"] = {key: spend.get(key) for key in ("used", "limit", "resetsAt", "unit")}
    return windows


def context_balance(reading):
    used, limit = reading
    left = 1 - min(1, max(0, used / limit))
    return math.floor(left * 100 + 0.5), math.floor(left * 10 + 0.5)


def quota_remaining(window):
    return max(0, min(100, 100 - window["usedPercent"]))


def quota_text(window):
    text = f"{quota_remaining(window):g}% left"
    reset = window.get("resetsAt")
    if type(reset) is int:
        minutes = max(0, (reset - int(time.time()) + 59) // 60)
        hours, minutes = divmod(minutes, 60)
        text += f" · resets in {hours}h {minutes:02d}m"
        text += datetime.fromtimestamp(reset).strftime(" (%b %d, %H:%M)")
    return text


def main():
    parser = argparse.ArgumentParser(description="Codex Context Meter for Pop!_OS")
    parser.add_argument("--check", action="store_true", help="Check data sources without opening a window")
    args = parser.parse_args()
    if args.check:
        failed = False
        try:
            rows = recent()
            print(f"Local desktop conversations: {len(rows)}, with context readings: {sum(bool(row[2]) for row in rows)}")
        except (OSError, sqlite3.Error):
            print("Local desktop conversations: unavailable")
            failed = True
        try:
            windows = quotas()
            print(f"Account quota windows available: {', '.join(map(str, sorted(windows))) or 'none'}")
        except (OSError, ValueError, RuntimeError):
            print("Account quota: unavailable")
            failed = True
        return int(failed)

    from desktop import run
    return run(recent, quotas, quota_text)


if __name__ == "__main__":
    raise SystemExit(main())
