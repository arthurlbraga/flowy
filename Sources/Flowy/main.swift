import AppKit
import FlowyCore
import IOKit
import UniformTypeIdentifiers
import UserNotifications

final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate, NSUserNotificationCenterDelegate {
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(
        _ center: NSUserNotificationCenter,
        shouldPresent notification: NSUserNotification
    ) -> Bool {
        true
    }
}

enum NotificationDelivery {
    private static let softChimeName = "Glass"

    static func notify(_ completion: PomodoroCompletion) {
        let message: (title: String, body: String)

        switch completion {
        case .focusCompleted:
            message = ("Focus complete", "Time for a short break.")
        case .breakCompleted:
            message = ("Break complete", "Ready for the next focus session.")
        }

        playSoftChime()

        UNUserNotificationCenter.current().getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional, .ephemeral:
                deliverUserNotification(title: message.title, body: message.body)
            case .notDetermined:
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
                    if let error {
                        NSLog("Flowy notification authorization failed: \(error.localizedDescription)")
                    }

                    if granted {
                        deliverUserNotification(title: message.title, body: message.body)
                    } else {
                        deliverLegacyNotification(title: message.title, body: message.body)
                    }
                }
            case .denied:
                NSLog("Flowy notifications are denied in System Settings.")
                deliverLegacyNotification(title: message.title, body: message.body)
            @unknown default:
                deliverLegacyNotification(title: message.title, body: message.body)
            }
        }
    }

    private static func deliverUserNotification(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = nil

        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("Flowy could not deliver notification: \(error.localizedDescription)")
                deliverLegacyNotification(title: title, body: body)
            }
        }
    }

    private static func deliverLegacyNotification(title: String, body: String) {
        let notification = NSUserNotification()
        notification.title = title
        notification.informativeText = body
        notification.soundName = nil
        NSUserNotificationCenter.default.deliver(notification)
    }

    private static func playSoftChime() {
        DispatchQueue.main.async {
            if let sound = NSSound(named: softChimeName) {
                sound.volume = 0.72
                sound.play()
            } else {
                NSSound.beep()
            }
        }
    }
}

struct CompletedFocusSession: Codable {
    let startedAt: Date
    let endedAt: Date
    let duration: TimeInterval
}

struct FocusRunInterval: Codable, Equatable {
    let startedAt: Date
    let endedAt: Date
}

struct TaskTimeAllocation: Codable, Equatable {
    let endedAt: Date
    let duration: TimeInterval
}

struct TaskSubtask: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String

    init(id: UUID = UUID(), title: String) {
        self.id = id
        self.title = title
    }
}

struct TaskLink: Codable, Equatable {
    var title: String
    var url: String
}

struct TrackedTask: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var allottedSeconds: TimeInterval
    var completedAt: Date?
    var allocations: [TaskTimeAllocation]?
    var subtasks: [TaskSubtask]?
    var githubLink: TaskLink?
    var jiraLink: TaskLink?

    init(
        id: UUID = UUID(),
        title: String,
        allottedSeconds: TimeInterval = 0,
        completedAt: Date? = nil,
        allocations: [TaskTimeAllocation] = [],
        subtasks: [TaskSubtask] = [],
        githubLink: TaskLink? = nil,
        jiraLink: TaskLink? = nil
    ) {
        self.id = id
        self.title = title
        self.allottedSeconds = allottedSeconds
        self.completedAt = completedAt
        self.allocations = allocations
        self.subtasks = subtasks
        self.githubLink = githubLink
        self.jiraLink = jiraLink
    }

    var isCompleted: Bool {
        completedAt != nil
    }
}

struct PersistedAppState: Codable {
    var phase: PomodoroPhase
    var remaining: TimeInterval
    var isRunning: Bool
    var savedAt: Date
    var focusStartedAt: Date?
    var completedSessions: [CompletedFocusSession]
    var focusCyclesInSet: Int?
    var noBreakNoGain: Bool?
    var tasks: [TrackedTask]?
    var taskAllocationAnchorAt: Date?
    var dailyStateDay: Date?
    var focusRunIntervals: [FocusRunInterval]?
    var currentFocusRunStartedAt: Date?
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

extension Array where Element == FocusRunInterval {
    func overlaps(start: Date, end: Date) -> Bool {
        contains { interval in
            Swift.max(interval.startedAt, start) < Swift.min(interval.endedAt, end)
        }
    }
}

enum UserIdleTime {
    private static let nanosecondsPerSecond = 1_000_000_000.0

    static func seconds() -> TimeInterval? {
        let propertyName = "HIDIdleTime" as CFString
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        guard let property = IORegistryEntryCreateCFProperty(
            service,
            propertyName,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }

        if let nanoseconds = property as? NSNumber {
            return nanoseconds.doubleValue / nanosecondsPerSecond
        }

        return nil
    }
}

struct TaskExportRow {
    let date: Date
    let name: String
    let task: String
    let status: String
    let customer: String
    let githubLink: TaskLink?
    let jiraLink: TaskLink?
    let withGermain: String
    let withCustomer: String
    let durationMinutes: Int
}

enum TaskXLSXExporter {
    static func export(rows: [TaskExportRow], to outputURL: URL) throws {
        let fileManager = FileManager.default
        let workingDirectory = fileManager.temporaryDirectory
            .appendingPathComponent("FlowyExport-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? fileManager.removeItem(at: workingDirectory)
        }

        try createWorkbookFiles(rows: rows, in: workingDirectory)
        try? fileManager.removeItem(at: outputURL)
        try zipWorkbook(at: workingDirectory, to: outputURL)
    }

    private static func createWorkbookFiles(rows: [TaskExportRow], in directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: directory.appendingPathComponent("_rels", isDirectory: true), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: directory.appendingPathComponent("xl", isDirectory: true), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: directory.appendingPathComponent("xl/_rels", isDirectory: true), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: directory.appendingPathComponent("xl/worksheets", isDirectory: true), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: directory.appendingPathComponent("xl/worksheets/_rels", isDirectory: true), withIntermediateDirectories: true)

        try write(contentTypesXML, to: directory.appendingPathComponent("[Content_Types].xml"))
        try write(rootRelationshipsXML, to: directory.appendingPathComponent("_rels/.rels"))
        try write(workbookXML, to: directory.appendingPathComponent("xl/workbook.xml"))
        try write(workbookRelationshipsXML, to: directory.appendingPathComponent("xl/_rels/workbook.xml.rels"))
        try write(stylesXML, to: directory.appendingPathComponent("xl/styles.xml"))
        try write(worksheetXML(rows: rows), to: directory.appendingPathComponent("xl/worksheets/sheet1.xml"))
        try write(worksheetRelationshipsXML(rows: rows), to: directory.appendingPathComponent("xl/worksheets/_rels/sheet1.xml.rels"))
    }

    private static func write(_ text: String, to url: URL) throws {
        try text.data(using: .utf8)?.write(to: url, options: .atomic)
    }

    private static func zipWorkbook(at directory: URL, to outputURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = directory
        process.arguments = ["-q", "-r", outputURL.path, "."]

        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "FlowyExport",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: "Could not create XLSX archive."]
            )
        }
    }

    private static func worksheetXML(rows: [TaskExportRow]) -> String {
        let headers = [
            "Date",
            "Name",
            "Task",
            "Status",
            "Customer",
            "Github URL",
            "Jira URL",
            "With Germain?",
            "With Customer?",
            "Duration"
        ]
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        let hyperlinks = worksheetHyperlinks(rows: rows)

        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
        <sheetViews><sheetView workbookViewId="0"/></sheetViews>
        <sheetFormatPr defaultRowHeight="15"/>
        <cols><col min="1" max="10" width="18" customWidth="1"/></cols>
        <sheetData>
        """

        xml += rowXML(index: 1, values: headers)

        for (offset, row) in rows.enumerated() {
            xml += rowXML(
                index: offset + 2,
                values: [
                    formatter.string(from: row.date),
                    row.name,
                    row.task,
                    row.status,
                    row.customer,
                    row.githubLink?.title ?? "",
                    row.jiraLink?.title ?? "",
                    row.withGermain,
                    row.withCustomer
                ],
                numericTail: row.durationMinutes
            )
        }

        xml += """
        </sheetData>
        \(hyperlinksXML(hyperlinks))
        </worksheet>
        """
        return xml
    }

    private struct WorksheetHyperlink {
        let cell: String
        let relationshipID: String
        let url: String
    }

    private static func worksheetHyperlinks(rows: [TaskExportRow]) -> [WorksheetHyperlink] {
        var hyperlinks: [WorksheetHyperlink] = []

        for (offset, row) in rows.enumerated() {
            let rowNumber = offset + 2
            if let githubLink = row.githubLink, !githubLink.url.isEmpty {
                hyperlinks.append(
                    WorksheetHyperlink(
                        cell: "F\(rowNumber)",
                        relationshipID: "rId\(hyperlinks.count + 1)",
                        url: githubLink.url
                    )
                )
            }
            if let jiraLink = row.jiraLink, !jiraLink.url.isEmpty {
                hyperlinks.append(
                    WorksheetHyperlink(
                        cell: "G\(rowNumber)",
                        relationshipID: "rId\(hyperlinks.count + 1)",
                        url: jiraLink.url
                    )
                )
            }
        }

        return hyperlinks
    }

    private static func hyperlinksXML(_ hyperlinks: [WorksheetHyperlink]) -> String {
        guard !hyperlinks.isEmpty else { return "" }

        let entries = hyperlinks
            .map { "<hyperlink ref=\"\($0.cell)\" r:id=\"\($0.relationshipID)\"/>" }
            .joined()
        return """
        <hyperlinks>\(entries)</hyperlinks>
        """
    }

    private static func worksheetRelationshipsXML(rows: [TaskExportRow]) -> String {
        let hyperlinks = worksheetHyperlinks(rows: rows)
        let relationships = hyperlinks
            .map {
                "<Relationship Id=\"\($0.relationshipID)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/hyperlink\" Target=\"\(escapeXML($0.url))\" TargetMode=\"External\"/>"
            }
            .joined()

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(relationships)</Relationships>
        """
    }

    private static func rowXML(index: Int, values: [String], numericTail: Int? = nil) -> String {
        let lineCount = values
            .map { $0.components(separatedBy: .newlines).count }
            .max() ?? 1
        let rowHeight = max(15, lineCount * 15)
        let rowAttributes = lineCount > 1
            ? " r=\"\(index)\" ht=\"\(rowHeight)\" customHeight=\"1\""
            : " r=\"\(index)\""

        var xml = "<row\(rowAttributes)>"
        for (columnIndex, value) in values.enumerated() {
            let column = columnName(columnIndex + 1)
            let styleIndex: Int?
            if column == "C" {
                styleIndex = 1
            } else if column == "F" || column == "G" {
                styleIndex = 2
            } else {
                styleIndex = nil
            }
            xml += inlineStringCellXML(column: column, row: index, value: value, styleIndex: styleIndex)
        }

        if let numericTail {
            xml += numberCellXML(column: columnName(values.count + 1), row: index, value: numericTail)
        }

        xml += "</row>"
        return xml
    }

    private static func inlineStringCellXML(column: String, row: Int, value: String, styleIndex: Int? = nil) -> String {
        let styleAttribute = styleIndex.map { " s=\"\($0)\"" } ?? ""
        return "<c r=\"\(column)\(row)\"\(styleAttribute) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escapeXML(value))</t></is></c>"
    }

    private static func numberCellXML(column: String, row: Int, value: Int) -> String {
        "<c r=\"\(column)\(row)\"><v>\(value)</v></c>"
    }

    private static func columnName(_ index: Int) -> String {
        var index = index
        var result = ""
        while index > 0 {
            index -= 1
            result = String(UnicodeScalar(65 + index % 26)!) + result
            index /= 26
        }
        return result
    }

    private static func escapeXML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
            .replacingOccurrences(of: "\r\n", with: "&#10;")
            .replacingOccurrences(of: "\n", with: "&#10;")
            .replacingOccurrences(of: "\r", with: "&#10;")
    }

    private static let contentTypesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
    <Default Extension="xml" ContentType="application/xml"/>
    <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
    <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
    <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
    </Types>
    """

    private static let rootRelationshipsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
    </Relationships>
    """

    private static let workbookXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
    <sheets><sheet name="Daily Tasks" sheetId="1" r:id="rId1"/></sheets>
    </workbook>
    """

    private static let workbookRelationshipsXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
    <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
    </Relationships>
    """

    private static let stylesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
    <fonts count="2">
    <font><sz val="11"/><color theme="1"/><name val="Aptos"/><family val="2"/></font>
    <font><u/><sz val="11"/><color rgb="FF0563C1"/><name val="Aptos"/><family val="2"/></font>
    </fonts>
    <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>
    <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
    <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
    <cellXfs count="3">
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
    <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment wrapText="1" vertical="top"/></xf>
    <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>
    </cellXfs>
    <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
    </styleSheet>
    """
}

enum StatusPillRenderer {
    static let size = NSSize(width: 62, height: 20)

    static func draw(in bounds: NSRect, text: String, progress: Double, phase: PomodoroPhase, isRunning: Bool) {
        let trackRect = bounds.insetBy(dx: 1, dy: 1)
        let track = NSBezierPath(roundedRect: trackRect, xRadius: 9, yRadius: 9)
        let palette = PillPalette(phase: phase)

        NSColor(calibratedWhite: 1, alpha: isRunning ? 0.08 : 0.12).setFill()
        track.fill()

        if isRunning {
            palette.background.setFill()
            track.fill()

            NSGraphicsContext.current?.saveGraphicsState()
            track.addClip()

            let fillWidth = max(0, min(trackRect.width, trackRect.width * progress))
            if fillWidth > 0 {
                let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY, width: fillWidth, height: trackRect.height)
                palette.fill.setFill()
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
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: isRunning
                ? palette.text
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

struct PillPalette {
    let background: NSColor
    let fill: NSColor
    let text: NSColor

    init(phase: PomodoroPhase) {
        switch phase {
        case .focus:
            background = NSColor(calibratedRed: 0.22, green: 0.33, blue: 0.24, alpha: 0.92)
            fill = NSColor(calibratedRed: 0.47, green: 0.63, blue: 0.38, alpha: 1)
            text = NSColor(calibratedRed: 0.94, green: 0.97, blue: 0.91, alpha: 1)
        case .shortBreak:
            background = NSColor(calibratedRed: 0.49, green: 0.40, blue: 0.18, alpha: 0.94)
            fill = NSColor(calibratedRed: 0.77, green: 0.63, blue: 0.28, alpha: 1)
            text = NSColor(calibratedRed: 1.00, green: 0.97, blue: 0.82, alpha: 1)
        }
    }
}

enum MenuMetrics {
    static let width: CGFloat = 360
}

final class StatusPillView: NSView {
    weak var statusItem: NSStatusItem?
    var text = "25:00"
    var progress = 0.0
    var phase = PomodoroPhase.focus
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
        StatusPillRenderer.draw(in: bounds, text: text, progress: progress, phase: phase, isRunning: isRunning)
    }

    override func mouseDown(with event: NSEvent) {
        guard let menu, let statusItem else { return }
        statusItem.popUpMenu(menu)
    }
}

final class TimerHeaderView: NSView {
    var time = "25:00"
    var progress = 0.0
    var phase = PomodoroPhase.focus
    var isRunning = false

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 49))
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
        let palette = PillPalette(phase: phase)

        NSColor(calibratedWhite: 1, alpha: 0.30).setStroke()
        shadowPath.lineWidth = 2
        shadowPath.stroke()

        let backgroundColor = isRunning
            ? palette.background
            : NSColor.controlBackgroundColor
        backgroundColor.setFill()
        path.fill()

        if isRunning {
            NSGraphicsContext.current?.saveGraphicsState()
            path.addClip()

            let fillWidth = max(0, min(pillBounds.width, pillBounds.width * progress))
            if fillWidth > 0 {
                palette.fill.setFill()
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
                ? palette.text
                : NSColor.labelColor
        ]
        StatusPillRenderer.drawCentered(time, in: pillBounds, attributes: timeAttributes)
    }
}

final class DailyGoalView: NSView {
    var completedMinutes = 0
    var goalMinutes = 370
    var focusMinutes = 25

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 42))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let dotCount = max(1, Int(ceil(Double(goalMinutes) / Double(max(1, focusMinutes)))))
        let completedDots = min(dotCount, completedMinutes / max(1, focusMinutes))
        let columns = 8
        let rows = Int(ceil(Double(dotCount) / Double(columns)))
        let dotDiameter: CGFloat = 6
        let spacing: CGFloat = 7
        let horizontalPadding: CGFloat = 12
        let verticalPadding: CGFloat = 8
        let contentWidth = CGFloat(columns) * dotDiameter + CGFloat(columns - 1) * spacing
        let contentHeight = CGFloat(rows) * dotDiameter + CGFloat(rows - 1) * spacing
        let backingSize = NSSize(
            width: contentWidth + horizontalPadding * 2,
            height: contentHeight + verticalPadding * 2
        )
        let backingRect = NSRect(
            x: bounds.midX - backingSize.width / 2,
            y: bounds.midY - backingSize.height / 2,
            width: backingSize.width,
            height: backingSize.height
        )
        let backingPath = NSBezierPath(roundedRect: backingRect, xRadius: 9, yRadius: 9)

        NSColor(calibratedRed: 0.10, green: 0.18, blue: 0.12, alpha: 0.20).setFill()
        backingPath.fill()
        NSColor(calibratedRed: 0.42, green: 0.58, blue: 0.34, alpha: 0.28).setStroke()
        backingPath.lineWidth = 1
        backingPath.stroke()

        let startX = backingRect.midX - contentWidth / 2
        let startY = backingRect.midY + contentHeight / 2 - dotDiameter

        for index in 0..<dotCount {
            let column = index % columns
            let row = index / columns
            let rect = NSRect(
                x: startX + CGFloat(column) * (dotDiameter + spacing),
                y: startY - CGFloat(row) * (dotDiameter + spacing),
                width: dotDiameter,
                height: dotDiameter
            )
            let path = NSBezierPath(ovalIn: rect)

            if index < completedDots {
                NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 1).setFill()
                path.fill()
                NSColor(calibratedWhite: 1, alpha: 0.54).setStroke()
            } else {
                NSColor(calibratedWhite: 1, alpha: 0.07).setFill()
                path.fill()
                NSColor(calibratedWhite: 1, alpha: 0.18).setStroke()
            }

            path.lineWidth = 1
            path.stroke()
        }
    }
}

final class FocusCycleView: NSView {
    var completedCycles = 0
    var totalCycles = 4

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 30))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let backingSize = NSSize(width: 76, height: 16)
        let backingRect = NSRect(
            x: bounds.midX - backingSize.width / 2,
            y: bounds.midY - backingSize.height / 2,
            width: backingSize.width,
            height: backingSize.height
        )
        let backingPath = NSBezierPath(roundedRect: backingRect, xRadius: 7, yRadius: 7)
        NSColor(calibratedRed: 0.10, green: 0.18, blue: 0.12, alpha: 0.26).setFill()
        backingPath.fill()
        NSColor(calibratedRed: 0.42, green: 0.58, blue: 0.34, alpha: 0.32).setStroke()
        backingPath.lineWidth = 1
        backingPath.stroke()

        let dotDiameter: CGFloat = 8
        let spacing: CGFloat = 10
        let totalWidth = CGFloat(totalCycles) * dotDiameter + CGFloat(totalCycles - 1) * spacing
        let startX = bounds.midX - totalWidth / 2
        let y = bounds.midY - dotDiameter / 2

        for index in 0..<totalCycles {
            let rect = NSRect(
                x: startX + CGFloat(index) * (dotDiameter + spacing),
                y: y,
                width: dotDiameter,
                height: dotDiameter
            )
            let path = NSBezierPath(ovalIn: rect)

            if index < completedCycles {
                NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 1).setFill()
                path.fill()
                NSColor(calibratedWhite: 1, alpha: 0.62).setStroke()
            } else {
                NSColor(calibratedWhite: 1, alpha: 0.08).setFill()
                path.fill()
                NSColor(calibratedWhite: 1, alpha: 0.24).setStroke()
            }

            path.lineWidth = 1
            path.stroke()
        }
    }
}

final class NextWinView: NSView {
    var detail = "First focus"

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 36))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let pillSize = NSSize(width: 166, height: 32)
        let pillBounds = NSRect(
            x: bounds.midX - pillSize.width / 2,
            y: bounds.midY - pillSize.height / 2,
            width: pillSize.width,
            height: pillSize.height
        )
        let path = NSBezierPath(roundedRect: pillBounds, xRadius: 9, yRadius: 9)
        NSColor(calibratedWhite: 1, alpha: 0.08).setFill()
        path.fill()
        NSColor(calibratedWhite: 1, alpha: 0.22).setStroke()
        path.lineWidth = 1
        path.stroke()

        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .medium),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let detailAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]

        drawCentered("Next win", in: NSRect(x: pillBounds.minX, y: pillBounds.minY + 16, width: pillBounds.width, height: 11), attributes: titleAttributes)
        drawCentered(detail, in: NSRect(x: pillBounds.minX, y: pillBounds.minY + 4, width: pillBounds.width, height: 14), attributes: detailAttributes)
    }

    private func drawCentered(_ text: String, in bounds: NSRect, attributes: [NSAttributedString.Key: Any]) {
        let attributed = NSAttributedString(string: text, attributes: attributes)
        let size = attributed.size()
        let textRect = NSRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2 + 0.5,
            width: min(size.width, bounds.width),
            height: size.height
        )
        attributed.draw(in: textRect)
    }
}

final class EndShiftETAView: NSView {
    var text = "ETA: --:--"

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 28))
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let pillSize = NSSize(width: 166, height: 24)
        let pillBounds = NSRect(
            x: bounds.midX - pillSize.width / 2,
            y: bounds.midY - pillSize.height / 2,
            width: pillSize.width,
            height: pillSize.height
        )
        let path = NSBezierPath(roundedRect: pillBounds, xRadius: 9, yRadius: 9)
        NSColor(calibratedRed: 0.10, green: 0.18, blue: 0.12, alpha: 0.18).setFill()
        path.fill()
        NSColor(calibratedRed: 0.42, green: 0.58, blue: 0.34, alpha: 0.24).setStroke()
        path.lineWidth = 1
        path.stroke()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        StatusPillRenderer.drawCentered(text, in: pillBounds, attributes: attributes)
    }
}

final class PasteFriendlyTextField: NSTextField {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags == .command, let key = event.charactersIgnoringModifiers?.lowercased() else {
            return super.performKeyEquivalent(with: event)
        }

        switch key {
        case "v":
            currentEditor()?.paste(self)
        case "c":
            currentEditor()?.copy(self)
        case "x":
            currentEditor()?.cut(self)
        case "a":
            currentEditor()?.selectAll(self)
        default:
            return super.performKeyEquivalent(with: event)
        }

        return true
    }
}

final class TaskListView: NSView, NSTextFieldDelegate {
    private enum TimeTransferDirection {
        case fromAnchor
        case toAnchor
    }

    private struct PendingTimeTransfer {
        let anchorID: UUID
        let seconds: TimeInterval
        let direction: TimeTransferDirection
    }

    private enum ButtonFeedback: Equatable {
        case addTask
        case export
        case copy
        case complete(UUID)
        case assign(UUID)
        case addSubtask(UUID)
        case addLink(UUID)
        case remove(UUID)
        case editTime(UUID)
    }

    var onAddTask: ((String) -> Void)?
    var onRenameTask: ((UUID, String) -> Void)?
    var onAddSubtask: ((UUID, String) -> Void)?
    var onAddTaskLink: ((UUID, String, String) -> Void)?
    var onCompleteTask: ((UUID) -> Void)?
    var onAssignTask: ((UUID) -> Void)?
    var onRemoveTask: ((UUID) -> Void)?
    var onUpdateTaskTime: ((UUID, TimeInterval) -> Void)?
    var onTransferTaskTime: ((UUID, UUID, TimeInterval) -> Void)?
    var onExportTasks: (() -> Void)?
    var onCopyTasks: (() -> Void)?

    private var tasks: [TrackedTask] = []
    private var completeRects: [UUID: NSRect] = [:]
    private var assignRects: [UUID: NSRect] = [:]
    private var addSubtaskRects: [UUID: NSRect] = [:]
    private var addLinkRects: [UUID: NSRect] = [:]
    private var removeRects: [UUID: NSRect] = [:]
    private var timeRects: [UUID: NSRect] = [:]
    private var titleRects: [UUID: NSRect] = [:]
    private var addRect = NSRect.zero
    private var exportRect = NSRect.zero
    private var copyRect = NSRect.zero
    private var editingTaskID: UUID?
    private var editingTimeTaskID: UUID?
    private var pendingTimeTransfer: PendingTimeTransfer?
    private var addingSubtaskTaskID: UUID?
    private var addingLinkTaskID: UUID?
    private var trackedFeedbackTaskID: UUID?
    private var buttonFeedback: ButtonFeedback?
    private let newTaskField = PasteFriendlyTextField()
    private let editTaskField = PasteFriendlyTextField()
    private let editTimeField = PasteFriendlyTextField()
    private let newSubtaskField = PasteFriendlyTextField()
    private let newLinkField = PasteFriendlyTextField()

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 58))
        configureTextFields()
    }

    required init?(coder: NSCoder) {
        nil
    }

    func update(tasks: [TrackedTask]) {
        self.tasks = tasks
        let taskIDs = Set(tasks.map(\.id))
        if let editingTaskID, !taskIDs.contains(editingTaskID) {
            self.editingTaskID = nil
            editTaskField.isHidden = true
        }
        if let editingTimeTaskID, !taskIDs.contains(editingTimeTaskID) {
            self.editingTimeTaskID = nil
            editTimeField.isHidden = true
        }
        if let pendingTimeTransfer, !taskIDs.contains(pendingTimeTransfer.anchorID) {
            self.pendingTimeTransfer = nil
        }
        if let addingSubtaskTaskID, !taskIDs.contains(addingSubtaskTaskID) {
            self.addingSubtaskTaskID = nil
            newSubtaskField.isHidden = true
        }
        if let addingLinkTaskID, !taskIDs.contains(addingLinkTaskID) {
            self.addingLinkTaskID = nil
            newLinkField.isHidden = true
        }
        let contentHeight = tasks.reduce(CGFloat(0)) { total, task in
            total + rowHeight(for: task)
        }
        frame.size.height = CGFloat(70) + max(CGFloat(28), contentHeight)
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        newTaskField.frame = NSRect(x: 26, y: bounds.maxY - 57, width: bounds.width - 86, height: 22)
        layoutTimeFieldForCurrentTask()
        layoutSubtaskFieldForCurrentTask()
        layoutLinkFieldForCurrentTask()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        completeRects.removeAll()
        assignRects.removeAll()
        addSubtaskRects.removeAll()
        addLinkRects.removeAll()
        removeRects.removeAll()
        timeRects.removeAll()
        titleRects.removeAll()
        copyRect = .zero

        drawHeader()

        if tasks.isEmpty {
            drawEmptyState()
            return
        }

        var rowTop = bounds.maxY - 64
        for task in tasks {
            draw(task: task, rowTop: rowTop)
            rowTop -= rowHeight(for: task)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if handlePendingTransferClick(at: point) {
            return
        }

        if addRect.contains(point) {
            showButtonFeedback(.addTask)
            addTaskFromField()
            return
        }

        if exportRect.contains(point) {
            showButtonFeedback(.export)
            onExportTasks?()
            return
        }

        if copyRect.contains(point) {
            showButtonFeedback(.copy)
            onCopyTasks?()
            return
        }

        for task in tasks {
            if let rect = completeRects[task.id], rect.contains(point) {
                showButtonFeedback(.complete(task.id))
                pendingTimeTransfer = nil
                onCompleteTask?(task.id)
                return
            }

            if let rect = assignRects[task.id], rect.contains(point), !task.isCompleted {
                showButtonFeedback(.assign(task.id))
                pendingTimeTransfer = nil
                showTrackedFeedback(for: task.id)
                onAssignTask?(task.id)
                return
            }

            if let rect = addSubtaskRects[task.id], rect.contains(point), !task.isCompleted {
                showButtonFeedback(.addSubtask(task.id))
                pendingTimeTransfer = nil
                beginAddingSubtask(to: task)
                return
            }

            if let rect = addLinkRects[task.id], rect.contains(point), !task.isCompleted {
                showButtonFeedback(.addLink(task.id))
                pendingTimeTransfer = nil
                beginAddingLink(to: task)
                return
            }

            if let rect = removeRects[task.id], rect.contains(point) {
                showButtonFeedback(.remove(task.id))
                pendingTimeTransfer = nil
                onRemoveTask?(task.id)
                return
            }

            if let rect = timeRects[task.id], rect.contains(point) {
                showButtonFeedback(.editTime(task.id))
                beginEditingTime(for: task, in: rect)
                return
            }

            if let rect = titleRects[task.id], rect.contains(point) {
                pendingTimeTransfer = nil
                beginRenaming(task: task, in: rect)
                return
            }
        }
    }

    private func handlePendingTransferClick(at point: NSPoint) -> Bool {
        guard let pendingTimeTransfer else { return false }

        for task in tasks where task.id != pendingTimeTransfer.anchorID {
            let candidateRects = [
                titleRects[task.id],
                timeRects[task.id],
                completeRects[task.id]
            ].compactMap { $0 }
            if candidateRects.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(point) }) {
                showButtonFeedback(.assign(task.id))
                showTrackedFeedback(for: task.id)
                switch pendingTimeTransfer.direction {
                case .fromAnchor:
                    onTransferTaskTime?(pendingTimeTransfer.anchorID, task.id, pendingTimeTransfer.seconds)
                case .toAnchor:
                    onTransferTaskTime?(task.id, pendingTimeTransfer.anchorID, pendingTimeTransfer.seconds)
                }
                self.pendingTimeTransfer = nil
                needsDisplay = true
                return true
            }
        }

        self.pendingTimeTransfer = nil
        needsDisplay = true
        return false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        if notification.object as? NSTextField === editTaskField {
            commitRename()
        } else if notification.object as? NSTextField === editTimeField {
            commitTimeEdit()
        } else if notification.object as? NSTextField === newSubtaskField {
            commitSubtask()
        } else if notification.object as? NSTextField === newLinkField {
            commitLink()
        }
    }

    private func configureTextFields() {
        [newTaskField, editTaskField, editTimeField, newSubtaskField, newLinkField].forEach { field in
            field.font = NSFont.systemFont(ofSize: 12, weight: .regular)
            field.isBezeled = true
            field.isBordered = true
            field.focusRingType = .none
            field.delegate = self
            addSubview(field)
        }

        newTaskField.placeholderString = "New task"
        newTaskField.target = self
        newTaskField.action = #selector(addTaskFromField)

        editTaskField.isHidden = true
        editTaskField.target = self
        editTaskField.action = #selector(commitRename)

        editTimeField.isHidden = true
        editTimeField.placeholderString = "Minutes"
        editTimeField.target = self
        editTimeField.action = #selector(commitTimeEdit)

        newSubtaskField.placeholderString = "New subtask"
        newSubtaskField.isHidden = true
        newSubtaskField.target = self
        newSubtaskField.action = #selector(commitSubtask)

        newLinkField.placeholderString = "Link title | URL"
        newLinkField.isHidden = true
        newLinkField.target = self
        newLinkField.action = #selector(commitLink)
    }

    private func drawHeader() {
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        "Tasks".draw(
            in: NSRect(x: 26, y: bounds.maxY - 24, width: bounds.width - 142, height: 14),
            withAttributes: titleAttributes
        )

        copyRect = NSRect(x: bounds.maxX - 108, y: bounds.maxY - 27, width: 22, height: 22)
        drawCopyButton(in: copyRect, active: buttonFeedback == .copy)

        exportRect = NSRect(x: bounds.maxX - 78, y: bounds.maxY - 27, width: 22, height: 22)
        drawExportButton(in: exportRect, active: buttonFeedback == .export)

        addRect = NSRect(x: bounds.maxX - 48, y: bounds.maxY - 57, width: 22, height: 22)
        let path = NSBezierPath(ovalIn: addRect)
        let addActive = buttonFeedback == .addTask
        (addActive
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.46)
            : NSColor(calibratedWhite: 1, alpha: 0.11)
        ).setFill()
        path.fill()
        (addActive
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.75)
            : NSColor(calibratedWhite: 1, alpha: 0.25)
        ).setStroke()
        path.lineWidth = 1
        path.stroke()

        (addActive ? NSColor.white : NSColor.labelColor).setStroke()
        let plus = NSBezierPath()
        plus.move(to: NSPoint(x: addRect.midX - 5, y: addRect.midY))
        plus.line(to: NSPoint(x: addRect.midX + 5, y: addRect.midY))
        plus.move(to: NSPoint(x: addRect.midX, y: addRect.midY - 5))
        plus.line(to: NSPoint(x: addRect.midX, y: addRect.midY + 5))
        plus.lineWidth = 1.4
        plus.lineCapStyle = .round
        plus.stroke()
    }

    private func drawExportButton(in rect: NSRect, active: Bool) {
        let path = NSBezierPath(ovalIn: rect)
        buttonFillColor(active: active).setFill()
        path.fill()
        buttonStrokeColor(active: active).setStroke()
        path.lineWidth = 1
        path.stroke()

        (active ? NSColor.white : NSColor.labelColor).setStroke()
        let arrow = NSBezierPath()
        arrow.move(to: NSPoint(x: rect.midX, y: rect.maxY - 5))
        arrow.line(to: NSPoint(x: rect.midX, y: rect.minY + 8))
        arrow.move(to: NSPoint(x: rect.midX - 4, y: rect.minY + 12))
        arrow.line(to: NSPoint(x: rect.midX, y: rect.minY + 8))
        arrow.line(to: NSPoint(x: rect.midX + 4, y: rect.minY + 12))
        arrow.move(to: NSPoint(x: rect.minX + 5, y: rect.minY + 5))
        arrow.line(to: NSPoint(x: rect.maxX - 5, y: rect.minY + 5))
        arrow.lineWidth = 1.4
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.stroke()
    }

    private func drawCopyButton(in rect: NSRect, active: Bool) {
        let path = NSBezierPath(ovalIn: rect)
        buttonFillColor(active: active).setFill()
        path.fill()
        buttonStrokeColor(active: active).setStroke()
        path.lineWidth = 1
        path.stroke()

        (active ? NSColor.white : NSColor.labelColor).setStroke()
        let backRect = NSRect(x: rect.minX + 7, y: rect.minY + 7, width: 8, height: 9)
        let frontRect = NSRect(x: rect.minX + 5, y: rect.minY + 5, width: 8, height: 9)
        NSBezierPath(roundedRect: backRect, xRadius: 1.5, yRadius: 1.5).stroke()
        NSBezierPath(roundedRect: frontRect, xRadius: 1.5, yRadius: 1.5).stroke()
    }

    private func buttonFillColor(active: Bool) -> NSColor {
        active
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.46)
            : NSColor(calibratedWhite: 1, alpha: 0.11)
    }

    private func buttonStrokeColor(active: Bool) -> NSColor {
        active
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.75)
            : NSColor(calibratedWhite: 1, alpha: 0.25)
    }

    private func drawEmptyState() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor
        ]
        "Tasks you add here stay local".draw(
            in: NSRect(x: 26, y: 14, width: bounds.width - 52, height: 18),
            withAttributes: attributes
        )
    }

    private func draw(task: TrackedTask, rowTop: CGFloat) {
        let rowRect = NSRect(x: 18, y: rowTop - 22, width: bounds.width - 36, height: 24)
        let checkboxRect = NSRect(x: rowRect.minX + 6, y: rowRect.midY - 7, width: 14, height: 14)
        let assignRect = NSRect(x: rowRect.maxX - 30, y: rowRect.midY - 9, width: 24, height: 18)
        let addSubtaskRect = NSRect(x: rowRect.maxX - 100, y: rowRect.midY - 8, width: 18, height: 16)
        let addLinkRect = NSRect(x: rowRect.maxX - 124, y: rowRect.midY - 8, width: 18, height: 16)
        let removeRect = NSRect(x: rowRect.maxX - 148, y: rowRect.midY - 8, width: 18, height: 16)
        let timeRect = NSRect(x: rowRect.maxX - 72, y: rowRect.midY - 7, width: 36, height: 16)
        completeRects[task.id] = checkboxRect
        removeRects[task.id] = removeRect
        timeRects[task.id] = timeRect

        let rowPath = NSBezierPath(roundedRect: rowRect, xRadius: 7, yRadius: 7)
        rowFillColor(for: task).setFill()
        rowPath.fill()

        drawCheckbox(in: checkboxRect, checked: task.isCompleted, active: buttonFeedback == .complete(task.id))

        let titleRect = NSRect(x: checkboxRect.maxX + 9, y: rowRect.midY - 7, width: rowRect.width - 175, height: 16)
        titleRects[task.id] = titleRect
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.lineBreakMode = .byTruncatingTail
        var titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: task.isCompleted ? NSColor.secondaryLabelColor : NSColor.labelColor,
            .paragraphStyle: titleStyle
        ]
        if task.isCompleted {
            titleAttributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        task.title.draw(in: titleRect, withAttributes: titleAttributes)

        let timeAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        if buttonFeedback == .editTime(task.id) || editingTimeTaskID == task.id {
            NSColor(calibratedWhite: 1, alpha: 0.10).setFill()
            NSBezierPath(roundedRect: timeRect.insetBy(dx: -2, dy: -1), xRadius: 5, yRadius: 5).fill()
        }
        formatTaskTime(task.allottedSeconds).draw(
            in: timeRect,
            withAttributes: timeAttributes
        )

        drawSubtasks(for: task, below: rowRect)
        drawLinks(for: task, below: rowRect)
        layoutSubtaskFieldIfNeeded(for: task, below: rowRect)
        layoutLinkFieldIfNeeded(for: task, below: rowRect)
        layoutTimeFieldIfNeeded(for: task, in: timeRect)

        drawRemoveButton(in: removeRect, active: buttonFeedback == .remove(task.id))

        guard !task.isCompleted else { return }

        addSubtaskRects[task.id] = addSubtaskRect
        drawAddSubtaskButton(in: addSubtaskRect, active: buttonFeedback == .addSubtask(task.id))

        addLinkRects[task.id] = addLinkRect
        drawAddLinkButton(in: addLinkRect, active: buttonFeedback == .addLink(task.id))

        assignRects[task.id] = assignRect
        let assignPath = NSBezierPath(roundedRect: assignRect, xRadius: 8, yRadius: 8)
        let isFeedbackActive = trackedFeedbackTaskID == task.id || buttonFeedback == .assign(task.id)
        let fillAlpha = isFeedbackActive ? 0.58 : 0.16
        let strokeAlpha = isFeedbackActive ? 0.78 : 0.32
        NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: fillAlpha).setFill()
        assignPath.fill()
        NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: strokeAlpha).setStroke()
        assignPath.lineWidth = 1
        assignPath.stroke()

        drawTrackClock(in: assignRect, active: isFeedbackActive)
    }

    private func rowFillColor(for task: TrackedTask) -> NSColor {
        if let pendingTimeTransfer {
            if task.id == pendingTimeTransfer.anchorID {
                switch pendingTimeTransfer.direction {
                case .fromAnchor:
                    return NSColor.systemRed.withAlphaComponent(0.12)
                case .toAnchor:
                    return NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.13)
                }
            }

            switch pendingTimeTransfer.direction {
            case .fromAnchor:
                return NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.13)
            case .toAnchor:
                return NSColor.systemRed.withAlphaComponent(0.12)
            }
        }

        return NSColor(calibratedWhite: 1, alpha: task.isCompleted ? 0.045 : 0.075)
    }

    private func drawSubtasks(for task: TrackedTask, below rowRect: NSRect) {
        guard let subtasks = task.subtasks, !subtasks.isEmpty else { return }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .regular),
            .foregroundColor: task.isCompleted ? NSColor.tertiaryLabelColor : NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]

        for (index, subtask) in subtasks.enumerated() {
            let y = rowRect.minY - 17 - CGFloat(index) * 17
            let rect = NSRect(x: rowRect.minX + 32, y: y, width: rowRect.width - 44, height: 14)
            "+ \(subtask.title)".draw(in: rect, withAttributes: attributes)
        }
    }

    private func drawLinks(for task: TrackedTask, below rowRect: NSRect) {
        let links = [
            task.githubLink.map { "GitHub: \($0.title)" },
            task.jiraLink.map { "Jira: \($0.title)" }
        ].compactMap { $0 }
        guard !links.isEmpty else { return }

        let subtaskCount = task.subtasks?.count ?? 0
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .regular),
            .foregroundColor: task.isCompleted ? NSColor.tertiaryLabelColor : NSColor.linkColor,
            .paragraphStyle: paragraph
        ]

        for (index, link) in links.enumerated() {
            let y = rowRect.minY - 17 - CGFloat(subtaskCount + index) * 17
            let rect = NSRect(x: rowRect.minX + 32, y: y, width: rowRect.width - 44, height: 14)
            link.draw(in: rect, withAttributes: attributes)
        }
    }

    private func layoutSubtaskFieldIfNeeded(for task: TrackedTask, below rowRect: NSRect) {
        guard addingSubtaskTaskID == task.id else { return }

        let subtaskCount = task.subtasks?.count ?? 0
        let fieldTop = rowRect.minY - CGFloat(subtaskCount) * 17 - 4
        newSubtaskField.frame = NSRect(
            x: rowRect.minX + 31,
            y: fieldTop - 22,
            width: rowRect.width - 43,
            height: 22
        )
    }

    private func layoutLinkFieldIfNeeded(for task: TrackedTask, below rowRect: NSRect) {
        guard addingLinkTaskID == task.id else { return }

        let detailCount = (task.subtasks?.count ?? 0) + linkCount(for: task)
        let fieldTop = rowRect.minY - CGFloat(detailCount) * 17 - 4
        newLinkField.frame = NSRect(
            x: rowRect.minX + 31,
            y: fieldTop - 22,
            width: rowRect.width - 43,
            height: 22
        )
    }

    private func layoutTimeFieldIfNeeded(for task: TrackedTask, in timeRect: NSRect) {
        guard editingTimeTaskID == task.id else { return }

        editTimeField.frame = timeRect.insetBy(dx: -5, dy: -4)
    }

    private func drawAddSubtaskButton(in rect: NSRect, active: Bool) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        (active
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.46)
            : NSColor(calibratedWhite: 1, alpha: 0.10)
        ).setFill()
        path.fill()
        (active
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.75)
            : NSColor(calibratedWhite: 1, alpha: 0.24)
        ).setStroke()
        path.lineWidth = 1
        path.stroke()

        (active ? NSColor.white : NSColor.secondaryLabelColor).setStroke()
        let plus = NSBezierPath()
        plus.move(to: NSPoint(x: rect.midX - 4, y: rect.midY))
        plus.line(to: NSPoint(x: rect.midX + 4, y: rect.midY))
        plus.move(to: NSPoint(x: rect.midX, y: rect.midY - 4))
        plus.line(to: NSPoint(x: rect.midX, y: rect.midY + 4))
        plus.lineWidth = 1.2
        plus.lineCapStyle = .round
        plus.stroke()
    }

    private func drawAddLinkButton(in rect: NSRect, active: Bool) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        (active
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.46)
            : NSColor(calibratedWhite: 1, alpha: 0.10)
        ).setFill()
        path.fill()
        (active
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 0.75)
            : NSColor(calibratedWhite: 1, alpha: 0.24)
        ).setStroke()
        path.lineWidth = 1
        path.stroke()

        (active ? NSColor.white : NSColor.secondaryLabelColor).setStroke()
        let chain = NSBezierPath()
        chain.move(to: NSPoint(x: rect.minX + 5, y: rect.midY - 1))
        chain.curve(
            to: NSPoint(x: rect.midX, y: rect.midY + 2),
            controlPoint1: NSPoint(x: rect.minX + 5, y: rect.midY + 3),
            controlPoint2: NSPoint(x: rect.midX - 2, y: rect.midY + 4)
        )
        chain.move(to: NSPoint(x: rect.midX, y: rect.midY - 2))
        chain.curve(
            to: NSPoint(x: rect.maxX - 5, y: rect.midY + 1),
            controlPoint1: NSPoint(x: rect.midX + 2, y: rect.midY - 4),
            controlPoint2: NSPoint(x: rect.maxX - 5, y: rect.midY - 3)
        )
        chain.lineWidth = 1.4
        chain.lineCapStyle = .round
        chain.stroke()
    }

    private func drawRemoveButton(in rect: NSRect, active: Bool) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7)
        (active
            ? NSColor.systemRed.withAlphaComponent(0.48)
            : NSColor(calibratedWhite: 1, alpha: 0.08)
        ).setFill()
        path.fill()
        (active
            ? NSColor.systemRed.withAlphaComponent(0.74)
            : NSColor(calibratedWhite: 1, alpha: 0.20)
        ).setStroke()
        path.lineWidth = 1
        path.stroke()

        (active ? NSColor.white : NSColor.secondaryLabelColor).setStroke()
        let minus = NSBezierPath()
        minus.move(to: NSPoint(x: rect.minX + 5, y: rect.midY))
        minus.line(to: NSPoint(x: rect.maxX - 5, y: rect.midY))
        minus.lineWidth = 1.35
        minus.lineCapStyle = .round
        minus.stroke()
    }

    private func rowHeight(for task: TrackedTask) -> CGFloat {
        let subtaskHeight = CGFloat(task.subtasks?.count ?? 0) * 17
        let linkHeight = CGFloat(linkCount(for: task)) * 17
        let inputHeight: CGFloat = addingSubtaskTaskID == task.id ? 28 : 0
        let linkInputHeight: CGFloat = addingLinkTaskID == task.id ? 28 : 0
        return 28 + subtaskHeight + linkHeight + inputHeight + linkInputHeight
    }

    private func linkCount(for task: TrackedTask) -> Int {
        (task.githubLink == nil ? 0 : 1) + (task.jiraLink == nil ? 0 : 1)
    }

    private func showTrackedFeedback(for id: UUID) {
        trackedFeedbackTaskID = id
        needsDisplay = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            guard self?.trackedFeedbackTaskID == id else { return }
            self?.trackedFeedbackTaskID = nil
            self?.needsDisplay = true
        }
    }

    private func showButtonFeedback(_ feedback: ButtonFeedback) {
        buttonFeedback = feedback
        needsDisplay = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            guard self?.buttonFeedback == feedback else { return }
            self?.buttonFeedback = nil
            self?.needsDisplay = true
        }
    }

    @objc private func addTaskFromField() {
        let title = newTaskField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        onAddTask?(title)
        newTaskField.stringValue = ""
    }

    private func beginRenaming(task: TrackedTask, in titleRect: NSRect) {
        newSubtaskField.isHidden = true
        newLinkField.isHidden = true
        editTimeField.isHidden = true
        addingSubtaskTaskID = nil
        addingLinkTaskID = nil
        editingTimeTaskID = nil
        editingTaskID = task.id
        editTaskField.stringValue = task.title
        editTaskField.frame = titleRect.insetBy(dx: -3, dy: -3)
        editTaskField.isHidden = false
        window?.makeFirstResponder(editTaskField)
        editTaskField.currentEditor()?.selectAll(nil)
    }

    @objc private func commitRename() {
        guard let editingTaskID else { return }

        let title = editTaskField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        editTaskField.isHidden = true
        self.editingTaskID = nil

        guard !title.isEmpty else { return }
        onRenameTask?(editingTaskID, title)
    }

    private func beginAddingSubtask(to task: TrackedTask) {
        editTaskField.isHidden = true
        newLinkField.isHidden = true
        editTimeField.isHidden = true
        editingTaskID = nil
        addingLinkTaskID = nil
        editingTimeTaskID = nil
        addingSubtaskTaskID = task.id
        update(tasks: tasks)
        newSubtaskField.stringValue = ""
        layoutSubtaskFieldForCurrentTask()
        newSubtaskField.isHidden = false
        window?.makeFirstResponder(newSubtaskField)
    }

    private func layoutSubtaskFieldForCurrentTask() {
        guard let addingSubtaskTaskID else { return }

        var rowTop = bounds.maxY - 64
        for task in tasks {
            let rowRect = NSRect(x: 18, y: rowTop - 22, width: bounds.width - 36, height: 24)
            if task.id == addingSubtaskTaskID {
                layoutSubtaskFieldIfNeeded(for: task, below: rowRect)
                return
            }
            rowTop -= rowHeight(for: task)
        }
    }

    private func beginAddingLink(to task: TrackedTask) {
        editTaskField.isHidden = true
        newSubtaskField.isHidden = true
        editTimeField.isHidden = true
        editingTaskID = nil
        addingSubtaskTaskID = nil
        editingTimeTaskID = nil
        addingLinkTaskID = task.id
        update(tasks: tasks)
        newLinkField.stringValue = ""
        newLinkField.placeholderString = clipboardURLString() == nil
            ? "Link title | URL"
            : "Link title (uses clipboard URL)"
        layoutLinkFieldForCurrentTask()
        newLinkField.isHidden = false
        window?.makeFirstResponder(newLinkField)
    }

    private func layoutLinkFieldForCurrentTask() {
        guard let addingLinkTaskID else { return }

        var rowTop = bounds.maxY - 64
        for task in tasks {
            let rowRect = NSRect(x: 18, y: rowTop - 22, width: bounds.width - 36, height: 24)
            if task.id == addingLinkTaskID {
                layoutLinkFieldIfNeeded(for: task, below: rowRect)
                return
            }
            rowTop -= rowHeight(for: task)
        }
    }

    private func beginEditingTime(for task: TrackedTask, in timeRect: NSRect) {
        editTaskField.isHidden = true
        newSubtaskField.isHidden = true
        newLinkField.isHidden = true
        editingTaskID = nil
        addingSubtaskTaskID = nil
        addingLinkTaskID = nil
        editingTimeTaskID = task.id
        editTimeField.stringValue = editableTaskTime(task.allottedSeconds)
        editTimeField.frame = timeRect.insetBy(dx: -5, dy: -4)
        editTimeField.isHidden = false
        window?.makeFirstResponder(editTimeField)
        editTimeField.currentEditor()?.selectAll(nil)
    }

    private func layoutTimeFieldForCurrentTask() {
        guard let editingTimeTaskID else { return }

        var rowTop = bounds.maxY - 64
        for task in tasks {
            let rowRect = NSRect(x: 18, y: rowTop - 22, width: bounds.width - 36, height: 24)
            if task.id == editingTimeTaskID {
                let timeRect = NSRect(x: rowRect.maxX - 72, y: rowRect.midY - 7, width: 36, height: 16)
                layoutTimeFieldIfNeeded(for: task, in: timeRect)
                return
            }
            rowTop -= rowHeight(for: task)
        }
    }

    @objc private func commitTimeEdit() {
        guard let editingTimeTaskID else { return }

        let value = editTimeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        editTimeField.isHidden = true
        self.editingTimeTaskID = nil
        needsDisplay = true

        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let seconds = parseTaskDuration(value) else { return }
        if trimmedValue.hasPrefix("-") {
            pendingTimeTransfer = PendingTimeTransfer(
                anchorID: editingTimeTaskID,
                seconds: seconds,
                direction: .fromAnchor
            )
            needsDisplay = true
        } else if trimmedValue.hasPrefix("+") {
            pendingTimeTransfer = PendingTimeTransfer(
                anchorID: editingTimeTaskID,
                seconds: seconds,
                direction: .toAnchor
            )
            needsDisplay = true
        } else {
            pendingTimeTransfer = nil
            onUpdateTaskTime?(editingTimeTaskID, seconds)
        }
    }

    @objc private func commitSubtask() {
        guard let addingSubtaskTaskID else { return }

        let title = newSubtaskField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        newSubtaskField.isHidden = true
        self.addingSubtaskTaskID = nil
        needsDisplay = true

        guard !title.isEmpty else { return }
        onAddSubtask?(addingSubtaskTaskID, title)
    }

    @objc private func commitLink() {
        guard let addingLinkTaskID else { return }

        let value = newLinkField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        newLinkField.isHidden = true
        self.addingLinkTaskID = nil
        needsDisplay = true

        guard let linkParts = parseLinkInput(value) else { return }
        onAddTaskLink?(addingLinkTaskID, linkParts.title, linkParts.url)
    }

    private func parseLinkInput(_ value: String) -> (title: String, url: String)? {
        let separators = [" | ", "|", ", ", ","]
        for separator in separators {
            let parts = value.components(separatedBy: separator)
            if parts.count >= 2 {
                let title = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let url = parts.dropFirst().joined(separator: separator).trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty, !url.isEmpty {
                    return (title, url)
                }
            }
        }

        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty, let clipboardURL = clipboardURLString() {
            return (title, clipboardURL)
        }

        return nil
    }

    private func clipboardURLString() -> String? {
        guard let rawValue = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawValue.isEmpty
        else {
            return nil
        }

        let firstLine = rawValue
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? rawValue

        guard firstLine.localizedCaseInsensitiveContains("http://") ||
              firstLine.localizedCaseInsensitiveContains("https://")
        else {
            return nil
        }

        return firstLine
    }

    private func editableTaskTime(_ seconds: TimeInterval) -> String {
        String(max(0, Int((seconds / 60).rounded(.down))))
    }

    private func parseTaskDuration(_ value: String) -> TimeInterval? {
        let normalized = value
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
        guard !normalized.isEmpty else { return nil }

        if normalized.contains(":") {
            let parts = normalized.split(separator: ":")
            guard parts.count == 2,
                  let hours = Double(parts[0]),
                  let minutes = Double(parts[1])
            else {
                return nil
            }

            return max(0, (hours * 60 + minutes) * 60)
        }

        if normalized.contains("h") {
            let parts = normalized.split(separator: "h", omittingEmptySubsequences: false)
            guard let hours = Double(parts.first ?? "") else { return nil }
            let minuteText = parts.count > 1
                ? parts[1].replacingOccurrences(of: "m", with: "")
                : ""
            let minutes = minuteText.isEmpty ? 0 : (Double(minuteText) ?? .nan)
            guard minutes.isFinite else { return nil }
            return max(0, (hours * 60 + minutes) * 60)
        }

        let minuteText = normalized.replacingOccurrences(of: "m", with: "")
        guard let minutes = Double(minuteText) else { return nil }
        return max(0, minutes * 60)
    }

    private func drawCheckbox(in rect: NSRect, checked: Bool, active: Bool = false) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        if checked || active {
            NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 1).setFill()
        } else {
            NSColor.controlBackgroundColor.setFill()
        }
        path.fill()
        if checked || active {
            NSColor(calibratedWhite: 1, alpha: 0.54).setStroke()
        } else {
            NSColor.labelColor.withAlphaComponent(0.62).setStroke()
        }
        path.lineWidth = checked || active ? 1.2 : 1.5
        path.stroke()

        guard checked else { return }
        NSColor.white.setStroke()
        let check = NSBezierPath()
        check.move(to: NSPoint(x: rect.minX + 3, y: rect.midY))
        check.line(to: NSPoint(x: rect.midX - 1, y: rect.minY + 3))
        check.line(to: NSPoint(x: rect.maxX - 2.5, y: rect.maxY - 3))
        check.lineWidth = 1.5
        check.lineCapStyle = .round
        check.lineJoinStyle = .round
        check.stroke()
    }

    private func drawTrackClock(in rect: NSRect, active: Bool) {
        let color = active ? NSColor.white : NSColor.labelColor
        color.setStroke()
        color.setFill()

        let faceRect = NSRect(x: rect.midX - 5.5, y: rect.midY - 5.5, width: 11, height: 11)
        let face = NSBezierPath(ovalIn: faceRect)
        face.lineWidth = 1.3
        face.stroke()

        let hands = NSBezierPath()
        hands.move(to: NSPoint(x: faceRect.midX, y: faceRect.midY))
        hands.line(to: NSPoint(x: faceRect.midX, y: faceRect.maxY - 2.2))
        hands.move(to: NSPoint(x: faceRect.midX, y: faceRect.midY))
        hands.line(to: NSPoint(x: faceRect.maxX - 2.4, y: faceRect.midY - 1.4))
        hands.lineWidth = 1.2
        hands.lineCapStyle = .round
        hands.stroke()

        let crownRect = NSRect(x: faceRect.midX - 1.6, y: faceRect.maxY + 0.4, width: 3.2, height: 1.8)
        NSBezierPath(roundedRect: crownRect, xRadius: 0.8, yRadius: 0.8).fill()
    }

    private func formatTaskTime(_ seconds: TimeInterval) -> String {
        if seconds > 0, seconds < 60 {
            return "\(max(1, Int(seconds.rounded(.down))))s"
        }

        let minutes = max(0, Int((seconds / 60).rounded(.down)))
        if minutes < 60 {
            return "\(minutes)m"
        }

        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours)h" : "\(hours)h\(remainder)"
    }
}

final class TransportButton: NSButton {
    private var symbolName: String

    var fillColor = NSColor.controlBackgroundColor {
        didSet { needsDisplay = true }
    }
    var iconColor = NSColor.labelColor {
        didSet { needsDisplay = true }
    }

    init(symbolName: String, accessibilityLabel: String, size: CGFloat) {
        self.symbolName = symbolName
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        title = ""
        isBordered = false
        bezelStyle = .regularSquare
        setButtonType(.momentaryChange)
        toolTip = accessibilityLabel
        setAccessibilityLabel(accessibilityLabel)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func setSymbolName(_ symbolName: String, accessibilityLabel: String) {
        self.symbolName = symbolName
        toolTip = accessibilityLabel
        setAccessibilityLabel(accessibilityLabel)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let buttonBounds = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(ovalIn: buttonBounds)

        if isEnabled {
            fillColor.setFill()
        } else {
            NSColor.controlBackgroundColor.withAlphaComponent(0.38).setFill()
        }
        path.fill()

        NSColor(calibratedWhite: 1, alpha: isEnabled ? 0.42 : 0.16).setStroke()
        path.lineWidth = 1
        path.stroke()

        let tint = isEnabled ? iconColor : NSColor.disabledControlTextColor
        drawIcon(named: symbolName, color: tint)
    }

    private func drawIcon(named name: String, color: NSColor) {
        color.setFill()
        color.setStroke()

        switch name {
        case "pause.fill":
            drawPauseIcon()
        case "arrow.counterclockwise":
            drawSystemSymbol(named: name, color: color)
        case "forward.end.fill":
            drawSkipIcon()
        default:
            drawPlayIcon()
        }
    }

    private func drawPlayIcon() {
        let size = min(bounds.width, bounds.height) * 0.38
        let rect = NSRect(
            x: bounds.midX - size * 0.34,
            y: bounds.midY - size / 2,
            width: size,
            height: size
        )
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: rect.minY))
        path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        path.line(to: NSPoint(x: rect.maxX, y: rect.midY))
        path.close()
        path.fill()
    }

    private func drawPauseIcon() {
        let height = min(bounds.width, bounds.height) * 0.38
        let width = height * 0.28
        let gap = width * 0.75
        let y = bounds.midY - height / 2
        NSBezierPath(roundedRect: NSRect(x: bounds.midX - gap / 2 - width, y: y, width: width, height: height), xRadius: 1.4, yRadius: 1.4).fill()
        NSBezierPath(roundedRect: NSRect(x: bounds.midX + gap / 2, y: y, width: width, height: height), xRadius: 1.4, yRadius: 1.4).fill()
    }

    private func drawSkipIcon() {
        let height = min(bounds.width, bounds.height) * 0.34
        let triangleWidth = height * 0.72
        let y = bounds.midY - height / 2
        let triangleRect = NSRect(x: bounds.midX - triangleWidth * 0.62, y: y, width: triangleWidth, height: height)
        let triangle = NSBezierPath()
        triangle.move(to: NSPoint(x: triangleRect.minX, y: triangleRect.minY))
        triangle.line(to: NSPoint(x: triangleRect.minX, y: triangleRect.maxY))
        triangle.line(to: NSPoint(x: triangleRect.maxX, y: triangleRect.midY))
        triangle.close()
        triangle.fill()

        let barWidth: CGFloat = 2.4
        NSBezierPath(
            roundedRect: NSRect(x: triangleRect.maxX + 2, y: y, width: barWidth, height: height),
            xRadius: 1.1,
            yRadius: 1.1
        ).fill()
    }

    private func drawSystemSymbol(named name: String, color: NSColor) {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
        let imageSize = min(bounds.width, bounds.height) * 0.46
        let imageRect = NSRect(
            x: bounds.midX - imageSize / 2,
            y: bounds.midY - imageSize / 2,
            width: imageSize,
            height: imageSize
        )

        NSGraphicsContext.current?.saveGraphicsState()
        color.set()
        symbol.isTemplate = true
        symbol.draw(in: imageRect, from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.current?.restoreGraphicsState()
    }
}

final class TimerControlsView: NSView {
    var onToggleTimer: (() -> Void)?
    var onReset: (() -> Void)?
    var onSkipBreak: (() -> Void)?

    private let resetButton = TransportButton(symbolName: "arrow.counterclockwise", accessibilityLabel: "Reset Focus", size: 30)
    private let primaryButton = TransportButton(symbolName: "play.fill", accessibilityLabel: "Start", size: 42)
    private let skipButton = TransportButton(symbolName: "forward.end.fill", accessibilityLabel: "Skip Break", size: 30)

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 58))

        [resetButton, primaryButton, skipButton].forEach {
            addSubview($0)
            $0.target = self
        }

        resetButton.action = #selector(resetPressed)
        primaryButton.action = #selector(primaryPressed)
        skipButton.action = #selector(skipPressed)

        resetButton.fillColor = NSColor(calibratedWhite: 1, alpha: 0.10)
        resetButton.iconColor = .secondaryLabelColor
        skipButton.fillColor = NSColor(calibratedWhite: 1, alpha: 0.10)
        skipButton.iconColor = .secondaryLabelColor
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()

        let centerY = bounds.midY
        primaryButton.frame = NSRect(x: bounds.midX - 21, y: centerY - 21, width: 42, height: 42)
        resetButton.frame = NSRect(x: primaryButton.frame.minX - 42, y: centerY - 15, width: 30, height: 30)
        skipButton.frame = NSRect(x: primaryButton.frame.maxX + 12, y: centerY - 15, width: 30, height: 30)
    }

    func update(actionTitle: String, phase: PomodoroPhase, canSkipBreak: Bool) {
        let isPause = actionTitle == "Pause"
        primaryButton.setSymbolName(isPause ? "pause.fill" : "play.fill", accessibilityLabel: actionTitle)

        let palette = PillPalette(phase: phase)
        primaryButton.fillColor = isPause ? palette.fill : NSColor(calibratedWhite: 1, alpha: 0.16)
        primaryButton.iconColor = isPause ? NSColor(calibratedWhite: 0.98, alpha: 1) : NSColor.labelColor

        skipButton.isEnabled = canSkipBreak
        skipButton.alphaValue = canSkipBreak ? 1 : 0.32
        resetButton.needsDisplay = true
        primaryButton.needsDisplay = true
        skipButton.needsDisplay = true
    }

    @objc private func primaryPressed() {
        onToggleTimer?()
    }

    @objc private func resetPressed() {
        onReset?()
    }

    @objc private func skipPressed() {
        onSkipBreak?()
    }
}

final class IPhoneToggleView: NSControl {
    var isOn = false {
        didSet { needsDisplay = true }
    }
    var title = "No Break, No Gain" {
        didSet { needsDisplay = true }
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: MenuMetrics.width, height: 38))
        toolTip = title
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let titleRect = NSRect(x: 26, y: 11, width: bounds.width - 96, height: 16)
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.labelColor
        ]
        title.draw(in: titleRect, withAttributes: titleAttributes)

        let switchRect = NSRect(x: bounds.maxX - 58, y: 8, width: 36, height: 22)
        let switchPath = NSBezierPath(roundedRect: switchRect, xRadius: 11, yRadius: 11)
        let switchColor = isOn
            ? NSColor(calibratedRed: 0.20, green: 0.84, blue: 0.29, alpha: 1)
            : NSColor(calibratedWhite: 1, alpha: 0.18)
        switchColor.setFill()
        switchPath.fill()

        NSColor(calibratedWhite: 1, alpha: isOn ? 0.36 : 0.24).setStroke()
        switchPath.lineWidth = 1
        switchPath.stroke()

        let knobDiameter: CGFloat = 18
        let knobX = isOn ? switchRect.maxX - knobDiameter - 2 : switchRect.minX + 2
        let knobRect = NSRect(x: knobX, y: switchRect.midY - knobDiameter / 2, width: knobDiameter, height: knobDiameter)
        NSColor.white.setFill()
        NSBezierPath(ovalIn: knobRect).fill()

        NSColor(calibratedWhite: 0, alpha: 0.10).setStroke()
        NSBezierPath(ovalIn: knobRect).stroke()
    }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let dailyGoalMinutes = 370
    private let focusCyclesPerSet = 4
    private let idleAutoPauseThreshold: TimeInterval = 5 * 60
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusPillView = StatusPillView()
    private let clock = PomodoroClock()
    private let stateStore = LocalStateStore()
    private let notificationPresenter = NotificationPresenter()
    private let menu = NSMenu()
    private let timerItem = NSMenuItem()
    private let timerHeaderView = TimerHeaderView()
    private let focusCycleItem = NSMenuItem()
    private let focusCycleView = FocusCycleView()
    private let nextWinItem = NSMenuItem()
    private let nextWinView = NextWinView()
    private let endShiftETAItem = NSMenuItem()
    private let endShiftETAView = EndShiftETAView()
    private let dailyGoalItem = NSMenuItem()
    private let dailyGoalView = DailyGoalView()
    private let taskListItem = NSMenuItem()
    private let taskListView = TaskListView()
    private let controlsItem = NSMenuItem()
    private let controlsView = TimerControlsView()
    private let noBreakNoGainItem = NSMenuItem()
    private let noBreakNoGainView = IPhoneToggleView()
    private var ticker: Timer?
    private var editKeyMonitor: Any?
    private var currentFocusStartedAt: Date?
    private var completedSessions: [CompletedFocusSession] = []
    private var focusCyclesInSet = 0
    private var focusCycleDay = Calendar.current.startOfDay(for: Date())
    private var noBreakNoGain = false
    private var idleAutoPauseArmedAt: Date?
    private var idleAutoPauseCandidateAt: Date?
    private var isIdleAutoPauseAlertVisible = false
    private var tasks: [TrackedTask] = []
    private var taskAllocationAnchorAt = Calendar.current.startOfDay(for: Date())
    private var dailyStateDay = Calendar.current.startOfDay(for: Date())
    private var focusRunIntervals: [FocusRunInterval] = []
    private var currentFocusRunStartedAt: Date?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        UNUserNotificationCenter.current().delegate = notificationPresenter
        NSUserNotificationCenter.default.delegate = notificationPresenter
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            if let error {
                NSLog("Flowy notification authorization failed: \(error.localizedDescription)")
            } else if !granted {
                NSLog("Flowy notifications were not authorized.")
            }
        }

        configureStatusItem()
        configureMainMenu()
        configureEditKeyMonitor()
        configureMenu()
        restoreState()
        startTicker()
        render()
    }

    func applicationWillTerminate(_ notification: Notification) {
        persistState()
        ticker?.invalidate()
        if let editKeyMonitor {
            NSEvent.removeMonitor(editKeyMonitor)
        }
    }

    private func configureStatusItem() {
        statusItem.length = StatusPillRenderer.size.width
        statusPillView.statusItem = statusItem
        statusPillView.menu = menu
        statusPillView.toolTip = "Flowy Pomodoro"
        statusItem.view = statusPillView
    }

    private func configureMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit Flowy", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func configureEditKeyMonitor() {
        editKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command,
                  let key = event.charactersIgnoringModifiers?.lowercased(),
                  let editor = NSApp.keyWindow?.firstResponder as? NSTextView
            else {
                return event
            }

            switch key {
            case "v":
                editor.paste(nil)
            case "c":
                editor.copy(nil)
            case "x":
                editor.cut(nil)
            case "a":
                editor.selectAll(nil)
            default:
                return event
            }

            return nil
        }
    }

    private func configureMenu() {
        menu.autoenablesItems = false
        timerItem.view = timerHeaderView
        timerItem.isEnabled = false
        menu.addItem(timerItem)

        focusCycleItem.view = focusCycleView
        focusCycleItem.isEnabled = false
        menu.addItem(focusCycleItem)

        nextWinItem.view = nextWinView
        nextWinItem.isEnabled = false
        menu.addItem(nextWinItem)

        endShiftETAItem.view = endShiftETAView
        endShiftETAItem.isEnabled = false
        menu.addItem(endShiftETAItem)

        dailyGoalItem.view = dailyGoalView
        dailyGoalItem.isEnabled = false
        menu.addItem(dailyGoalItem)

        taskListView.onAddTask = { [weak self] title in
            self?.addTask(title: title)
        }
        taskListView.onRenameTask = { [weak self] id, title in
            self?.renameTask(id: id, title: title)
        }
        taskListView.onAddSubtask = { [weak self] id, title in
            self?.addSubtask(to: id, title: title)
        }
        taskListView.onAddTaskLink = { [weak self] id, title, url in
            self?.addTaskLink(to: id, title: title, url: url)
        }
        taskListView.onCompleteTask = { [weak self] id in
            self?.completeTask(id: id)
        }
        taskListView.onAssignTask = { [weak self] id in
            self?.assignTime(to: id)
        }
        taskListView.onRemoveTask = { [weak self] id in
            self?.removeTask(id: id)
        }
        taskListView.onUpdateTaskTime = { [weak self] id, seconds in
            self?.updateTaskTime(id: id, seconds: seconds)
        }
        taskListView.onTransferTaskTime = { [weak self] sourceID, targetID, seconds in
            self?.transferTaskTime(from: sourceID, to: targetID, seconds: seconds)
        }
        taskListView.onExportTasks = { [weak self] in
            self?.exportDailyTasks()
        }
        taskListView.onCopyTasks = { [weak self] in
            self?.copyTaskLinesToClipboard()
        }
        taskListItem.view = taskListView
        taskListItem.isEnabled = true
        menu.addItem(taskListItem)

        menu.addItem(.separator())

        controlsView.onToggleTimer = { [weak self] in
            self?.toggleTimer()
        }
        controlsView.onReset = { [weak self] in
            self?.resetFocus()
        }
        controlsView.onSkipBreak = { [weak self] in
            self?.skipBreak()
        }
        controlsItem.view = controlsView
        controlsItem.isEnabled = true
        menu.addItem(controlsItem)

        noBreakNoGainView.target = self
        noBreakNoGainView.action = #selector(toggleNoBreakNoGain)
        noBreakNoGainItem.view = noBreakNoGainView
        noBreakNoGainItem.isEnabled = true
        menu.addItem(noBreakNoGainItem)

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
        resetDailyStateIfNeeded()
        resetFocusCycleSetIfNeeded()
        resetTaskAllocationAnchorIfNeeded()

        if let completion = clock.refresh() {
            handle(completion)
        } else {
            pauseTimerIfUserIsIdle()
        }
        render()
        persistState()
    }

    private func render() {
        let time = PomodoroClock.format(clock.remaining)
        statusPillView.text = time
        statusPillView.progress = clock.progress
        statusPillView.phase = clock.phase
        statusPillView.isRunning = clock.isRunning
        statusPillView.setAccessibilityLabel(clock.displayText)
        statusPillView.needsDisplay = true

        timerHeaderView.time = time
        timerHeaderView.progress = clock.progress
        timerHeaderView.phase = clock.phase
        timerHeaderView.isRunning = clock.isRunning
        timerHeaderView.needsDisplay = true

        focusCycleView.completedCycles = focusCyclesInSet
        focusCycleView.totalCycles = focusCyclesPerSet
        focusCycleView.needsDisplay = true

        nextWinView.detail = nextWinText()
        nextWinView.needsDisplay = true

        endShiftETAView.text = endShiftETAText()
        endShiftETAView.needsDisplay = true

        dailyGoalView.completedMinutes = todayProductiveMinutes()
        dailyGoalView.goalMinutes = dailyGoalMinutes
        dailyGoalView.focusMinutes = Int(clock.configuration.focusDuration / 60)
        dailyGoalView.needsDisplay = true

        taskListView.update(tasks: tasks)

        controlsView.update(
            actionTitle: timerActionTitle(),
            phase: clock.phase,
            canSkipBreak: !noBreakNoGain && clock.phase == .shortBreak
        )
        noBreakNoGainView.isOn = noBreakNoGain
    }

    private func notify(_ completion: PomodoroCompletion) {
        NotificationDelivery.notify(completion)
    }

    private func addTask(title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        tasks.append(TrackedTask(title: title))
        render()
        persistState()
    }

    private func renameTask(id: UUID, title: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }

        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        tasks[index].title = title
        render()
        persistState()
    }

    private func addSubtask(to id: UUID, title: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }

        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }

        var subtasks = tasks[index].subtasks ?? []
        subtasks.append(TaskSubtask(title: title))
        tasks[index].subtasks = subtasks
        render()
        persistState()
    }

    private func addTaskLink(to id: UUID, title: String, url: String) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }

        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !url.isEmpty else { return }

        let link = TaskLink(title: title, url: url)
        if isGitHubURL(url) {
            tasks[index].githubLink = link
        } else {
            tasks[index].jiraLink = link
        }

        render()
        persistState()
    }

    private func removeTask(id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }

        tasks.remove(at: index)
        render()
        persistState()
    }

    private func updateTaskTime(id: UUID, seconds: TimeInterval) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }

        setTaskTime(at: index, seconds: seconds, on: Date())

        render()
        persistState()
    }

    private func transferTaskTime(from sourceID: UUID, to targetID: UUID, seconds: TimeInterval) {
        guard sourceID != targetID,
              let sourceIndex = tasks.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = tasks.firstIndex(where: { $0.id == targetID })
        else {
            return
        }

        let now = Date()
        let sourceSeconds = dailyTaskSeconds(tasks[sourceIndex], on: now)
        let targetSeconds = dailyTaskSeconds(tasks[targetIndex], on: now)
        let movedSeconds = min(max(0, seconds), sourceSeconds)
        guard movedSeconds > 0 else { return }

        setTaskTime(at: sourceIndex, seconds: sourceSeconds - movedSeconds, on: now)
        setTaskTime(at: targetIndex, seconds: targetSeconds + movedSeconds, on: now)
        render()
        persistState()
    }

    private func setTaskTime(at index: Int, seconds: TimeInterval, on date: Date) {
        let correctedSeconds = max(0, seconds)
        let calendar = Calendar.current
        var allocations = (tasks[index].allocations ?? [])
            .filter { !calendar.isDate($0.endedAt, inSameDayAs: date) }
        if correctedSeconds > 0 {
            allocations.append(TaskTimeAllocation(endedAt: date, duration: correctedSeconds))
        }

        tasks[index].allocations = allocations
        tasks[index].allottedSeconds = allocations.reduce(0) { $0 + $1.duration }
        if allocations.isEmpty {
            tasks[index].allocations = []
        }
    }

    private func isGitHubURL(_ url: String) -> Bool {
        url.localizedCaseInsensitiveContains("github.com")
    }

    private func completeTask(id: UUID) {
        if let index = tasks.firstIndex(where: { $0.id == id }), tasks[index].isCompleted {
            tasks[index].completedAt = nil
            render()
            persistState()
            return
        }

        allocateTime(to: id, shouldComplete: true)
    }

    private func assignTime(to id: UUID) {
        allocateTime(to: id, shouldComplete: false)
    }

    private func exportDailyTasks() {
        let now = Date()
        let savePanel = NSSavePanel()
        savePanel.title = "Export Daily Task Tracking"
        savePanel.nameFieldStringValue = exportFilename(for: now)
        if let xlsxType = UTType(filenameExtension: "xlsx") {
            savePanel.allowedContentTypes = [xlsxType]
        }
        savePanel.canCreateDirectories = true

        NSApp.activate(ignoringOtherApps: true)
        guard savePanel.runModal() == .OK, let url = savePanel.url else { return }

        do {
            try TaskXLSXExporter.export(rows: dailyTaskExportRows(for: now), to: url)
        } catch {
            let alert = NSAlert(error: error)
            alert.messageText = "Could not export XLSX"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    private func copyTaskLinesToClipboard() {
        let now = Date()
        let text = taskClipboardText(for: now)
        let html = taskClipboardHTML(for: now)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setString(html, forType: .html)
    }

    private func allocateTime(to id: UUID, shouldComplete: Bool) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }

        let now = Date()
        resetTaskAllocationAnchorIfNeeded(now: now)
        let allottedSeconds = productiveSeconds(from: taskAllocationAnchorAt, to: now)
        if allottedSeconds > 0 {
            tasks[index].allottedSeconds += allottedSeconds
            var allocations = tasks[index].allocations ?? []
            allocations.append(TaskTimeAllocation(endedAt: now, duration: allottedSeconds))
            tasks[index].allocations = allocations
        }

        if shouldComplete {
            tasks[index].completedAt = now
        }

        taskAllocationAnchorAt = now
        render()
        persistState()
    }

    private func dailyTaskExportRows(for date: Date) -> [TaskExportRow] {
        dailyTaskExportRows(for: date, tasks: tasks)
    }

    private func dailyTaskExportRows(for date: Date, tasks: [TrackedTask]) -> [TaskExportRow] {
        tasks.map { task in
            TaskExportRow(
                date: date,
                name: "Arthur",
                task: exportTitle(for: task),
                status: task.isCompleted ? "done" : "wip",
                customer: "",
                githubLink: task.githubLink,
                jiraLink: task.jiraLink,
                withGermain: "",
                withCustomer: "",
                durationMinutes: Int((dailyTaskSeconds(task, on: date) / 60).rounded(.down))
            )
        }
    }

    private func dailyTaskSeconds(_ task: TrackedTask, on date: Date) -> TimeInterval {
        let calendar = Calendar.current
        if let allocations = task.allocations, !allocations.isEmpty {
            return allocations
                .filter { calendar.isDate($0.endedAt, inSameDayAs: date) }
                .reduce(0) { $0 + $1.duration }
        }

        return task.allottedSeconds
    }

    private func exportTitle(for task: TrackedTask) -> String {
        guard let subtasks = task.subtasks, !subtasks.isEmpty else {
            return task.title
        }

        let subtaskLines = subtasks.map { "+ \($0.title)" }
        return ([task.title] + subtaskLines).joined(separator: "\n")
    }

    private func taskClipboardText(for date: Date) -> String {
        dailyTaskExportRows(for: date).map { row in
            [
                exportDateString(for: row.date),
                row.name,
                row.task,
                row.status,
                row.customer,
                row.githubLink?.title ?? "",
                row.jiraLink?.title ?? "",
                row.withGermain,
                row.withCustomer,
                String(row.durationMinutes)
            ]
            .map(tabularClipboardCell)
            .joined(separator: "\t")
        }
        .joined(separator: "\r\n")
    }

    private func taskClipboardHTML(for date: Date) -> String {
        let rows = dailyTaskExportRows(for: date)
            .map { row in
                let cells = [
                    htmlCell(exportDateString(for: row.date)),
                    htmlCell(row.name),
                    htmlCell(row.task),
                    htmlCell(row.status),
                    htmlCell(row.customer),
                    htmlLinkCell(row.githubLink),
                    htmlLinkCell(row.jiraLink),
                    htmlCell(row.withGermain),
                    htmlCell(row.withCustomer),
                    htmlCell(String(row.durationMinutes))
                ].joined()
                return "<tr>\(cells)</tr>"
            }
            .joined()

        return """
        <html><body><table>\(rows)</table></body></html>
        """
    }

    private func htmlCell(_ value: String) -> String {
        "<td>\(escapeHTML(value).replacingOccurrences(of: "\n", with: "<br>"))</td>"
    }

    private func htmlLinkCell(_ link: TaskLink?) -> String {
        guard let link, !link.url.isEmpty else {
            return "<td></td>"
        }

        return "<td><a href=\"\(escapeHTMLAttribute(link.url))\">\(escapeHTML(link.title))</a></td>"
    }

    private func tabularClipboardCell(_ value: String) -> String {
        guard value.contains("\t") || value.contains("\n") || value.contains("\r") || value.contains("\"") else {
            return value
        }

        let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    private func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private func escapeHTMLAttribute(_ value: String) -> String {
        escapeHTML(value)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    private func exportDateString(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "M/d"
        return formatter.string(from: date)
    }

    private func exportFilename(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return "flowy-task-tracking-\(formatter.string(from: date)).xlsx"
    }

    private func automaticExportURL(for date: Date) throws -> URL {
        let fileManager = FileManager.default
        let downloadsURL = try fileManager.url(
            for: .downloadsDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let exportDirectory = downloadsURL.appendingPathComponent("Flowy Exports", isDirectory: true)
        try fileManager.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        return exportDirectory.appendingPathComponent(exportFilename(for: date))
    }

    private func autoExportTasksBeforeDailyReset(for date: Date) {
        guard !tasks.isEmpty else { return }

        do {
            let outputURL = try automaticExportURL(for: date)
            try TaskXLSXExporter.export(rows: dailyTaskExportRows(for: date), to: outputURL)
            NSLog("Flowy automatically exported daily task tracking to \(outputURL.path)")
        } catch {
            NSLog("Flowy automatic daily task export failed: \(error.localizedDescription)")
        }
    }

    private func productiveSeconds(from anchor: Date, to now: Date) -> TimeInterval {
        guard now > anchor else { return 0 }

        let intervalSeconds = focusRunIntervalsForAllocation(upTo: now).reduce(0) { total, interval in
            total + overlapSeconds(
                start: interval.startedAt,
                end: interval.endedAt,
                rangeStart: anchor,
                rangeEnd: now
            )
        }

        return intervalSeconds + legacyCompletedSessionSeconds(from: anchor, to: now)
    }

    private func focusRunIntervalsForAllocation(upTo now: Date) -> [FocusRunInterval] {
        var intervals = focusRunIntervals

        if clock.isRunning,
           clock.phase == .focus,
           let currentFocusRunStartedAt,
           now > currentFocusRunStartedAt {
            intervals.append(FocusRunInterval(startedAt: currentFocusRunStartedAt, endedAt: now))
        }

        return intervals
    }

    private func legacyCompletedSessionSeconds(from anchor: Date, to now: Date) -> TimeInterval {
        completedSessions.reduce(0) { total, session in
            guard !focusRunIntervals.overlaps(start: session.startedAt, end: session.endedAt) else {
                return total
            }

            return total + productiveOverlapSeconds(
                sessionStart: session.startedAt,
                sessionEnd: session.endedAt,
                productiveDuration: session.duration,
                rangeStart: anchor,
                rangeEnd: now
            )
        }
    }

    private func productiveOverlapSeconds(
        sessionStart: Date,
        sessionEnd: Date,
        productiveDuration: TimeInterval,
        rangeStart: Date,
        rangeEnd: Date
    ) -> TimeInterval {
        let wallDuration = max(1, sessionEnd.timeIntervalSince(sessionStart))
        let overlapWallSeconds = overlapSeconds(start: sessionStart, end: sessionEnd, rangeStart: rangeStart, rangeEnd: rangeEnd)
        guard overlapWallSeconds > 0 else { return 0 }

        return min(productiveDuration, productiveDuration * overlapWallSeconds / wallDuration)
    }

    private func overlapSeconds(start: Date, end: Date, rangeStart: Date, rangeEnd: Date) -> TimeInterval {
        let overlapStart = max(start, rangeStart)
        let overlapEnd = min(end, rangeEnd)
        return max(0, overlapEnd.timeIntervalSince(overlapStart))
    }

    private func beginCurrentFocusRunIfNeeded(at date: Date) {
        guard clock.phase == .focus, clock.isRunning else { return }
        if currentFocusRunStartedAt == nil {
            currentFocusRunStartedAt = date
        }
    }

    private func endCurrentFocusRun(at date: Date) {
        guard let startedAt = currentFocusRunStartedAt else { return }
        if date > startedAt {
            focusRunIntervals.append(FocusRunInterval(startedAt: startedAt, endedAt: date))
        }
        currentFocusRunStartedAt = nil
    }

    private func pauseTimerIfUserIsIdle() {
        guard clock.isRunning, clock.phase == .focus else {
            idleAutoPauseCandidateAt = nil
            return
        }

        if let idleAutoPauseArmedAt {
            guard Date().timeIntervalSince(idleAutoPauseArmedAt) >= idleAutoPauseThreshold else { return }
        }

        guard let idleSeconds = UserIdleTime.seconds() else { return }
        guard idleSeconds >= idleAutoPauseThreshold else {
            idleAutoPauseCandidateAt = nil
            return
        }

        if idleAutoPauseCandidateAt == nil {
            idleAutoPauseCandidateAt = Date()
            return
        }

        let now = Date()
        endCurrentFocusRun(at: now)
        clock.pause(now: now)
        idleAutoPauseArmedAt = nil
        idleAutoPauseCandidateAt = nil
        render()
        persistState()
        showIdleAutoPauseAlert()
    }

    private func showIdleAutoPauseAlert() {
        guard !isIdleAutoPauseAlertVisible else { return }
        isIdleAutoPauseAlertVisible = true

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }

            let alert = NSAlert()
            alert.messageText = "Flowy paused"
            alert.informativeText = "No keyboard or mouse activity was detected, so your focus timer was paused."
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Close")

            NSApp.activate(ignoringOtherApps: true)
            let response = alert.runModal()
            self.isIdleAutoPauseAlertVisible = false

            if response == .alertFirstButtonReturn {
                self.continueAfterIdlePause()
            }
        }
    }

    private func continueAfterIdlePause() {
        guard !clock.isRunning, clock.phase == .focus else { return }

        if currentFocusStartedAt == nil {
            currentFocusStartedAt = Date()
        }

        let now = Date()
        clock.start(now: now)
        beginCurrentFocusRunIfNeeded(at: now)
        idleAutoPauseArmedAt = now
        idleAutoPauseCandidateAt = nil
        render()
        persistState()
    }

    @objc private func toggleTimer() {
        let now = Date()

        if clock.isRunning {
            endCurrentFocusRun(at: now)
            clock.pause(now: now)
            idleAutoPauseArmedAt = nil
        } else {
            if clock.phase == .focus, currentFocusStartedAt == nil {
                currentFocusStartedAt = now
            }
            clock.start(now: now)
            beginCurrentFocusRunIfNeeded(at: now)
            idleAutoPauseArmedAt = now
        }
        idleAutoPauseCandidateAt = nil
        render()
        persistState()
    }

    @objc private func skipBreak() {
        clock.skipBreak()
        idleAutoPauseCandidateAt = nil
        render()
        persistState()
    }

    @objc private func resetFocus() {
        clock.reset()
        currentFocusStartedAt = nil
        currentFocusRunStartedAt = nil
        idleAutoPauseArmedAt = nil
        idleAutoPauseCandidateAt = nil
        render()
        persistState()
    }

    @objc private func toggleNoBreakNoGain() {
        noBreakNoGain.toggle()

        if noBreakNoGain, clock.phase == .shortBreak {
            let shouldResume = clock.isRunning
            clock.reset(to: .focus)
            if shouldResume {
                let now = Date()
                currentFocusStartedAt = now
                clock.start(now: now)
                beginCurrentFocusRunIfNeeded(at: now)
                idleAutoPauseArmedAt = now
                idleAutoPauseCandidateAt = nil
            }
        }

        render()
        persistState()
    }

    private func handle(_ completion: PomodoroCompletion) {
        switch completion {
        case .focusCompleted:
            let endedAt = Date()
            let startedAt = currentFocusStartedAt ?? endedAt.addingTimeInterval(-clock.configuration.focusDuration)
            endCurrentFocusRun(at: endedAt)
            resetFocusCycleSetIfNeeded(now: endedAt)
            completedSessions.append(
                CompletedFocusSession(
                    startedAt: startedAt,
                    endedAt: endedAt,
                    duration: clock.configuration.focusDuration
                )
            )
            currentFocusStartedAt = nil
            advanceFocusCycleSet()

            if noBreakNoGain {
                let now = Date()
                currentFocusStartedAt = now
                clock.reset(to: .focus)
                clock.start(now: now)
                beginCurrentFocusRunIfNeeded(at: now)
                idleAutoPauseArmedAt = now
                idleAutoPauseCandidateAt = nil
            }
        case .breakCompleted:
            if focusCyclesInSet >= focusCyclesPerSet {
                focusCyclesInSet = 0
            }
        }

        notify(completion)
    }

    private func restoreState() {
        guard var state = stateStore.load() else { return }
        completedSessions = state.completedSessions
        let now = Date()
        noBreakNoGain = state.noBreakNoGain ?? false
        let today = calendarStartOfDay(for: now)
        let restoredDailyStateDay = state.dailyStateDay
        tasks = state.tasks ?? []
        taskAllocationAnchorAt = state.taskAllocationAnchorAt ?? calendarStartOfDay(for: now)
        focusRunIntervals = state.focusRunIntervals ?? []
        currentFocusRunStartedAt = state.currentFocusRunStartedAt

        if restoredDailyStateDay == nil || !Calendar.current.isDate(restoredDailyStateDay!, inSameDayAs: now) {
            dailyStateDay = restoredDailyStateDay ?? calendarStartOfDay(for: state.savedAt)
            resetDailyState(now: now, shouldPersist: false)
            persistState()
            return
        }

        dailyStateDay = today
        currentFocusStartedAt = state.focusStartedAt
        focusCycleDay = dailyStateDay
        focusCyclesInSet = inferredFocusCyclesInSet(now: now)
        if !Calendar.current.isDate(taskAllocationAnchorAt, inSameDayAs: now) {
            taskAllocationAnchorAt = calendarStartOfDay(for: now)
        }
        if state.isRunning, state.phase == .focus, currentFocusRunStartedAt == nil {
            currentFocusRunStartedAt = state.savedAt
        }

        if state.isRunning {
            applyElapsedTimeSinceLastSave(to: &state)
        }

        clock.restore(phase: state.phase, remaining: state.remaining, isRunning: state.isRunning)
        idleAutoPauseArmedAt = state.isRunning && state.phase == .focus ? Date() : nil
        idleAutoPauseCandidateAt = nil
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
                endCurrentFocusRun(at: endedAt)
                resetFocusCycleSetIfNeeded(now: endedAt)
                completedSessions.append(
                    CompletedFocusSession(
                        startedAt: startedAt,
                        endedAt: endedAt,
                        duration: clock.configuration.focusDuration
                    )
                )
                currentFocusStartedAt = nil
                advanceFocusCycleSet()
                if noBreakNoGain {
                    currentFocusStartedAt = endedAt
                    currentFocusRunStartedAt = endedAt
                    state.focusStartedAt = endedAt
                    state.phase = .focus
                    state.remaining = clock.configuration.focusDuration
                } else {
                    state.phase = .shortBreak
                    state.remaining = clock.configuration.shortBreakDuration
                }
            case .shortBreak:
                if focusCyclesInSet >= focusCyclesPerSet {
                    focusCyclesInSet = 0
                }
                state.phase = .focus
                state.remaining = clock.configuration.focusDuration
                state.isRunning = noBreakNoGain
                if noBreakNoGain {
                    currentFocusStartedAt = now.addingTimeInterval(-elapsed)
                    currentFocusRunStartedAt = currentFocusStartedAt
                    state.focusStartedAt = currentFocusStartedAt
                }
            }
        }

        if state.isRunning {
            state.remaining = max(0, state.remaining - elapsed)
        }

        state.focusStartedAt = currentFocusStartedAt
        state.completedSessions = completedSessions
        state.focusCyclesInSet = focusCyclesInSet
        state.noBreakNoGain = noBreakNoGain
        state.tasks = tasks
        state.taskAllocationAnchorAt = taskAllocationAnchorAt
        state.dailyStateDay = dailyStateDay
        state.focusRunIntervals = focusRunIntervals
        state.currentFocusRunStartedAt = currentFocusRunStartedAt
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
                completedSessions: completedSessions,
                focusCyclesInSet: focusCyclesInSet,
                noBreakNoGain: noBreakNoGain,
                tasks: tasks,
                taskAllocationAnchorAt: taskAllocationAnchorAt,
                dailyStateDay: dailyStateDay,
                focusRunIntervals: focusRunIntervals,
                currentFocusRunStartedAt: currentFocusRunStartedAt
            )
        )
    }

    private func todayProductiveMinutes(now: Date = Date()) -> Int {
        Int(todayCompletedSeconds(now: now).rounded(.down) / 60)
    }

    private func todayCompletedSeconds(now: Date = Date()) -> TimeInterval {
        let calendar = Calendar.current
        return completedSessions
            .filter { calendar.isDate($0.endedAt, inSameDayAs: now) }
            .reduce(0) { $0 + $1.duration }
    }

    private func advanceFocusCycleSet() {
        guard focusCyclesPerSet > 0 else {
            focusCyclesInSet = 0
            return
        }

        let normalizedCycle = max(0, focusCyclesInSet) % focusCyclesPerSet
        focusCyclesInSet = (normalizedCycle + 1) % focusCyclesPerSet
    }

    private func timerActionTitle() -> String {
        if clock.isRunning {
            return "Pause"
        }

        let duration = clock.configuration.duration(for: clock.phase)
        return clock.remaining < duration ? "Continue" : "Start"
    }

    private func nextWinText() -> String {
        let completed = todayProductiveMinutes()
        let remainingToGoal = max(0, dailyGoalMinutes - completed)

        if remainingToGoal == 0 {
            return "Goal closed"
        }

        if completed == 0 {
            return "Finish first focus"
        }

        if focusCyclesInSet == focusCyclesPerSet - 1 {
            return "One more closes set"
        }

        if remainingToGoal <= 25 {
            return "Final focus"
        }

        let milestone = nextMeaningfulMilestone(after: completed)
        let remaining = max(0, milestone - completed)
        let focuses = max(1, Int(ceil(Double(remaining) / 25.0)))

        if focuses == 1 {
            return "One focus to \(formatMilestone(milestone))"
        }

        return "\(focuses) focuses to \(formatMilestone(milestone))"
    }

    private func nextMeaningfulMilestone(after completed: Int) -> Int {
        let milestones = [50, 100, 150, 200, 250, 300, dailyGoalMinutes]
        return milestones.first { $0 > completed } ?? dailyGoalMinutes
    }

    private func formatMilestone(_ minutes: Int) -> String {
        if minutes == dailyGoalMinutes {
            return "goal"
        }

        let hours = minutes / 60
        let remainder = minutes % 60

        if hours > 0, remainder == 0 {
            return "\(hours)h"
        } else if hours > 0 {
            return "\(hours)h\(remainder)"
        } else {
            return "\(minutes)m"
        }
    }

    private func endShiftETAText(now: Date = Date()) -> String {
        let goalSeconds = TimeInterval(dailyGoalMinutes * 60)
        let creditedSeconds = todayCompletedSeconds(now: now) + activeFocusSecondsForETA()
        let remainingProductiveSeconds = max(0, goalSeconds - creditedSeconds)

        guard remainingProductiveSeconds > 0 else {
            return "Shift ETA: done"
        }

        let eta = now.addingTimeInterval(estimatedSecondsToFinish(remainingProductiveSeconds))
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return "Shift ETA: \(formatter.string(from: eta))"
    }

    private func estimatedSecondsToFinish(_ productiveSecondsNeeded: TimeInterval) -> TimeInterval {
        if noBreakNoGain {
            return productiveSecondsNeeded
        }

        var remainingProductive = productiveSecondsNeeded
        var elapsed: TimeInterval = 0
        var simulatedPhase = clock.phase
        var simulatedRemaining = clock.remaining

        while remainingProductive > 0 {
            switch simulatedPhase {
            case .focus:
                let productiveChunk = min(simulatedRemaining, remainingProductive)
                elapsed += productiveChunk
                remainingProductive -= productiveChunk
                simulatedRemaining -= productiveChunk

                if remainingProductive <= 0 {
                    break
                }

                if simulatedRemaining <= 0 {
                    simulatedPhase = .shortBreak
                    simulatedRemaining = clock.configuration.shortBreakDuration
                } else {
                    // Continuing a paused or partial focus session from now.
                    simulatedRemaining = 0
                }
            case .shortBreak:
                elapsed += simulatedRemaining
                simulatedPhase = .focus
                simulatedRemaining = clock.configuration.focusDuration
            }

            if simulatedPhase == .focus, simulatedRemaining <= 0, remainingProductive > 0 {
                simulatedPhase = .shortBreak
                simulatedRemaining = clock.configuration.shortBreakDuration
            }
        }

        return elapsed
    }

    private func activeFocusSecondsForETA() -> TimeInterval {
        guard clock.phase == .focus, currentFocusStartedAt != nil else { return 0 }
        return max(0, clock.configuration.focusDuration - clock.remaining)
    }

    private func resetFocusCycleSetIfNeeded(now: Date = Date()) {
        let calendar = Calendar.current
        let currentDay = calendar.startOfDay(for: now)
        guard currentDay != focusCycleDay else { return }

        focusCycleDay = currentDay
        focusCyclesInSet = inferredFocusCyclesInSet(now: now)
    }

    private func resetTaskAllocationAnchorIfNeeded(now: Date = Date()) {
        guard !Calendar.current.isDate(taskAllocationAnchorAt, inSameDayAs: now) else { return }
        taskAllocationAnchorAt = calendarStartOfDay(for: now)
    }

    private func resetDailyStateIfNeeded(now: Date = Date()) {
        guard !Calendar.current.isDate(dailyStateDay, inSameDayAs: now) else { return }
        resetDailyState(now: now, shouldPersist: true)
    }

    private func resetDailyState(now: Date = Date(), shouldPersist: Bool) {
        let currentDay = calendarStartOfDay(for: now)
        autoExportTasksBeforeDailyReset(for: dailyStateDay)
        dailyStateDay = currentDay
        focusCycleDay = currentDay
        focusCyclesInSet = 0
        currentFocusStartedAt = nil
        idleAutoPauseArmedAt = nil
        idleAutoPauseCandidateAt = nil
        focusRunIntervals.removeAll()
        currentFocusRunStartedAt = nil
        tasks = tasks
            .filter { !$0.isCompleted }
            .map { task in
                TrackedTask(
                    id: task.id,
                    title: task.title,
                    subtasks: task.subtasks ?? [],
                    githubLink: task.githubLink,
                    jiraLink: task.jiraLink
                )
            }
        taskAllocationAnchorAt = currentDay
        clock.reset(to: .focus)
        render()
        if shouldPersist {
            persistState()
        }
    }

    private func inferredFocusCyclesInSet(now: Date = Date()) -> Int {
        guard focusCyclesPerSet > 0 else { return 0 }

        let calendar = Calendar.current
        let todayCompletedCount = completedSessions
            .filter { calendar.isDate($0.endedAt, inSameDayAs: now) }
            .count
        return todayCompletedCount % focusCyclesPerSet
    }

    private func calendarStartOfDay(for date: Date) -> Date {
        Calendar.current.startOfDay(for: date)
    }

}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
