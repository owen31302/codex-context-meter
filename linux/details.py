"""Host desktop windows launched by the COSMIC popup."""

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime
import calendar
import json
import os
import re
from pathlib import Path
import subprocess
import sys
from uuid import UUID

import gi

gi.require_version("Gtk", "4.0")
gi.require_version("Gdk", "4.0")
gi.require_foreign("cairo")
from gi.repository import Gdk, GLib, GObject, Gtk

import usage


APPLET = "io.github.owen31302.CodexContextMeter.Panel"


def remove_panel_applet():
    config = Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")
    panel = config / "cosmic/com.system76.CosmicPanel.Panel/v1"
    entry = re.compile(rf'^ *"{re.escape(APPLET)}",? *\n', re.MULTILINE)
    for name in ("plugins_wings", "plugins_center"):
        path = panel / name
        try:
            before = path.read_text()
        except FileNotFoundError:
            continue
        after = entry.sub("", before)
        if before != after:
            usage.write_atomic(path, after)


def settings(window):
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
    window.set_child(box)
    fields = []
    for name, value in zip(("Yellow warning (%)", "Red warning (%)"), usage.thresholds()):
        box.append(Gtk.Label(label=name, xalign=0))
        field = Gtk.SpinButton.new_with_range(1, 100, 1)
        field.set_value(value)
        box.append(field)
        fields.append(field)
    feedback = Gtk.Label(xalign=0, wrap=True)
    box.append(feedback)
    save = Gtk.Button(label="Save")
    box.append(save)
    startup = Gtk.CheckButton(label="Start at login", active=True)
    box.append(startup)
    box.append(Gtk.Label(
        label="Unchecking removes this applet from the panel. Add it again in COSMIC panel settings.",
        xalign=0, wrap=True,
    ))

    def set_startup(button):
        if button.get_active():
            return
        try:
            remove_panel_applet()
        except OSError:
            feedback.set_text("Could not remove the applet from the COSMIC panel.")
            button.set_active(True)
            return
        button.set_sensitive(False)

    startup.connect("toggled", set_startup)

    def apply(_):
        yellow, red = (field.get_value_as_int() for field in fields)
        if yellow >= red:
            feedback.set_text("Yellow must be lower than red.")
            return
        try:
            usage.write_atomic(usage.SETTINGS, json.dumps({"yellow": yellow, "red": red}) + "\n")
        except OSError:
            feedback.set_text("Could not save the settings.")
            return
        window.close()

    save.connect("clicked", apply)
    return box


def history_view(window):
    box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12)
    window.set_child(box)
    window.set_default_size(680, 525)
    switch = Gtk.DropDown.new_from_strings(["7 days", "30 days", "90 days"])
    box.append(switch)
    status = Gtk.Label(xalign=0)
    box.append(status)
    for title in ("5-hour quota usage", "Daily Codex tokens"):
        label = Gtk.Label(label=title, xalign=0)
        label.add_css_class("heading")
        box.append(label)
        chart = Gtk.DrawingArea(content_height=150)
        box.append(chart)
        if title.startswith("5-hour"):
            quota_chart = chart
        else:
            token_chart = chart
    box.append(Gtk.Label(label="Blue: cached input   Green: uncached input   Amber: output   Gray: unclassified",
                         xalign=0, wrap=True))

    balance = Gtk.Label(xalign=0, wrap=True)
    box.append(balance)

    def read_history(days):
        return (*usage.history(days), usage.spend_history())

    palette = ((0.41, 0.68, 0.99), (0.38, 0.77, 0.56), (0.94, 0.70, 0.30), (0.63, 0.65, 0.71))
    current = {"days": [], "samples": [], "generation": 0}
    executor = ThreadPoolExecutor(max_workers=1)
    window.connect("close-request", lambda _: (executor.shutdown(wait=False, cancel_futures=True), False)[1])

    def axis_text(pen, text, x, y, align=0):
        pen.set_source_rgb(0.66, 0.68, 0.72)
        pen.select_font_face("Open Sans")
        pen.set_font_size(11)
        pen.move_to(x - pen.text_extents(text).x_advance * align, y)
        pen.show_text(text)

    def grid(pen, width, height, labels):
        left, right, top, bottom = 50, width - 14, 12, height - 22
        for index, label in enumerate(labels):
            y = top + (bottom - top) * index / (len(labels) - 1)
            pen.set_source_rgba(0.62, 0.65, 0.69, 0.24)
            pen.set_line_width(1)
            pen.move_to(left, y)
            pen.line_to(right, y)
            pen.stroke()
            axis_text(pen, label, left - 7, y + 4, 1)
        return left, right, top, bottom

    def draw_quota(_, pen, width, height):
        left, right, top, bottom = grid(pen, width, height, ("100%", "75%", "50%", "25%", "0%"))
        samples = current["samples"]
        if not samples:
            axis_text(pen, "No quota samples", (left + right) / 2, (top + bottom) / 2, 0.5)
            return
        first = samples[0][0]
        span = max(60, samples[-1][0] - first)
        for index in range(5):
            fraction = index / 4
            date = datetime.fromtimestamp(first + span * fraction)
            label = date.strftime("%m/%d %H:%M")
            axis_text(pen, label, left + (right - left) * fraction, height - 5, fraction)
        pen.set_line_width(2)
        last_reset = None
        for sampled, used, reset in samples:
            x = left + (sampled - first) / span * (right - left)
            y = bottom - min(100, max(0, used)) / 100 * (bottom - top)
            if last_reset is not None and abs(reset - last_reset) > 300:
                pen.stroke()
                pen.set_source_rgba(0.66, 0.68, 0.73, 0.45)
                pen.set_dash([3, 3])
                pen.move_to(x, top)
                pen.line_to(x, bottom)
                pen.stroke()
                pen.set_dash([])
            pen.set_source_rgb(*palette[0])
            if not pen.has_current_point():
                pen.move_to(x, y)
                pen.line_to(x + 0.5, y)
            else:
                pen.line_to(x, y)
            last_reset = reset
        pen.stroke()

    def draw_tokens(_, pen, width, height):
        days = current["days"]
        scale = max((sum(counts) for _, counts in days), default=0)

        def compact(value):
            for unit, threshold in (("B", 1e9), ("M", 1e6), ("K", 1e3)):
                if value >= threshold:
                    return f"{value / threshold:.3g}{unit}"
            return str(round(value))

        left, right, top, bottom = grid(pen, width, height, (compact(scale), compact(scale / 2), "0"))
        if not days:
            return
        step = (right - left) / len(days)
        tick_indices = {round(index * (len(days) - 1) / 6) for index in range(7)}
        for index, (date, counts) in enumerate(days):
            x = left + index * step
            if index in tick_indices:
                alignment = 0 if index == 0 else 1 if index == len(days) - 1 else 0.5
                axis_text(pen, date.strftime("%m/%d"), x + step * alignment, height - 5, alignment)
            y = bottom
            for color, count in zip(palette, counts):
                if not count:
                    continue
                segment = count / scale * (bottom - top)
                y -= segment
                pen.set_source_rgb(*color)
                pen.rectangle(x + 1, y, max(1, step - 2), segment)
                pen.fill()

    note = Gtk.Label(label="Dashed lines mark new quota windows. Token totals include cached input.",
                     xalign=0, wrap=True)
    note.add_css_class("dim-label")
    box.append(note)

    quota_chart.set_draw_func(draw_quota)
    token_chart.set_draw_func(draw_tokens)

    def load(*_):
        current["generation"] += 1
        generation = current["generation"]
        status.set_text("Loading local history…")
        future = executor.submit(read_history, (7, 30, 90)[switch.get_selected()])

        def display():
            if current["generation"] != generation:
                return False
            try:
                current["days"], current["samples"], spend = future.result()
            except Exception:
                status.set_text("Local history unavailable.")
                return False
            totals = sum(sum(counts) for _, counts in current["days"])
            status.set_text(f"{totals:,} local tokens · {len(current['samples'])} quota samples")
            if spend:
                latest, (used, cap, reset, unit) = spend[-1]
                money = lambda value: f"${value:,.2f}" if unit == "usd" else f"{value:,.2f} credits"
                summary = f"Spend to date: {money(used)}"
                if cap is not None:
                    summary += f" of {money(cap)}"
                today = datetime.fromtimestamp(latest).date()
                comparable = [(stamp, entry[0]) for stamp, entry in spend
                              if datetime.fromtimestamp(stamp).date() < today and entry[2:] == (reset, unit)]
                if comparable and comparable[-1][1] <= used:
                    summary += f"  ·  Today: {money(used - comparable[-1][1])} estimated"
                month_days = calendar.monthrange(today.year, today.month)[1]
                tomorrow_month = today.month % 12 + 1
                reset_date = datetime.fromtimestamp(reset).date()
                if tomorrow_month == reset_date.month and reset_date.day == 1 and today.day >= 2:
                    summary += f"  ·  Projected month end: {money(used * month_days / today.day)}"
                balance.set_text(summary)
            quota_chart.queue_draw()
            token_chart.queue_draw()
            return False

        future.add_done_callback(lambda _: GLib.idle_add(display))

    switch.connect("notify::selected", load)
    load()
    return box


def main(mode):
    if mode == "quit":
        remove_panel_applet()
        return 0

    app = Gtk.Application(application_id=f"io.github.owen31302.CodexContextMeter.{mode.capitalize()}")

    def activate(application):
        if mode == "compact":
            thread = str(UUID(sys.argv[2]))
            display = Gdk.Display.get_default()
            if display:
                display.get_clipboard().set(GObject.Value(str, "/compact"))
                application.hold()
                GLib.timeout_add_seconds(90, lambda: (application.release(), False)[1])
            subprocess.Popen(["xdg-open", f"codex://threads/{thread}"],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            return
        if application.get_active_window():
            application.get_active_window().present()
            return
        title = "Context Meter Settings" if mode == "settings" else "Codex Usage History"
        window = Gtk.ApplicationWindow(application=application, title=title, default_width=360)
        box = settings(window) if mode == "settings" else history_view(window)
        for edge in ("top", "bottom", "start", "end"):
            getattr(box, f"set_margin_{edge}")(16)
        window.present()

    app.connect("activate", activate)
    return app.run([sys.argv[0]])


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1]))
