import os
import sqlite3
import threading
import time
from concurrent.futures import ThreadPoolExecutor

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("AyatanaAppIndicator3", "0.1")
from gi.repository import AyatanaAppIndicator3 as Indicator, Gdk, Gio, GLib, Gtk

from meter import context_balance, quota_remaining


APP_ID = "io.github.owen31302.CodexContextMeter"


class Meter(Gtk.Application):
    def __init__(self, recent, quotas, quota_text):
        super().__init__(application_id=APP_ID)
        self.recent = recent
        self.quotas = quotas
        self.quota_text = quota_text
        self.executor = ThreadPoolExecutor(max_workers=2)
        self.pending = set()
        self.rows = []
        self.windows = {}
        self.sampled = None
        self.account_failed = False
        self.local_failed = False
        self.stopping = threading.Event()

    def do_startup(self):
        Gtk.Application.do_startup(self)
        self.hold()
        self.window = Gtk.ApplicationWindow(application=self, title="Codex Context Meter")
        self.window.set_default_size(440, 320)
        self.window.connect("delete-event", lambda window, _: window.hide_on_delete())
        self.content = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=12, margin=18)
        self.window.add(self.content)

        menu = Gtk.Menu()
        for label, action in (
            ("Open Context Meter", self.activate),
            ("Refresh now", self.refresh),
            ("Quit", self.quit),
        ):
            item = Gtk.MenuItem(label=label)
            item.connect("activate", lambda _, callback=action: callback())
            menu.append(item)
        menu.show_all()
        self.indicator = Indicator.Indicator.new(
            APP_ID, "utilities-system-monitor", Indicator.IndicatorCategory.APPLICATION_STATUS)
        self.indicator.set_menu(menu)
        self.indicator.set_status(Indicator.IndicatorStatus.ACTIVE)

        self.refresh()
        for seconds, key in ((5, "local"), (120, "account")):
            GLib.timeout_add_seconds(seconds, self.schedule, key)
        GLib.timeout_add_seconds(15, self.render)

    def do_activate(self):
        self.window.show_all()
        self.render()
        self.window.present()

    def do_shutdown(self):
        self.stopping.set()
        self.indicator.set_status(Indicator.IndicatorStatus.PASSIVE)
        self.executor.shutdown(wait=False, cancel_futures=True)
        Gtk.Application.do_shutdown(self)

    def refresh(self):
        self.schedule("local")
        self.schedule("account")

    def schedule(self, key):
        if key not in self.pending:
            self.pending.add(key)
            reader = self.recent if key == "local" else self.quotas
            self.executor.submit(reader).add_done_callback(
                lambda result: self.deliver(key, result))
        return GLib.SOURCE_CONTINUE

    def deliver(self, key, result):
        if not self.stopping.is_set():
            GLib.idle_add(self.update_reading, key, result)

    def update_reading(self, key, result):
        self.pending.discard(key)
        try:
            data = result.result()
        except (OSError, RuntimeError, ValueError, sqlite3.Error):
            if key == "local":
                self.local_failed = True
                self.rows = []
            else:
                self.account_failed = True
        else:
            if key == "local":
                self.local_failed = False
                self.rows = data
            else:
                self.account_failed = False
                self.windows = data
                self.sampled = time.strftime("%H:%M")
        self.render()
        return GLib.SOURCE_REMOVE

    def label(self, text, heading=False):
        label = Gtk.Label(label=text, xalign=0)
        label.set_line_wrap(True)
        if heading:
            label.get_style_context().add_class("title")
        self.content.pack_start(label, False, False, 0)

    def render(self):
        reading = self.rows[0][2] if self.rows else None
        context = f"{context_balance(reading)[0]}%" if reading else "—"
        five_hour = self.windows.get(300)
        account = f" · 5h {quota_remaining(five_hour):g}%" if five_hour else ""
        self.indicator.set_label(f"{context}{account}", "100% · 5h 100%")
        self.indicator.set_title(f"Codex context {context}{account}")
        if not self.window.get_visible():
            return GLib.SOURCE_CONTINUE
        for child in self.content.get_children():
            child.destroy()
        self.label("Recent conversations", heading=True)
        if not self.rows:
            self.label("Local history unavailable" if self.local_failed else "No recent desktop conversations")
        for _, title, reading in self.rows:
            self.label(title)
            if reading:
                used, limit = reading
                balance, _ = context_balance(reading)
                left = max(0, limit - used)
                progress = Gtk.ProgressBar(show_text=True, fraction=left / limit,
                                           text=f"{balance}% left · {left:,} / {limit:,} tokens")
                self.content.pack_start(progress, False, False, 0)
            else:
                self.label("Context reading unavailable")
        self.label("Account limits", heading=True)
        for minutes, title in ((300, "5-hour"), (10080, "Weekly")):
            window = self.windows.get(minutes)
            self.label(f"{title} · {self.quota_text(window) if window else 'Unavailable'}")
        if self.account_failed:
            self.label(f"Refresh failed · last updated {self.sampled}" if self.sampled else "Account refresh failed")
        self.content.show_all()
        return GLib.SOURCE_CONTINUE


def run(recent, quotas, quota_text):
    app = Meter(recent, quotas, quota_text)
    return app.run([os.path.basename(__file__)])
