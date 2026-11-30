import AppKit
import SwiftUI

#if canImport(AgentBarCore)
import AgentBarCore
#endif

struct WorkingHoursGrid: NSViewRepresentable {
    @Binding var schedule: AgentQuotaWorkingHours

    func makeNSView(context: Context) -> WorkingHoursGridView {
        let view = WorkingHoursGridView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: WorkingHoursGridView, context: Context) {
        view.setSchedule(schedule)
        view.onChange = { schedule = $0 }
    }
}

struct WorkingHoursGridSelection {
    struct Cell: Equatable {
        let day: AgentQuotaWorkingHours.Weekday
        let hour: Int
    }

    let original: AgentQuotaWorkingHours
    let anchor: Cell
    private let isSelecting: Bool

    init(schedule: AgentQuotaWorkingHours, anchor: Cell) {
        original = schedule
        self.anchor = anchor
        isSelecting = !schedule.contains(day: anchor.day, hour: anchor.hour)
    }

    func extending(to cell: Cell) -> AgentQuotaWorkingHours {
        var schedule = original
        for row in min(anchor.day.rawValue, cell.day.rawValue)...max(anchor.day.rawValue, cell.day.rawValue) {
            guard let day = AgentQuotaWorkingHours.Weekday(rawValue: row) else { continue }
            for hour in min(anchor.hour, cell.hour)...max(anchor.hour, cell.hour) {
                schedule.setSelected(isSelecting, day: day, hour: hour)
            }
        }
        return schedule
    }
}

@MainActor
final class WorkingHoursGridView: NSView {
    typealias Cell = WorkingHoursGridSelection.Cell
    static let preferredHeight: CGFloat = 210
    private static let labelWidth: CGFloat = 42
    private static let headerHeight: CGFloat = 24
    private static let rowHeight: CGFloat = 26

    private(set) var schedule = AgentQuotaWorkingHours.default
    var onChange: ((AgentQuotaWorkingHours) -> Void)?
    private(set) var buttons: [WorkingHourButton] = []
    private var hourLabels: [NSTextField] = []
    private var dayLabels: [NSTextField] = []
    private var selection: WorkingHoursGridSelection?

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(false)
        let formatter = DateFormatter()
        for hour in 0..<24 {
            let label = NSTextField(labelWithString: String(format: "%02d", hour))
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            label.setAccessibilityElement(false)
            hourLabels.append(label)
            addSubview(label)
        }
        for day in AgentQuotaWorkingHours.Weekday.allCases {
            let label = NSTextField(labelWithString: formatter.shortWeekdaySymbols[day.calendarWeekday - 1])
            label.font = .systemFont(ofSize: 11, weight: .medium)
            label.textColor = .secondaryLabelColor
            label.setAccessibilityElement(false)
            dayLabels.append(label)
            addSubview(label)
            for hour in 0..<24 {
                let button = WorkingHourButton(cell: Cell(day: day, hour: hour), grid: self)
                let dayName = formatter.weekdaySymbols[day.calendarWeekday - 1]
                let title = String(format: "%@, %02d:00 - %02d:00", dayName, hour, hour + 1)
                button.toolTip = title
                button.setAccessibilityLabel(title)
                button.setAccessibilityIdentifier("working-hour-\(day.rawValue)-\(hour)")
                button.target = self
                button.action = #selector(toggleHour(_:))
                buttons.append(button)
                addSubview(button)
            }
        }
        refreshButtons()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        let width = max(0, bounds.width - Self.labelWidth) / 24
        for (hour, label) in hourLabels.enumerated() {
            label.frame = NSRect(x: Self.labelWidth + CGFloat(hour) * width, y: 2, width: width, height: 16)
        }
        for (row, label) in dayLabels.enumerated() {
            label.frame = NSRect(x: 0, y: Self.headerHeight + CGFloat(row) * Self.rowHeight + 5,
                                 width: Self.labelWidth - 4, height: 16)
        }
        for button in buttons {
            button.frame = NSRect(
                x: Self.labelWidth + CGFloat(button.slot.hour) * width + 1,
                y: Self.headerHeight + CGFloat(button.slot.day.rawValue) * Self.rowHeight + 1,
                width: max(0, width - 2), height: Self.rowHeight - 2
            )
        }
    }

    func setSchedule(_ value: AgentQuotaWorkingHours) {
        guard selection == nil, value != schedule else { return }
        schedule = value
        refreshButtons()
    }

    func beginSelection(at cell: Cell) {
        selection = WorkingHoursGridSelection(schedule: schedule, anchor: cell)
        continueSelection(to: cell)
    }

    func continueSelection(to cell: Cell) {
        guard let selection else { return }
        schedule = selection.extending(to: cell)
        refreshButtons()
    }

    func endSelection() {
        guard let selection else { return }
        self.selection = nil
        // Persist once per stroke, not once for every cell crossed by the pointer.
        if schedule != selection.original { onChange?(schedule) }
    }

    func drag(to event: NSEvent) {
        let location = convert(event.locationInWindow, from: nil)
        let width = (bounds.width - Self.labelWidth) / 24
        guard width > 0 else { return }
        let hour = min(23, max(0, Int(floor((location.x - Self.labelWidth) / width))))
        let row = min(6, max(0, Int(floor((location.y - Self.headerHeight) / Self.rowHeight))))
        guard let day = AgentQuotaWorkingHours.Weekday(rawValue: row) else { return }
        continueSelection(to: Cell(day: day, hour: hour))
    }

    func moveFocus(from cell: Cell, row: Int, column: Int) {
        let day = min(6, max(0, cell.day.rawValue + row))
        let hour = min(23, max(0, cell.hour + column))
        window?.makeFirstResponder(buttons[day * 24 + hour])
    }

    @objc private func toggleHour(_ button: WorkingHourButton) {
        let cell = button.slot
        schedule.setSelected(!schedule.contains(day: cell.day, hour: cell.hour), day: cell.day, hour: cell.hour)
        refreshButtons()
        onChange?(schedule)
    }

    private func refreshButtons() {
        for button in buttons {
            button.state = schedule.contains(day: button.slot.day, hour: button.slot.hour) ? .on : .off
            button.refreshAppearance()
        }
    }
}

@MainActor
final class WorkingHourButton: NSButton {
    let slot: WorkingHoursGridSelection.Cell
    private weak var grid: WorkingHoursGridView?
    private let checkmark = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .bold))

    init(cell: WorkingHoursGridSelection.Cell, grid: WorkingHoursGridView) {
        self.slot = cell
        self.grid = grid
        super.init(frame: .zero)
        title = ""
        setButtonType(.pushOnPushOff)
        isBordered = false
        imagePosition = .imageOnly
        focusRingType = .exterior
        wantsLayer = true
        layer?.cornerRadius = 2
        setAccessibilityRole(.checkBox)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }

    func refreshAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (state == .on ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.08)).cgColor
        }
        image = state == .on ? checkmark : nil
        contentTintColor = .white
        setAccessibilityValue(state == .on ? 1 : 0)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        grid?.beginSelection(at: slot)
    }

    override func mouseDragged(with event: NSEvent) { grid?.drag(to: event) }

    override func mouseUp(with event: NSEvent) { grid?.endSelection() }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: grid?.moveFocus(from: slot, row: 0, column: -1)
        case 124: grid?.moveFocus(from: slot, row: 0, column: 1)
        case 125: grid?.moveFocus(from: slot, row: 1, column: 0)
        case 126: grid?.moveFocus(from: slot, row: -1, column: 0)
        default: super.keyDown(with: event)
        }
    }
}
