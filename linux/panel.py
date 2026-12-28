"""Render fixed-size ARGB frames for the COSMIC shared-memory panel client."""

from concurrent.futures import ThreadPoolExecutor
import math
import os
import select
import sqlite3
import sys
import time

import cairo

from meter import context_balance, quota_remaining, quotas, recent
import popup
from usage import save_sample, thresholds


WIDTH, HEIGHT = 252, 38
DISPLAY_SCALE = 1.5


def render(reading, window, limits):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, WIDTH, HEIGHT)
    pen = cairo.Context(surface)
    pen.scale(DISPLAY_SCALE, DISPLAY_SCALE)
    ratio = min(1, max(0, reading[0] / reading[1])) if reading else 0
    balance, filled = context_balance(reading) if reading else (None, 0)
    context = f"{balance}%" if balance is not None else "—"
    quota = f"{quota_remaining(window):g}% 5h" if window else None

    pen.set_font_size(12)
    pen.select_font_face("Open Sans")
    context_width = pen.text_extents(context).x_advance
    pen.select_font_face("Open Sans", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
    quota_width = pen.text_extents(quota).x_advance if quota else 0
    group_width = 12 + 6 + 43.5 + 5 + context_width + (17 + quota_width if quota else 0)
    x = (WIDTH / DISPLAY_SCALE - group_width) / 2
    middle = HEIGHT / (2 * DISPLAY_SCALE)
    ink = (0.95, 0.96, 0.97)
    pen.set_source_rgb(*ink)
    pen.set_line_width(1.2)
    pen.arc(x + 6, middle, 5.4, 0, math.tau)
    pen.stroke()
    for angle in (math.pi, 1.25 * math.pi, 1.5 * math.pi, 1.75 * math.pi, math.tau):
        pen.arc(x + 6 + 3.5 * math.cos(angle), middle + 3.5 * math.sin(angle), 0.42, 0, math.tau)
        pen.fill()
    pen.move_to(x + 6, middle + 1.4)
    pen.line_to(x + 7.5, middle - 1.9)
    pen.stroke()

    x += 18
    yellow, red = limits
    color = ((1, 0.34, 0.34) if ratio * 100 >= red else
             (1, 0.79, 0) if ratio * 100 >= yellow else (0.36, 0.73, 1))
    for index in range(10):
        left = x + index * 4.5
        pen.rectangle(left + 0.35, middle - 3.65, 2.3, 7.3)
        if index < filled:
            pen.set_source_rgb(*color)
            pen.fill()
        else:
            pen.set_source_rgba(*ink, 0.64)
            pen.set_line_width(0.65)
            pen.stroke()

    x += 48.5
    pen.set_source_rgb(*ink)
    pen.select_font_face("Open Sans")
    ascent, descent, *_ = pen.font_extents()
    baseline = middle + (ascent - descent) / 2
    pen.move_to(x, baseline)
    pen.show_text(context)
    if quota:
        pen.arc(x + context_width + 8.5, middle + 0.5, 0.85, 0, math.tau)
        pen.fill()
        pen.select_font_face("Open Sans", cairo.FONT_SLANT_NORMAL, cairo.FONT_WEIGHT_BOLD)
        pen.move_to(x + context_width + 17, baseline)
        pen.show_text(quota)
    surface.flush()
    return bytes(surface.get_data())


def read_account():
    return quotas(include_spend=True)


def main():
    reads = ((recent, 5), (read_account, 60))
    due = {read: 0 for read, _ in reads}
    pending = {}
    rows, windows = [], {}
    sampled = None
    previous = None
    failed = ready = False
    commands = b""
    with ThreadPoolExecutor(max_workers=2) as executor:
        while True:
            now = time.monotonic()
            for read, interval in reads:
                job = pending.get(read)
                if job is not None and job.done():
                    try:
                        value = job.result()
                        if read is recent:
                            rows = value
                        else:
                            windows = value
                            sampled = time.time()
                            failed = False
                            try:
                                save_sample(windows.get(300), sampled, windows.get("spend"))
                            except (OSError, sqlite3.Error):
                                print("Context Meter could not save a quota sample", file=sys.stderr)
                    except Exception as error:
                        print(f"Context Meter {read.__name__} refresh failed: {type(error).__name__}",
                              file=sys.stderr)
                        if read is recent:
                            rows = []
                        else:
                            failed = True
                    del pending[read]
                if read not in pending and now >= due[read]:
                    pending[read] = executor.submit(read)
                    due[read] = now + interval

            reading = rows[0][2] if rows else None
            busy = read_account in pending
            limits = thresholds()
            state = (rows, windows, sampled, failed, busy, int(time.time()) // 60, limits)
            if state != previous:
                menu = popup.render(rows, windows, sampled, failed, busy)
                sys.stdout.buffer.write(render(reading, windows.get(300), limits) + menu)
                sys.stdout.buffer.flush()
                previous = state
            if not ready and reading and 300 in windows and 10080 in windows:
                print("Context Meter loaded all three remaining percentages", file=sys.stderr)
                ready = True

            if select.select([sys.stdin], [], [], 0.25)[0]:
                chunk = os.read(sys.stdin.fileno(), 4096)
                if not chunk:
                    return
                commands += chunk
                while b"\n" in commands:
                    line, commands = commands.split(b"\n", 1)
                    try:
                        if popup.action(*map(int, line.split()), rows) == "refresh":
                            due.update({read: 0 for read, _ in reads if read not in pending})
                    except (OSError, ValueError, TypeError) as error:
                        print(f"Context Meter action failed: {type(error).__name__}", file=sys.stderr)


if __name__ == "__main__":
    main()
