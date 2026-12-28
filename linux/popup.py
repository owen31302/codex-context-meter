"""Software-rendered contents and actions for the panel dropdown."""

from datetime import datetime
import os
from pathlib import Path
import subprocess
import sys
from uuid import UUID

import cairo
import gi

gi.require_version("Pango", "1.0")
gi.require_version("PangoCairo", "1.0")
gi.require_foreign("cairo")
from gi.repository import Pango, PangoCairo

from meter import five_hour_remaining, quota_text
from usage import spending, thresholds

WIDTH, HEIGHT = 420, 470
BUFFER_SCALE = 2


def text_layout(pen, label, size, bold, width):
    layout = PangoCairo.create_layout(pen)
    font = Pango.FontDescription.from_string("Open Sans, Noto Sans CJK TC")
    font.set_absolute_size(size * Pango.SCALE)
    font.set_weight(Pango.Weight.BOLD if bold else Pango.Weight.NORMAL)
    layout.set_font_description(font)
    layout.set_single_paragraph_mode(True)
    layout.set_width(width * Pango.SCALE)
    layout.set_ellipsize(Pango.EllipsizeMode.END)
    layout.set_text(" ".join(str(label).replace("\x00", "").split()), -1)
    return layout


def render(rows, windows, sampled, failed, busy):
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, WIDTH * BUFFER_SCALE, HEIGHT * BUFFER_SCALE)
    surface.set_device_scale(BUFFER_SCALE, BUFFER_SCALE)
    pen = cairo.Context(surface)

    def box(x, y, width, height, color):
        pen.set_source_rgb(*color)
        pen.rectangle(x, y, width, height)
        pen.fill()

    def text(x, y, label, size=15, muted=False, bold=False, width=389):
        layout = text_layout(pen, label, size, bold, width)
        pen.set_source_rgb(*((0.72, 0.75, 0.80) if muted else (0.95, 0.96, 0.98)))
        pen.move_to(x, y - layout.get_baseline() / Pango.SCALE)
        PangoCairo.show_layout(pen, layout)

    def button(x, y, width, title):
        box(x, y, width, 27, (0.22, 0.25, 0.30))
        text(x + 7, y + 18, title, 13, width=width - 12)

    box(0, 0, WIDTH, HEIGHT, (0.111, 0.125, 0.15))
    text(16, 33, "Codex Context Meter", 18, bold=True)
    button(327, 15, 77, "Settings")
    box(16, 56, 388, 1, (0.27, 0.30, 0.34))
    text(16, 77, "Recent conversations", bold=True)
    if not rows:
        text(16, 105, "No recent conversations available", muted=True)
    warning, critical = thresholds()
    for index, (_, title, reading) in enumerate(rows):
        top = 87 + index * 65
        box(16, top, 388, 59, (0.15, 0.17, 0.20))
        text(25, top + 19, title, 15, width=365)
        if reading:
            used, limit = reading
            fraction = used / limit
            color = ((0.94, 0.36, 0.36) if fraction * 100 >= critical else
                     (0.98, 0.76, 0.34) if fraction * 100 >= warning else (0.45, 0.75, 0.98))
            for cell in range(10):
                box(25 + cell * 8, top + 32, 6, 9,
                    color if fraction * 10 > cell else (0.28, 0.31, 0.36))
            text(113, top + 42, f"{fraction:.0%} used", 14)
            text(25, top + 55, f"{used:,} / {limit:,} tokens", 11, muted=True)
        else:
            text(25, top + 42, "No context data", 14, muted=True)
        button(272, top + 29, 124, "Open to Compact")

    box(16, 283, 388, 1, (0.27, 0.30, 0.34))
    text(16, 304, "Account usage", bold=True)
    for duration, title, y in ((300, "5-hour", 325), (10080, "Weekly", 366)):
        window = windows.get(duration)
        text(16, y, title, bold=True)
        if window:
            used = window["usedPercent"]
            if duration == 300:
                text(106, y, f"{five_hour_remaining(window):g}% left")
            else:
                text(106, y, f"{used:g}% used  ·  {max(0, 100 - used):g}% left")
            countdown = quota_text(window).partition(" · ")[2]
            if countdown:
                text(106, y + 17, countdown.capitalize(), 12, muted=True)
        else:
            text(106, y, "Unavailable", muted=True)
    if spend := spending(windows.get("spend")):
        used, cap, reset, unit = spend
        amount = lambda value: f"${value:,.2f}" if unit == "usd" else f"{value:,.2f} credits"
        subtitle = f"Spend · {amount(used)} used"
        if cap is not None:
            subtitle += f" · {amount(max(0, cap - used))} left"
        subtitle += datetime.fromtimestamp(reset).strftime(" · resets %b %d")
        text(16, 396, subtitle, 11, muted=True)
    if sampled:
        stamp = datetime.fromtimestamp(sampled).strftime("%b %d, %H:%M")
        status = f"Last updated {stamp}" + (" · refresh failed" if failed else "")
        text(16, 409, status, 12, muted=True)
    elif busy:
        text(16, 409, "Checking account usage…", 12, muted=True)
    box(16, 422, 388, 1, (0.27, 0.30, 0.34))
    button(16, 433, 119, "Usage History")
    button(144, 433, 112, "Refreshing…" if busy else "Refresh")
    button(350, 433, 54, "Quit")
    surface.flush()
    return bytes(surface.get_data())


def launch(mode, *args):
    env = os.environ.copy()
    for key in ("WAYLAND_SOCKET", "COSMIC_PANEL_ID"):
        env.pop(key, None)
    subprocess.Popen([sys.executable, "-B", str(Path(__file__).with_name("details.py")), mode, *args],
                     env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                     stderr=subprocess.DEVNULL, start_new_session=True)


def action(x, y, rows):
    if 327 <= x <= 404 and 15 <= y <= 42:
        launch("settings")
    if 272 <= x <= 396 and 87 <= y < 282:
        index, offset = divmod(y - 87, 65)
        if 29 <= offset <= 56 and index < len(rows):
            launch("compact", str(UUID(rows[index][0])))
    if 433 <= y <= 460:
        if 16 <= x <= 135:
            launch("history")
        elif 144 <= x <= 256:
            return "refresh"
        elif 350 <= x <= 404:
            launch("quit")
    return None
