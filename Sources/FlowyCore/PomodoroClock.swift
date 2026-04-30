import Foundation

public enum PomodoroPhase: String, Codable, Equatable {
    case focus
    case shortBreak

    public var label: String {
        switch self {
        case .focus:
            return "Focus"
        case .shortBreak:
            return "Break"
        }
    }
}

public struct PomodoroConfiguration: Equatable {
    public var focusDuration: TimeInterval
    public var shortBreakDuration: TimeInterval

    public init(
        focusDuration: TimeInterval = 25 * 60,
        shortBreakDuration: TimeInterval = 5 * 60
    ) {
        self.focusDuration = focusDuration
        self.shortBreakDuration = shortBreakDuration
    }

    public func duration(for phase: PomodoroPhase) -> TimeInterval {
        switch phase {
        case .focus:
            return focusDuration
        case .shortBreak:
            return shortBreakDuration
        }
    }
}

public enum PomodoroCompletion: Equatable {
    case focusCompleted
    case breakCompleted
}

public final class PomodoroClock {
    public private(set) var configuration: PomodoroConfiguration
    public private(set) var phase: PomodoroPhase
    public private(set) var remaining: TimeInterval
    public private(set) var isRunning: Bool

    private var endDate: Date?

    public init(
        configuration: PomodoroConfiguration = PomodoroConfiguration(),
        phase: PomodoroPhase = .focus
    ) {
        self.configuration = configuration
        self.phase = phase
        self.remaining = configuration.duration(for: phase)
        self.isRunning = false
    }

    public func restore(phase: PomodoroPhase, remaining: TimeInterval, isRunning: Bool, now: Date = Date()) {
        self.phase = phase
        self.remaining = max(0, min(remaining, configuration.duration(for: phase)))
        self.isRunning = isRunning
        self.endDate = isRunning ? now.addingTimeInterval(self.remaining) : nil
    }

    public func start(now: Date = Date()) {
        guard !isRunning else { return }
        isRunning = true
        endDate = now.addingTimeInterval(remaining)
    }

    public func pause(now: Date = Date()) {
        guard isRunning else { return }
        refresh(now: now)
        isRunning = false
        endDate = nil
    }

    public func toggle(now: Date = Date()) {
        if isRunning {
            pause(now: now)
        } else {
            start(now: now)
        }
    }

    @discardableResult
    public func refresh(now: Date = Date()) -> PomodoroCompletion? {
        guard isRunning, let endDate else { return nil }

        remaining = max(0, endDate.timeIntervalSince(now))
        guard remaining <= 0 else { return nil }

        let completedPhase = phase
        advanceAfterCompletion(now: now)
        return completedPhase == .focus ? .focusCompleted : .breakCompleted
    }

    public func reset(to phase: PomodoroPhase = .focus) {
        self.phase = phase
        remaining = configuration.duration(for: phase)
        isRunning = false
        endDate = nil
    }

    public func skipBreak(now: Date = Date()) {
        guard phase == .shortBreak else { return }
        phase = .focus
        remaining = configuration.focusDuration
        isRunning = false
        endDate = nil
    }

    public func updateConfiguration(_ configuration: PomodoroConfiguration, now: Date = Date()) {
        if isRunning {
            refresh(now: now)
        }

        self.configuration = configuration
        let cappedRemaining = min(remaining, configuration.duration(for: phase))
        remaining = max(1, cappedRemaining)

        if isRunning {
            endDate = now.addingTimeInterval(remaining)
        }
    }

    public var displayText: String {
        "\(phase.label) \(PomodoroClock.format(remaining))"
    }

    public var progress: Double {
        let duration = configuration.duration(for: phase)
        guard duration > 0 else { return 0 }
        return min(1, max(0, 1 - (remaining / duration)))
    }

    public static func format(_ interval: TimeInterval) -> String {
        let totalSeconds = max(0, Int(ceil(interval)))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%02d:%02d", minutes, seconds)
    }

    private func advanceAfterCompletion(now: Date) {
        switch phase {
        case .focus:
            phase = .shortBreak
            remaining = configuration.shortBreakDuration
            isRunning = true
            endDate = now.addingTimeInterval(remaining)
        case .shortBreak:
            phase = .focus
            remaining = configuration.focusDuration
            isRunning = false
            endDate = nil
        }
    }
}
