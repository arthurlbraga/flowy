import AppKit
import FlowyCore
import UserNotifications

final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}

struct CompletedFocusSession: Codable {
    let startedAt: Date
    let endedAt: Date
    let duration: TimeInterval
}

struct PersistedAppState: Codable {
    var phase: PomodoroPhase
    var remaining: TimeInterval
    var isRunning: Bool
    var savedAt: Date
    var focusStartedAt: Date?
    var completedSessions: [CompletedFocusSession]
}

final class LocalStateStore {
    let fileURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init() {
        let baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let directoryURL = baseURL.appendingPathComponent("Flowy", isDirectory: true)
        self.fileURL = directoryURL.appendingPathComponent("state.json")
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    func load() -> PersistedAppState? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try? decoder.decode(PersistedAppState.self, from: data)
    }

    func save(_ state: PersistedAppState) {
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try encoder.encode(state)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Flowy could not save local state: \(error.localizedDescription)")
        }
    }
}

enum StatusPillRenderer {
    static let size = NSSize(width: 74, height: 20)

    static func draw(in bounds: NSRect, text: String, progress: Double, isRunning: Bool) {
        let trackRect = bounds.insetBy(dx: 1, dy: 1)
        let track = NSBezierPath(roundedRect: trackRect, xRadius: 9, yRadius: 9)

        NSColor(calibratedWhite: 1, alpha: isRunning ? 0.08 : 0.12).setFill()
        track.fill()

        if isRunning {
            NSColor(calibratedRed: 0.22, green: 0.33, blue: 0.24, alpha: 0.92).setFill()
            track.fill()

            NSGraphicsContext.current?.saveGraphicsState()
            track.addClip()

            let fillWidth = max(0, min(trackRect.width, trackRect.width * progress))
            if fillWidth > 0 {
                let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackRect.height)
                NSColor(calibratedRed: 0.47, green: 0.63, blue: 0.38, alpha: 1).setFill()
                fillRect.fill()
            }

            NSGraphicsContext.current?.restoreGraphicsState()
        }

        NSColor(calibratedWhite: 1, alpha: isRunning ? 0.30 : 0.38).setStroke()
        track.lineWidth = 2
        track.stroke()

        NSColor(calibratedWhite: 1, alpha: isRunning ? 0.62 : 0.52).setStroke()
        track.lineWidth = 1
        track.stroke()

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: isRunning
                ? NSColor(calibratedRed: 0.94, green: 0.97, blue: 0.91, alpha: 1)
                : NSColor.labelColor,
            .paragraphStyle: paragraph
        ]

        drawCentered(text, in: bounds, attributes: attributes)
    }

    static func drawCentered(_ text: String, in bounds: NSRect, attributes: [NSAttributedString.Key: Any]) {
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        let textRect = NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2 + 0.75,
            width: size.width,
            height: size.height
        )
        attributed.draw(in: textRect)
    }
}

final class StatusPillView: NSView {
    weak var statusItem: NSStatusItem?
    var text = "25:00"
    var progress = 0.0
    var isRunning = false

    init() {
        super.init(frame: NSRect(origin: .zero, size: StatusPillRenderer.size))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override var intrinsicContentSize: NSSize {
        StatusPillRenderer.size
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        StatusPillRenderer.draw(in: bounds, text: text, progress: progress, isRunning: isRunning)
    }

    override func mouseDown(with event: NSEvent) {
        guard let menu, let statusItem else { return }
        statusItem.popUpMenu(menu)
    }
}

final class TimerHeaderView: NSView {
    var time = "25:00"
    var progress = 0.0
    var isRunning = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 49))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let pillSize = NSSize(width: 166, height: 37)
        let pillBounds = NSRect(
            x: bounds.midX - pillSize.width / 2,
            y: bounds.midY - pillSize.height / 2,
            width: pillSize.width,
            height: pillSize.height
        )
        let path = NSBezierPath(roundedRect: pillBounds, xRadius: 12, yRadius: 12)
        let shadowPath = NSBezierPath(roundedRect: pillBounds.insetBy(dx: -0.5, dy: -0.5), xRadius: 12.5, yRadius: 12.5)

        NSColor(calibratedWhite: 1, alpha: 0.30).setStroke()
        shadowPath.lineWidth = 2
        shadowPath.stroke()

        let backgroundColor = isRunning
            ? NSColor(calibratedRed: 0.20, green: 0.31, blue: 0.23, alpha: 1)
            : NSColor.controlBackgroundColor
        backgroundColor.setFill()
        path.fill()

        if isRunning {
            NSGraphicsContext.current?.saveGraphicsState()
            path.addClip()

            let fillWidth = max(0, min(pillBounds.width, pillBounds.width * progress))
            if fillWidth > 0 {
                NSColor(calibratedRed: 0.45, green: 0.61, blue: 0.37, alpha: 1).setFill()
                NSRect(x: pillBounds.minX, y: pillBounds.minY, width: fillWidth, height: pillBounds.height).fill()
            }

            NSGraphicsContext.current?.restoreGraphicsState()
        }

        NSColor(calibratedWhite: 1, alpha: isRunning ? 0.12 : 0.35).setStroke()
        let topEdge = NSBezierPath()
        topEdge.move(to: NSPoint(x: pillBounds.minX + 12, y: pillBounds.maxY - 1))
        topEdge.line(to: NSPoint(x: pillBounds.maxX - 12, y: pillBounds.maxY - 1))
        topEdge.lineWidth = 1
        topEdge.stroke()

        NSColor(calibratedWhite: 1, alpha: isRunning ? 0.64 : 0.54).setStroke()
        path.lineWidth = 1
        path.stroke()

        let timeAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 18, weight: .regular),
            .foregroundColor: isRunning
                ? NSColor(calibratedRed: 0.96, green: 0.98, blue: 0.93, alpha: 1)
                : NSColor.labelColor
        ]
        StatusPillRenderer.drawCentered(time, in: pillBounds, attributes: timeAttributes)
    }
}

final class DailyGoalView: NSView {
    var completedMinutes = 0
    var goalMinutes = 370

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 220, height: 38))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let pillSize = NSSize(width: 166, height: 28)
        let pillBounds = NSRect(
            x: bounds.midX - pillSize.width / 2,
            y: bounds.midY - pillSize.height / 2,
            width: pillSize.width,
            height: pillSize.height
        )
        let path = NSBezierPath(roundedRect: pillBounds, xRadius: 10, yRadius: 10)
        let progress = goalMinutes > 0 ? min(1, Double(completedMinutes) / Double(goalMinutes)) : 0

        NSColor.controlBackgroundColor.setFill()
        path.fill()

        NSGraphicsContext.current?.saveGraphicsState()
        path.addClip()

        let fillWidth = max(0, min(pillBounds.width, pillBounds.width * progress))
        if fillWidth > 0 {
            NSColor(calibratedRed: 0.47, green: 0.63, blue: 0.38, alpha: 0.78).setFill()
            NSRect(x: pillBounds.minX, y: pillBounds.minY, width: fillWidth, height: pillBounds.height).fill()
        }

        NSGraphicsContext.current?.restoreGraphicsState()

        NSColor(calibratedWhite: 1, alpha: 0.52).setStroke()
        path.lineWidth = 1
        path.stroke()

        let text = "\(completedMinutes) / \(goalMinutes)m"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular),
            .foregroundColor: NSColor.labelColor
        ]
        StatusPillRenderer.drawCentered(text, in: pillBounds, attributes: attributes)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let dailyGoalMinutes = 370
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusPillView = StatusPillView()
    private let clock = PomodoroClock()
    private let stateStore = LocalStateStore()
    private let notificationPresenter = NotificationPresenter()
    private let menu = NSMenu()
    private let timerItem = NSMenuItem()
    private let timerHeaderView = TimerHeaderView()
    private let dailyGoalItem = NSMenuItem()
    private let dailyGoalView = DailyGoalView()
    private let startPauseItem = NSMenuItem()
    private let skipBreakItem = NSMenuItem()
    private let resetItem = NSMenuItem()
    private var ticker: Timer?
    private var currentFocusStartedAt: Date?
    private var completedSessions: [CompletedFocusSession] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        UNUserNotificationCenter.current().delegate = notificationPresenter
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }

        configureStatusItem()
        configureMenu()
        restoreState()
        startTicker()
        render()
    }

    func applicationWillTerminate(_ notification: Notification) {
        persistState()
        ticker?.invalidate()
    }

    private func configureStatusItem() {
        statusItem.length = StatusPillRenderer.size.width
        statusPillView.statusItem = statusItem
        statusPillView.menu = menu
        statusPillView.toolTip = "Flowy Pomodoro"
        statusItem.view = statusPillView
    }

    private func configureMenu() {
        menu.autoenablesItems = false
        timerItem.view = timerHeaderView
        timerItem.isEnabled = false
        menu.addItem(timerItem)

        dailyGoalItem.view = dailyGoalView
        dailyGoalItem.isEnabled = false
        menu.addItem(dailyGoalItem)

        menu.addItem(.separator())

        startPauseItem.target = self
        startPauseItem.action = #selector(toggleTimer)
        menu.addItem(startPauseItem)

        skipBreakItem.target = self
        skipBreakItem.action = #selector(skipBreak)
        menu.addItem(skipBreakItem)

        resetItem.title = "Reset Focus"
        resetItem.target = self
        resetItem.action = #selector(resetFocus)
        menu.addItem(resetItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Flowy", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func startTicker() {
        ticker = Timer(timeInterval: 1, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
        if let ticker {
            RunLoop.main.add(ticker, forMode: .common)
        }
    }

    @objc private func tick() {
        if let completion = clock.refresh() {
            handle(completion)
        }
        render()
        persistState()
    }

    private func render() {
        let time = PomodoroClock.format(clock.remaining)
        statusPillView.text = time
        statusPillView.progress = clock.progress
        statusPillView.isRunning = clock.isRunning
        statusPillView.setAccessibilityLabel(clock.displayText)
        statusPillView.needsDisplay = true

        timerHeaderView.time = time
        timerHeaderView.progress = clock.progress
        timerHeaderView.isRunning = clock.isRunning
        timerHeaderView.needsDisplay = true

        dailyGoalView.completedMinutes = todayProductiveMinutes()
        dailyGoalView.goalMinutes = dailyGoalMinutes
        dailyGoalView.needsDisplay = true

        startPauseItem.title = clock.isRunning ? "Pause" : "Start"
        skipBreakItem.title = "Skip Break"
        skipBreakItem.isHidden = clock.phase != .shortBreak
        skipBreakItem.isEnabled = clock.phase == .shortBreak
    }

    private func notify(_ completion: PomodoroCompletion) {
        let content = UNMutableNotificationContent()

        switch completion {
        case .focusCompleted:
            content.title = "Focus complete"
            content.body = "Time for a short break."
        case .breakCompleted:
            content.title = "Break complete"
            content.body = "Ready for the next focus session."
        }

        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    @objc private func toggleTimer() {
        if !clock.isRunning, clock.phase == .focus, currentFocusStartedAt == nil {
            currentFocusStartedAt = Date()
        }
        clock.toggle()
        render()
        persistState()
    }

    @objc private func skipBreak() {
        clock.skipBreak()
        render()
        persistState()
    }

    @objc private func resetFocus() {
        clock.reset()
        currentFocusStartedAt = nil
        render()
        persistState()
    }

    private func handle(_ completion: PomodoroCompletion) {
        switch completion {
        case .focusCompleted:
            let endedAt = Date()
            let startedAt = currentFocusStartedAt ?? endedAt.addingTimeInterval(-clock.configuration.focusDuration)
            completedSessions.append(
                CompletedFocusSession(
                    startedAt: startedAt,
                    endedAt: endedAt,
                    duration: clock.configuration.focusDuration
                )
            )
            currentFocusStartedAt = nil
        case .breakCompleted:
            break
        }

        notify(completion)
    }

    private func restoreState() {
        guard var state = stateStore.load() else { return }
        completedSessions = state.completedSessions
        currentFocusStartedAt = state.focusStartedAt

        if state.isRunning {
            applyElapsedTimeSinceLastSave(to: &state)
        }

        clock.restore(phase: state.phase, remaining: state.remaining, isRunning: state.isRunning)
        persistState()
    }

    private func applyElapsedTimeSinceLastSave(to state: inout PersistedAppState) {
        let now = Date()
        var elapsed = max(0, now.timeIntervalSince(state.savedAt))

        while elapsed >= state.remaining, state.isRunning {
            elapsed -= state.remaining

            switch state.phase {
            case .focus:
                let endedAt = now.addingTimeInterval(-elapsed)
                let startedAt = state.focusStartedAt ?? endedAt.addingTimeInterval(-clock.configuration.focusDuration)
                completedSessions.append(
                    CompletedFocusSession(
                        startedAt: startedAt,
                        endedAt: endedAt,
                        duration: clock.configuration.focusDuration
                    )
                )
                currentFocusStartedAt = nil
                state.phase = .shortBreak
                state.remaining = clock.configuration.shortBreakDuration
            case .shortBreak:
                state.phase = .focus
                state.remaining = clock.configuration.focusDuration
                state.isRunning = false
            }
        }

        if state.isRunning {
            state.remaining = max(0, state.remaining - elapsed)
        }

        state.focusStartedAt = currentFocusStartedAt
        state.completedSessions = completedSessions
        state.savedAt = now
    }

    private func persistState() {
        stateStore.save(
            PersistedAppState(
                phase: clock.phase,
                remaining: clock.remaining,
                isRunning: clock.isRunning,
                savedAt: Date(),
                focusStartedAt: currentFocusStartedAt,
                completedSessions: completedSessions
            )
        )
    }

    private func todayProductiveMinutes(now: Date = Date()) -> Int {
        let calendar = Calendar.current
        let completedSeconds = completedSessions
            .filter { calendar.isDate($0.endedAt, inSameDayAs: now) }
            .reduce(0) { $0 + $1.duration }

        return Int((completedSeconds + activeFocusSeconds()).rounded(.down) / 60)
    }

    private func activeFocusSeconds() -> TimeInterval {
        guard clock.phase == .focus, currentFocusStartedAt != nil else { return 0 }
        return max(0, clock.configuration.focusDuration - clock.remaining)
    }

}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
