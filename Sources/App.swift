import AppKit
import Combine
import SwiftUI

@MainActor
final class MenuController: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model: MeterModel
    private var item: NSStatusItem?
    private var panel: MeterPanel?
    private var mouseMonitor: Any?
    private var localMonitor: Any?
    private var historyWindow: NSWindow?
    private var statusHost: NSHostingView<StatusContent>?
    private var panelHost: NSHostingController<MenuContent>?
    private var timers: [Timer] = []
    private var subscriptions = Set<AnyCancellable>()
    private var wakeObserver: NSObjectProtocol?
    private let capturePath: URL?
    private let checkPath: URL?
    private let checkCompactID: UUID?

    init(arguments: [String]) {
        func value(_ option: String) -> URL? {
            guard let index = arguments.firstIndex(of: option), arguments.indices.contains(index + 1) else { return nil }
            return URL(fileURLWithPath: arguments[index + 1])
        }
        capturePath = value("--capture-demo")
        checkPath = value("--check-launch")
        if let index = arguments.firstIndex(of: "--check-compact"), arguments.indices.contains(index + 1) {
            checkCompactID = UUID(uuidString: arguments[index + 1])
        } else {
            checkCompactID = nil
        }
        let demo = arguments.contains("--demo") || capturePath != nil
        model = MeterModel(demo: demo, offline: arguments.contains("--offline"), historyURL: value("--history-db"))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let capturePath {
            do {
                try capture(in: capturePath)
                NSApp.terminate(nil)
            } catch {
                FileHandle.standardError.write(Data("Capture failed: \(error)\n".utf8))
                exit(1)
            }
            return
        }
        installStatusItem()
        model.objectWillChange.sink { [weak self] in
            DispatchQueue.main.async { self?.updateStatus() }
        }.store(in: &subscriptions)
        model.refreshThreads()
        model.refreshAccount()
        model.importHistory()
        schedule(5) { $0.model.refreshThreads() }
        schedule(300) { $0.model.refreshAccount(); $0.model.importHistory() }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.model.refreshAccount()
                self?.model.refreshThreads()
                self?.model.importHistory()
            }
        }
        if let checkPath { runLaunchCheck(checkPath) }
    }

    private func schedule(_ interval: TimeInterval, _ work: @escaping @MainActor (MenuController) -> Void) {
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in if let self { work(self) } }
        }
        timer.tolerance = interval == 5 ? 0.5 : 10
        timers.append(timer)
        RunLoop.main.add(timer, forMode: .common)
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: 122)
        self.item = item
        guard let button = item.button else { return }
        button.target = self
        button.action = #selector(togglePanel)
        let host = StatusHost(rootView: StatusContent(model: model))
        host.frame = button.bounds
        host.autoresizingMask = [.width, .height]
        button.addSubview(host)
        statusHost = host
        updateStatus()
    }

    private func updateStatus() {
        guard let statusHost, let item, let button = item.button else { return }
        statusHost.rootView = StatusContent(model: model)
        item.length = ceil(statusHost.fittingSize.width)
        let context = model.conversations.first?.reading.map { "Context \($0.percent)% used" } ?? "Context unavailable"
        let label = ["Codex Meter", context, model.accountBadge].compactMap { $0 }.joined(separator: ", ")
        button.setAccessibilityLabel(label)
        button.toolTip = label
        if panel?.isVisible == true { sizePanel() }
    }

    @objc private func togglePanel() {
        if panel?.isVisible == true {
            closePanel()
            return
        }
        guard item?.button != nil else { return }
        model.refreshThreads()
        model.importHistory()
        let host = NSHostingController(rootView: menu())
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.hasVerticalScroller = true
        scroll.documentView = host.view

        let container = NSViewController()
        container.addChild(host)
        container.view = scroll
        let panel = MeterPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                               backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.contentViewController = container
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 12
        scroll.layer?.masksToBounds = true
        panelHost = host
        self.panel = panel
        sizePanel()
        panel.makeKeyAndOrderFront(nil)
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closePanel()
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let panel = self.panel else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53, !self.model.showSettings { self.closePanel(); return nil }
            } else if let window = event.window, window !== panel, window !== self.item?.button?.window {
                self.closePanel()
            }
            return event
        }
    }

    private func sizePanel() {
        guard let host = panelHost, let button = item?.button, let statusWindow = button.window,
              let panel, let screen = statusWindow.screen ?? NSScreen.main,
              let scroll = panel.contentView as? NSScrollView else { return }
        let height = ceil(host.sizeThatFits(in: NSSize(width: 420, height: 2_000)).height)
        let anchor = statusWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let visible = screen.visibleFrame
        let top = min(anchor.minY, visible.maxY) - 4
        let width = min(420, visible.width - 8)
        let fittingHeight = min(height, top - visible.minY - 4)
        let x = min(max(anchor.midX - width / 2, visible.minX + 4), visible.maxX - width - 4)
        let frame = NSRect(x: x, y: top - fittingHeight, width: width, height: fittingHeight)
        let oldHeight = scroll.documentView?.frame.height
        host.view.frame = NSRect(x: 0, y: 0, width: 420, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if oldHeight != height {
            let topOffset = scroll.contentView.isFlipped ? 0 : max(0, height - fittingHeight)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: topOffset))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    private func closePanel() {
        if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        mouseMonitor = nil
        localMonitor = nil
        panel?.orderOut(nil)
        panel = nil
        panelHost = nil
        model.showSettings = false
    }

    private func menu() -> MenuContent {
        MenuContent(model: model, onHistory: { [weak self] in self?.openHistory() },
                    onCompact: { [weak self] chat in
            guard let self else { return }
            model.openToCompact(chat) { [weak self] in self?.closePanel() }
        }, onQuit: { NSApp.terminate(nil) })
    }

    private func openHistory() {
        closePanel()
        model.importHistory()
        let window: NSWindow
        if let historyWindow {
            window = historyWindow
        } else {
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 710),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
            window.title = "Usage History"
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 520, height: 400)
            window.contentViewController = NSHostingController(rootView: ScrollView {
                HistoryContent(model: model)
            }.background(Color(nsColor: .windowBackgroundColor)))
            window.center()
            historyWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func capture(in folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func save(_ view: some View, name: String) throws {
            let rendered = ImageRenderer(content: view.environment(\.colorScheme, .light)
                .environment(\.locale, Locale(identifier: "en_US")))
            rendered.scale = 2
            guard let image = rendered.cgImage,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw StorageError.unavailable
            }
            try png.write(to: folder.appending(path: name + ".png"), options: .atomic)
        }
        try save(StatusContent(model: model).padding(.vertical, 3).background(Color(white: 0.93)), name: "menu-bar")
        try save(menu().fixedSize(horizontal: true, vertical: true), name: "recent-conversations")
        try save(HistoryContent(model: model).frame(width: 760).fixedSize(horizontal: true, vertical: true),
                 name: "usage-history")
    }

    private func runLaunchCheck(_ url: URL) {
        Task {
            for _ in 0..<220 {
                if !model.accountBusy, !model.days.isEmpty, !model.conversations.isEmpty { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            togglePanel()
            try? await Task.sleep(for: .milliseconds(300))
            let panel = self.panel
            var report: [String: Any] = [
                "statusItem": item?.button != nil,
                "contextRows": model.conversations.map { chat in
                    ["id": chat.id.uuidString.lowercased(), "used": chat.reading?.used as Any,
                     "limit": chat.reading?.limit as Any, "percent": chat.reading?.percent as Any] as [String: Any]
                },
                "accountWindows": model.latest?.metrics.windows.compactMap(\.minutes) ?? [],
                "accountAvailable": !model.accountUnavailable && model.latest != nil,
                "accountUnavailable": model.accountUnavailable,
                "days": model.days.count,
                "tokens": model.days.flatMap(\.counts).reduce(0, +),
                "panelShown": panel?.isVisible == true,
                "panelFrame": panel.map { NSStringFromRect($0.frame) } ?? "",
                "visibleFrame": panel?.screen.map { NSStringFromRect($0.visibleFrame) } ?? "",
                "threadUnavailable": model.threadUnavailable,
                "historyNotice": model.historyNotice,
                "panelInsideScreen": panel.map { window in
                    window.screen.map { screen in screen.visibleFrame.insetBy(dx: -2, dy: -2).contains(window.frame) } ?? false
                } ?? false
            ]
            if let checkCompactID, let chat = model.conversations.first(where: { $0.id == checkCompactID }) {
                let board = NSPasteboard.general
                let change = board.changeCount
                menu().onCompact(chat)
                for _ in 0..<50 {
                    if board.changeCount != change, board.string(forType: .string) == "/compact" { break }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                report["compactCopied"] = board.changeCount != change && board.string(forType: .string) == "/compact"
            }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: url, options: .atomic)
            }
            NSApp.terminate(nil)
        }
    }
}

final class MeterPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

final class StatusHost: NSHostingView<StatusContent> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@main
struct CodexMeter {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let controller = MenuController(arguments: CommandLine.arguments)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    }
}
