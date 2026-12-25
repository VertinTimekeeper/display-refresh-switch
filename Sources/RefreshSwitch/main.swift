import AppKit
import CoreGraphics
import CoreVideo
import Darwin

struct DisplayModeInfo {
    let id: Int32
    let width: Int
    let height: Int
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
}

struct DisplaySnapshot {
    let displayID: CGDirectDisplayID
    let current: DisplayModeInfo
    let modes: [DisplayModeInfo]
    let refreshRates: [Double]
}

enum DisplayInspector {
    static func snapshot(displayID: CGDirectDisplayID = CGMainDisplayID()) -> DisplaySnapshot? {
        guard let currentMode = CGDisplayCopyDisplayMode(displayID) else {
            return nil
        }

        let modes = allModes(for: displayID)
        let rates = Array(Set(modes.map { ($0.refreshRate * 1000).rounded() / 1000 })).sorted()
        let current = DisplayModeInfo(
            id: currentMode.ioDisplayModeID,
            width: currentMode.width,
            height: currentMode.height,
            pixelWidth: currentMode.pixelWidth,
            pixelHeight: currentMode.pixelHeight,
            refreshRate: currentMode.refreshRate
        )
        return DisplaySnapshot(
            displayID: displayID,
            current: current,
            modes: modes,
            refreshRates: rates
        )
    }

    static func allModes(for displayID: CGDirectDisplayID) -> [DisplayModeInfo] {
        let options = [
            kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any
        ] as CFDictionary

        guard let rawModes = CGDisplayCopyAllDisplayModes(displayID, options) as? [CGDisplayMode] else {
            return []
        }

        return rawModes.map { mode in
            DisplayModeInfo(
                id: mode.ioDisplayModeID,
                width: mode.width,
                height: mode.height,
                pixelWidth: mode.pixelWidth,
                pixelHeight: mode.pixelHeight,
                refreshRate: mode.refreshRate
            )
        }
    }
}

enum RateText {
    static func whole(_ rate: Double) -> String {
        if abs(rate.rounded() - rate) < 0.35 {
            return "\(Int(rate.rounded())) Hz"
        }
        return String(format: "%.1f Hz", rate)
    }

    static func precise(_ rate: Double) -> String {
        String(format: "%.2f Hz", rate)
    }
}

enum RateBand: Equatable {
    case red
    case blue
    case green
}

enum RateColor {
    static func band(for rate: Double) -> RateBand {
        if rate < 50 {
            return .red
        }
        if rate <= 57 {
            return .blue
        }
        return .green
    }

    static func forRate(_ rate: Double) -> NSColor {
        switch band(for: rate) {
        case .red:
            return NSColor(calibratedRed: 1.0, green: 0.30, blue: 0.27, alpha: 0.98)
        case .blue:
            return NSColor(calibratedRed: 0.28, green: 0.62, blue: 1.0, alpha: 0.98)
        case .green:
            return NSColor(calibratedRed: 0.25, green: 0.90, blue: 0.43, alpha: 0.98)
        }
    }
}

final class RefreshMonitor {
    private var displayLink: CVDisplayLink?
    private let lock = NSLock()
    private var lastHostTime: UInt64 = 0
    private var lastDeliveryTime: Double = 0
    private var smoothedRate: Double = 0
    private let onRate: (Double) -> Void

    init(onRate: @escaping (Double) -> Void) {
        self.onRate = onRate
    }

    deinit {
        stop()
    }

    func start(displayID: CGDirectDisplayID = CGMainDisplayID()) {
        stop()

        var newLink: CVDisplayLink?
        guard CVDisplayLinkCreateWithCGDisplay(displayID, &newLink) == kCVReturnSuccess,
              let newLink else {
            return
        }

        displayLink = newLink
        CVDisplayLinkSetOutputCallback(
            newLink,
            { _, _, outputTime, _, _, context in
                guard let context else {
                    return kCVReturnError
                }
                let monitor = Unmanaged<RefreshMonitor>.fromOpaque(context).takeUnretainedValue()
                monitor.receive(timestamp: outputTime.pointee)
                return kCVReturnSuccess
            },
            Unmanaged.passUnretained(self).toOpaque()
        )
        CVDisplayLinkStart(newLink)
    }

    func stop() {
        if let displayLink {
            CVDisplayLinkStop(displayLink)
        }
        displayLink = nil
        lock.lock()
        lastHostTime = 0
        lastDeliveryTime = 0
        smoothedRate = 0
        lock.unlock()
    }

    private func receive(timestamp: CVTimeStamp) {
        let hostTime = timestamp.hostTime
        guard hostTime > 0 else {
            return
        }

        let frequency = CVGetHostClockFrequency()
        guard frequency > 0 else {
            return
        }

        lock.lock()
        defer { lock.unlock() }

        if lastHostTime > 0 {
            let elapsedTicks = hostTime &- lastHostTime
            let elapsed = Double(elapsedTicks) / frequency
            if elapsed > 0.001, elapsed < 0.1 {
                let instantRate = 1.0 / elapsed
                if instantRate >= 20, instantRate <= 500 {
                    smoothedRate = smoothedRate == 0
                        ? instantRate
                        : smoothedRate * 0.88 + instantRate * 0.12

                    let currentTime = Double(hostTime) / frequency
                    if currentTime - lastDeliveryTime >= 0.25 {
                        lastDeliveryTime = currentTime
                        let delivery = smoothedRate
                        DispatchQueue.main.async { [onRate] in
                            onRate(delivery)
                        }
                    }
                }
            }
        }

        lastHostTime = hostTime
    }
}

final class HUDView: NSView {
    private let captionLabel = NSTextField(labelWithString: "实时刷新率")
    private let rateLabel = NSTextField(labelWithString: "读取中…")
    private let modeLabel = NSTextField(labelWithString: "正在读取显示模式")
    private let handleLabel = NSTextField(labelWithString: "Hz")
    private var expandedConstraints: [NSLayoutConstraint] = []
    private var handleConstraints: [NSLayoutConstraint] = []
    private var mouseDownPoint: NSPoint?
    private var didConfigureState = false
    private var isExpanded = false

    var onPrimaryClick: (() -> Void)?
    var onSecondaryClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.borderWidth = 1

        captionLabel.font = .systemFont(ofSize: 10, weight: .regular)
        captionLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.72)

        rateLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        rateLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.96)
        rateLabel.maximumNumberOfLines = 1

        modeLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        modeLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.64)
        modeLabel.lineBreakMode = .byTruncatingTail

        handleLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .medium)
        handleLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.68)
        handleLabel.alignment = .center

        [captionLabel, rateLabel, modeLabel, handleLabel].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            $0.wantsLayer = true
            $0.layer?.shadowColor = NSColor.black.cgColor
            $0.layer?.shadowOpacity = 0.55
            $0.layer?.shadowRadius = 1.5
            $0.layer?.shadowOffset = CGSize(width: 0, height: -1)
            addSubview($0)
        }

        expandedConstraints = [
            captionLabel.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),

            rateLabel.leadingAnchor.constraint(equalTo: captionLabel.trailingAnchor, constant: 6),
            rateLabel.centerYAnchor.constraint(equalTo: captionLabel.centerYAnchor),
            rateLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -14),

            modeLabel.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 2),
            modeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            modeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            modeLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)
        ]
        handleConstraints = [
            handleLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            handleLabel.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -0.5)
        ]
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setExpanded(_ expanded: Bool) {
        if didConfigureState, expanded == isExpanded {
            return
        }
        didConfigureState = true
        isExpanded = expanded
        NSLayoutConstraint.deactivate(expandedConstraints + handleConstraints)

        captionLabel.isHidden = !expanded
        rateLabel.isHidden = !expanded
        modeLabel.isHidden = !expanded
        handleLabel.isHidden = expanded

        if expanded {
            NSLayoutConstraint.activate(expandedConstraints)
            layer?.cornerRadius = 14
            layer?.backgroundColor = NSColor(calibratedWhite: 0.05, alpha: 0.38).cgColor
            layer?.borderColor = NSColor(calibratedWhite: 1, alpha: 0.11).cgColor
        } else {
            NSLayoutConstraint.activate(handleConstraints)
            layer?.cornerRadius = 17
            layer?.backgroundColor = NSColor(calibratedWhite: 0.05, alpha: 0.28).cgColor
            layer?.borderColor = NSColor(calibratedWhite: 1, alpha: 0.15).cgColor
        }
    }

    func update(snapshot: DisplaySnapshot?, measuredRate: Double?) {
        if let snapshot {
            let mode = snapshot.current
            modeLabel.stringValue = "模式 \(RateText.precise(mode.refreshRate)) · \(mode.pixelWidth)×\(mode.pixelHeight)"
        } else {
            modeLabel.stringValue = "未找到主显示器"
        }

        if let shownRate = measuredRate ?? snapshot?.current.refreshRate {
            rateLabel.stringValue = RateText.whole(shownRate)
            rateLabel.textColor = RateColor.forRate(shownRate)
        } else {
            rateLabel.stringValue = "— Hz"
            rateLabel.textColor = NSColor(calibratedWhite: 1, alpha: 0.96)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            mouseDownPoint = nil
            onSecondaryClick?()
        } else {
            mouseDownPoint = event.locationInWindow
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let start = mouseDownPoint else {
            return
        }
        mouseDownPoint = nil
        let end = event.locationInWindow
        if hypot(end.x - start.x, end.y - start.y) <= 4 {
            onPrimaryClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        mouseDownPoint = nil
        onSecondaryClick?()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: NSPanel?
    private var hudView: HUDView?
    private var monitor: RefreshMonitor?
    private var snapshot: DisplaySnapshot?
    private var measuredRate: Double?
    private var isHUDActive = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        configureStatusItem()
        refreshSnapshot()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )

        let storedState = UserDefaults.standard.object(forKey: "showHUD") as? Bool
        setHUDActive(storedState ?? true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor?.stop()
    }

    private func configureStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: 24)
        statusItem.length = 24
        guard let button = statusItem.button else {
            return
        }
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.setAccessibilityLabel("刷新率开关")
        button.image = statusIcon()
        button.imagePosition = .imageOnly
    }

    private func statusIcon() -> NSImage? {
        rateBadge("Hz", color: .white)
    }

    private func rateBadge(_ text: String, color: NSColor) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let textSize = (text as NSString).size(withAttributes: attributes)
        let imageSize = NSSize(width: ceil(textSize.width) + 2, height: 18)
        let image = NSImage(size: imageSize, flipped: false) { _ in
            (text as NSString).draw(
                at: NSPoint(x: 1, y: (imageSize.height - textSize.height) / 2),
                withAttributes: attributes
            )
            return true
        }
        image.isTemplate = false
        return image
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()

        let toggle = NSMenuItem(
            title: "显示刷新率浮窗",
            action: #selector(toggleFromMenu),
            keyEquivalent: ""
        )
        toggle.target = self
        toggle.state = isHUDActive ? .on : .off
        menu.addItem(toggle)

        let info = NSMenuItem(title: "正在读取显示模式", action: nil, keyEquivalent: "")
        info.isEnabled = false
        info.tag = 4101
        menu.addItem(info)
        menu.addItem(.separator())

        let settings = NSMenuItem(
            title: "打开“显示器”设置…",
            action: #selector(openDisplaySettings),
            keyEquivalent: ""
        )
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: "退出刷新率开关",
            action: #selector(quitApplication),
            keyEquivalent: "q"
        )
        quit.target = self
        menu.addItem(quit)
        return menu
    }

    private func refreshSnapshot() {
        snapshot = DisplayInspector.snapshot()
        hudView?.update(snapshot: snapshot, measuredRate: measuredRate)
        updateStatusButton()
    }

    private func updateStatusButton() {
        guard let button = statusItem.button else {
            return
        }

        if isHUDActive {
            if let rate = measuredRate ?? snapshot?.current.refreshRate {
                let text = RateText.whole(rate).replacingOccurrences(of: " Hz", with: "")
                button.title = ""
                button.image = rateBadge(text, color: RateColor.forRate(rate))
                button.imagePosition = .imageOnly
                button.setAccessibilityLabel("刷新率开关，当前 \(text) 赫兹")
                button.toolTip = "实时刷新率 \(RateText.precise(measuredRate ?? rate))。点击隐藏；右键打开菜单。"
            } else {
                button.title = ""
                button.image = rateBadge("刷新率", color: .white)
                button.imagePosition = .imageOnly
                button.setAccessibilityLabel("刷新率开关")
                button.toolTip = "正在读取刷新率。点击隐藏；右键打开菜单。"
            }
        } else {
            button.title = ""
            button.image = statusIcon()
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("刷新率开关")
            button.toolTip = "点击显示刷新率浮窗；右键打开菜单。"
        }
    }

    private func setHUDActive(_ active: Bool) {
        isHUDActive = active
        UserDefaults.standard.set(active, forKey: "showHUD")
        measuredRate = nil

        if panel == nil {
            createPanel()
            positionPanel()
        } else {
            hudView?.setExpanded(active)
            resizePanelPreservingTopRight()
        }
        hudView?.update(snapshot: snapshot, measuredRate: measuredRate)
        panel?.orderFrontRegardless()

        if active {
            startMonitor()
        } else {
            monitor?.stop()
        }

        updateStatusButton()
    }

    private var panelSize: NSSize {
        isHUDActive ? NSSize(width: 236, height: 47) : NSSize(width: 34, height: 34)
    }

    private func createPanel() {
        let size = panelSize
        let newPanel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = true
        newPanel.level = .floating
        newPanel.hidesOnDeactivate = false
        newPanel.isMovableByWindowBackground = false
        newPanel.isReleasedWhenClosed = false
        newPanel.collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle
        ]

        let newHUDView = HUDView(frame: NSRect(origin: .zero, size: size))
        newHUDView.setExpanded(isHUDActive)
        newHUDView.onPrimaryClick = { [weak self] in
            guard let self else {
                return
            }
            self.setHUDActive(!self.isHUDActive)
        }
        newHUDView.onSecondaryClick = { [weak self, weak newHUDView] in
            guard let self, let newHUDView else {
                return
            }
            self.showContextMenu(from: newHUDView)
        }
        newPanel.contentView = newHUDView
        newPanel.setContentSize(size)
        panel = newPanel
        hudView = newHUDView
    }

    private func positionPanel() {
        guard let panel, let screen = NSScreen.main ?? NSScreen.screens.first else {
            return
        }
        let visible = screen.visibleFrame
        let size = panelSize
        let origin = NSPoint(
            x: visible.maxX - size.width - 18,
            y: visible.maxY - size.height - 18
        )
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
    }

    private func resizePanelPreservingTopRight() {
        guard let panel else {
            return
        }
        let oldFrame = panel.frame
        let size = panelSize
        let newFrame = NSRect(
            x: oldFrame.maxX - size.width,
            y: oldFrame.maxY - size.height,
            width: size.width,
            height: size.height
        )
        panel.setFrame(newFrame, display: true)
    }

    private func startMonitor() {
        if monitor == nil {
            monitor = RefreshMonitor { [weak self] rate in
                guard let self, self.isHUDActive else {
                    return
                }
                self.measuredRate = rate
                self.hudView?.update(snapshot: self.snapshot, measuredRate: rate)
                self.updateStatusButton()
            }
        }
        monitor?.start(displayID: snapshot?.displayID ?? CGMainDisplayID())
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        guard let event = NSApp.currentEvent else {
            setHUDActive(!isHUDActive)
            return
        }

        let requestsMenu = event.type == .rightMouseUp || event.modifierFlags.contains(.control)
        if requestsMenu {
            showContextMenu()
        } else if event.type == .leftMouseUp {
            setHUDActive(!isHUDActive)
        }
    }

    private func showContextMenu() {
        let menu = makeMenu()
        updateMenuInfo(with: menu)
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    private func showContextMenu(from view: NSView) {
        let menu = makeMenu()
        updateMenuInfo(with: menu)
        menu.popUp(
            positioning: nil,
            at: NSPoint(x: 0, y: view.bounds.height + 4),
            in: view
        )
    }

    private func updateMenuInfo(with menu: NSMenu) {
        guard let info = menu.item(withTag: 4101) else {
            return
        }
        if let current = snapshot?.current {
            info.title = "主屏幕 \(current.pixelWidth)×\(current.pixelHeight) · \(RateText.precise(current.refreshRate))"
        } else {
            info.title = "未找到主显示器"
        }
    }

    @objc private func toggleFromMenu() {
        setHUDActive(!isHUDActive)
    }

    @objc private func openDisplaySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Displays-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.displays"
        ]
        for candidate in candidates {
            if let url = URL(string: candidate), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    @objc private func quitApplication() {
        NSApp.terminate(nil)
    }

    @objc private func screenParametersChanged() {
        refreshSnapshot()
        if isHUDActive {
            positionPanel()
            measuredRate = nil
            startMonitor()
        }
    }

    @objc private func systemDidWake() {
        if isHUDActive {
            refreshSnapshot()
            measuredRate = nil
            startMonitor()
        }
    }
}

func runDiagnostics() -> Int32 {
    guard let snapshot = DisplayInspector.snapshot() else {
        fputs("No main display was found.\n", stderr)
        return 1
    }

    let current = snapshot.current
    print("Display ID: \(snapshot.displayID)")
    print("Current mode: logical \(current.width)x\(current.height), pixels \(current.pixelWidth)x\(current.pixelHeight), \(RateText.precise(current.refreshRate))")
    print("Available refresh rates: \(snapshot.refreshRates.map(RateText.precise).joined(separator: ", "))")
    print("Mode count: \(snapshot.modes.count)")
    for mode in snapshot.modes.sorted(by: {
        ($0.refreshRate, $0.width, $0.height) < ($1.refreshRate, $1.width, $1.height)
    }) {
        print(String(
            format: "  id=%d logical=%dx%d pixels=%dx%d refresh=%.3f Hz",
            mode.id,
            mode.width,
            mode.height,
            mode.pixelWidth,
            mode.pixelHeight,
            mode.refreshRate
        ))
    }
    return 0
}

func runMeasurement() -> Int32 {
    guard let snapshot = DisplayInspector.snapshot() else {
        fputs("No main display was found.\n", stderr)
        return 1
    }

    print("Nominal mode: \(RateText.precise(snapshot.current.refreshRate))")
    var measured: Double?
    let monitor = RefreshMonitor { rate in
        measured = rate
    }
    monitor.start(displayID: snapshot.displayID)

    let deadline = Date().addingTimeInterval(3)
    while measured == nil, Date() < deadline {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
    }
    monitor.stop()

    guard let measured else {
        fputs("No display-link sample arrived within 3 seconds.\n", stderr)
        return 1
    }
    print("Measured refresh: \(RateText.precise(measured))")
    return 0
}

func runSelfTest() -> Int32 {
    let cases: [(rate: Double, expected: RateBand)] = [
        (49.999, .red),
        (50.0, .blue),
        (57.0, .blue),
        (57.001, .green),
        (60.0, .green),
        (120.0, .green)
    ]
    var failures = 0
    for item in cases {
        let actual = RateColor.band(for: item.rate)
        let passed = actual == item.expected
        if !passed {
            failures += 1
        }
        print("\(passed ? "PASS" : "FAIL") \(item.rate) Hz -> \(actual)")
    }
    return failures == 0 ? 0 : 1
}

let arguments = CommandLine.arguments
if arguments.contains("--diagnose") {
    exit(runDiagnostics())
}
if arguments.contains("--measure") {
    exit(runMeasurement())
}
if arguments.contains("--self-test") {
    exit(runSelfTest())
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.run()
