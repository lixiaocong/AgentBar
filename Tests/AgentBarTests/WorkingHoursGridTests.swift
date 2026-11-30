import AgentBarCore
import AppKit
import Testing
@testable import AgentBar

@Test
func workingHoursGridDragSelectsAndClearsRectanglesWithoutTogglingTwice() {
    let empty = AgentQuotaWorkingHours(hours: [])
    let start = WorkingHoursGridSelection.Cell(day: .monday, hour: 9)
    let end = WorkingHoursGridSelection.Cell(day: .friday, hour: 16)
    let stroke = WorkingHoursGridSelection(schedule: empty, anchor: start)
    #expect(stroke.extending(to: end) == .default)
    let firstPass = stroke.extending(to: end)
    #expect(stroke.extending(to: end) == firstPass)
    #expect(stroke.extending(to: start).selectedHourCount == 1)
    let reverse = WorkingHoursGridSelection(schedule: empty, anchor: end)
    #expect(reverse.extending(to: start) == .default)
    let erase = WorkingHoursGridSelection(schedule: .default, anchor: .init(day: .monday, hour: 12))
    let lunch = erase.extending(to: .init(day: .friday, hour: 13))
    #expect(lunch.selectedHourCount == 30)
    #expect(lunch.hours(on: .wednesday) == [9, 10, 11, 14, 15, 16])
    #expect(lunch.hours(on: .saturday).isEmpty)
}

@Test
@MainActor
func workingHoursGridUsesNativeAccessibleButtonsAndCommitsOncePerDrag() {
    let grid = WorkingHoursGridView()
    grid.frame = NSRect(x: 0, y: 0, width: 660, height: WorkingHoursGridView.preferredHeight)
    grid.layoutSubtreeIfNeeded()
    #expect(grid.buttons.count == 168)
    #expect(grid.buttons.allSatisfy { $0.frame.width >= 22 && grid.bounds.contains($0.frame) })
    #expect(grid.buttons[0].accessibilityRole() == .checkBox)
    #expect(grid.buttons[0].accessibilityLabel()?.contains("00:00") == true)
    #expect(grid.buttons[23].toolTip?.contains("24:00") == true)
    var changes: [AgentQuotaWorkingHours] = []
    grid.onChange = { changes.append($0) }
    grid.beginSelection(at: .init(day: .saturday, hour: 9))
    grid.continueSelection(to: .init(day: .sunday, hour: 11))
    grid.setSchedule(.default)
    #expect(changes.isEmpty)
    #expect(grid.schedule.selectedHourCount == 46)
    grid.endSelection()
    #expect(changes.count == 1)
    #expect(changes[0].hours(on: .sunday) == [9, 10, 11])
    grid.buttons[0].performClick(nil)
    #expect(changes.count == 2)
    #expect(grid.schedule.contains(day: .monday, hour: 0))
}
