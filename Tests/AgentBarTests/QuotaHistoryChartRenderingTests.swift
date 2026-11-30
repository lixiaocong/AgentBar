import AgentBarCore
import AppKit
import SwiftUI
import Testing
@testable import AgentBar
@testable import AgentBarWidgetExtension

@Test
@MainActor
func historyChartRendersVisibleYellowAndRedRegionsInBothAppearances() throws {
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    let reset = start.addingTimeInterval(10 * 3600)
    let samples = (0...8).map { hour in
        QuotaHistorySample(
            windowID: 1, sampledAt: start.addingTimeInterval(Double(hour) * 3600),
            usedBasisPoints: hour * 800, usedLabel: nil, remainingLabel: nil,
            resetsAt: reset, isUnlimited: false, eventKind: hour == 0 ? .initial : .changed
        )
    }
    let window = QuotaHistoryWindow(
        id: 1, accountKey: "render-test", metricKey: "window-600", title: "10 hour window",
        firstSeenAt: start, lastSeenAt: samples.last!.sampledAt, latestSample: samples.last
    )
    for scheme in [ColorScheme.light, .dark] {
        for width in [430.0, 920.0] {
            for range in [QuotaHistoryRange.all, .hour] {
                let now = range == .all ? samples.last!.sampledAt : start.addingTimeInterval(2 * 3600)
                let visibleSamples = samples.filter {
                    $0.sampledAt <= now && $0.sampledAt >= (range.startDate(relativeTo: now) ?? start)
                }
                let view = QuotaHistoryChartCard(
                    window: window, series: .init(samples: visibleSamples, sampleCount: visibleSamples.count),
                    isCurrent: true, chartHeight: 220, range: range, referenceDate: now,
                    workingHours: .init(weeklyHours: Array(repeating: Array(0..<24), count: 7))
                )
                .frame(width: width)
                .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 1
                let image = try #require(renderer.cgImage)
                let bitmap = NSBitmapImageRep(cgImage: image)
                var yellowPixels = 0
                var redPixels = 0
                for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                    for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        let red = color.redComponent, green = color.greenComponent, blue = color.blueComponent
                        if red - green > 0.25, green - blue < 0.12 { redPixels += 1 }
                        if red - green > 0.05, red - green < 0.23, green - blue > 0.20 { yellowPixels += 1 }
                    }
                }
                // Larger than the legend and boundary strokes: the actual filled regions must be visible.
                #expect(redPixels > Int(width * 2), "Missing red region at \(width)pt in \(scheme), \(range.title)")
                #expect(yellowPixels > Int(width), "Missing yellow region at \(width)pt in \(scheme), \(range.title)")
                #expect(bitmap.pixelsHigh < 400)
            }
        }
    }
}

@Test
@MainActor
func historyChartLegendAndBarsMatchAllFiveFilledBandsInBothAppearances() throws {
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    let reset = start.addingTimeInterval(10 * 3600)
    let samples = (0...8).map { hour in
        QuotaHistorySample(
            windowID: 1, sampledAt: start.addingTimeInterval(Double(hour) * 3600),
            usedBasisPoints: hour * 800, usedLabel: nil, remainingLabel: nil,
            resetsAt: reset, isUnlimited: false, eventKind: .changed
        )
    }
    let window = QuotaHistoryWindow(
        id: 1, accountKey: "palette-test", metricKey: "window-600", title: "10 hour window",
        firstSeenAt: start, lastSeenAt: samples.last!.sampledAt, latestSample: samples.last
    )
    let states: [AgentQuotaDisplayState] = [.surplus, .comfortable, .healthy, .warning, .empty]
    let expectedColors = try Set(states.map { try solidQuotaPixel(for: $0) })
    for scheme in [ColorScheme.light, .dark] {
        for width in [430.0, 920.0] {
            let view = QuotaHistoryChartCard(
                window: window, series: .init(samples: samples, sampleCount: samples.count),
                isCurrent: true, chartHeight: 220, range: .all, referenceDate: samples.last!.sampledAt,
                workingHours: .init(weeklyHours: Array(repeating: Array(0..<24), count: 7))
            )
            .frame(width: width)
            .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            // The compact legend wraps to two rows. Ignore its anti-aliased edges and grayscale text.
            let legendTop = bitmap.pixelsHigh - 16 - (width < 600 ? 36 : 16)
            let legendColors = historyColorCounts(in: bitmap, rows: legendTop..<(bitmap.pixelsHigh - 16))
            let swatches = legendColors.filter { $0.value >= 40 }.map(\.key)
            #expect(swatches.count == 5, "Expected five swatches at \(width)pt in \(scheme): \(legendColors)")
            #expect(Set(swatches) == expectedColors, "History must use the opaque palette in \(scheme)")
            let headerColors = historyColorCounts(in: bitmap, rows: 0..<64)
            #expect(headerColors.contains { expectedColors.contains($0.key) && $0.value > 5 },
                    "History percentage text must use the same palette as its bands")
            let plotColors = historyColorCounts(in: bitmap, rows: 64..<(legendTop - 14))
            for swatch in swatches {
                let matches = plotColors.reduce(0) { count, pair in
                    count + (swatch.distance(to: pair.key) <= 2 ? pair.value : 0)
                }
                #expect(matches > 100, "Legend \(swatch) does not match its band at \(width)pt in \(scheme)")
            }
            var matchedBarColors: Set<HistoryPixelColor> = []
            for remaining in [90.0, 70, 50, 30, 10] {
                let bar = MenuBarStatusImage.make(
                    bars: [.init(provider: .codex, remainingPercent: remaining, resetsAt: reset,
                                 windowDuration: 10 * 3600,
                                 workingHours: .init(weeklyHours: Array(repeating: Array(0..<24), count: 7)))],
                    now: start.addingTimeInterval(5 * 3600),
                    menuBarAppearance: NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                )
                let barRenderer = ImageRenderer(content: Image(nsImage: bar).environment(\.colorScheme, scheme))
                barRenderer.scale = 2
                let barBitmap = NSBitmapImageRep(cgImage: try #require(barRenderer.cgImage))
                let barColors = historyColorCounts(in: barBitmap, rows: 0..<barBitmap.pixelsHigh, columnInset: 0)
                let matchingSwatches = swatches.filter { swatch in
                    barColors.reduce(0) { count, pair in
                        count + (swatch.distance(to: pair.key) <= 2 ? pair.value : 0)
                    } > 2
                }
                #expect(matchingSwatches.count == 1,
                        "Menu bar does not match History at \(remaining)% in \(scheme): swatches=\(swatches), bar=\(barColors.sorted { $0.value > $1.value }.prefix(5))")
                matchedBarColors.formUnion(matchingSwatches)
                let labelColors = historyColorCounts(
                    in: barBitmap, rows: 0..<barBitmap.pixelsHigh, columnInset: 0,
                    columns: 0..<Int((bar.size.width - 40) * 2)
                )
                #expect(matchingSwatches.contains { swatch in
                    labelColors.contains { swatch.distance(to: $0.key) <= 2 && $0.value > 2 }
                }, "Menu bar label must match its fill")

                let state = AgentQuotaDisplayColor.state(
                    for: remaining, resetsAt: reset, windowDuration: 10 * 3600,
                    now: start.addingTimeInterval(5 * 3600),
                    workingHours: .init(weeklyHours: Array(repeating: Array(0..<24), count: 7))
                )
                let popoverRenderer = ImageRenderer(content:
                    QuotaProgressBar(value: remaining, baselinePercent: 50, state: state)
                        .frame(width: 230)
                        .background(Color.orange.opacity(0.1))
                        .environment(\.colorScheme, scheme)
                )
                popoverRenderer.scale = 2
                let popoverBitmap = NSBitmapImageRep(cgImage: try #require(popoverRenderer.cgImage))
                let popoverColors = historyColorCounts(in: popoverBitmap, rows: 0..<popoverBitmap.pixelsHigh)
                for swatch in matchingSwatches {
                    let matches = popoverColors.reduce(0) { count, pair in
                        count + (swatch.distance(to: pair.key) <= 2 ? pair.value : 0)
                    }
                    #expect(matches > 20, "Popover does not match History at \(remaining)% in \(scheme)")
                }
            }
            #expect(matchedBarColors.count == 5)
            try exportQuotaRender(bitmap, name: "history-\(scheme)-\(Int(width))")
        }
    }
}

@Test
@MainActor
func widgetTextAndBarsUseTheSameOpaqueQuotaPalette() throws {
    let now = Date()
    let reset = now.addingTimeInterval(5 * 3600)
    let hours = AgentQuotaWorkingHours(weeklyHours: Array(repeating: Array(0..<24), count: 7))
    for scheme in [ColorScheme.light, .dark] {
        for (remaining, state) in [(90.0, AgentQuotaDisplayState.surplus), (70, .comfortable),
                                   (50, .healthy), (30, .warning), (10, .empty)] {
            let metric = AgentQuotaMetric(
                id: "window-600", title: "10 hour window", usedPercent: 100 - remaining,
                usedLabel: "\(Int(100 - remaining))% used", remainingLabel: "\(Int(remaining))% left", resetsAt: reset
            )
            let snapshot = AgentQuotaSnapshot(
                provider: .codex, accountLabel: "preview@example.com", planType: "Pro", modelName: nil,
                sourceSummary: "Preview", metrics: [metric], updatedAt: now
            )
            let entry = AgentBarWidgetEntry(
                date: now,
                state: AgentWidgetState(generatedAt: now, providers: [
                    AgentWidgetProviderState(id: "palette", provider: .codex, snapshot: snapshot,
                                             errorMessage: nil, isAvailable: true)
                ], workingHours: hours),
                selectedAgentID: "palette"
            )
            let renderer = ImageRenderer(content:
                AgentBarDesktopWidgetView(entry: entry)
                    .frame(width: 360, height: 170)
                    .environment(\.colorScheme, scheme)
            )
            renderer.scale = 2
            let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
            let expected = try solidQuotaPixel(for: state)
            let textColors = historyColorCounts(in: bitmap, rows: 24..<112, columns: 540..<696)
            #expect(textColors.contains { expected.distance(to: $0.key) <= 2 && $0.value > 30 },
                    "Widget percentage must match \(state) in \(scheme)")
            let barColors = historyColorCounts(in: bitmap, rows: 120..<210)
            #expect(barColors.contains { expected.distance(to: $0.key) <= 2 && $0.value > 60 },
                    "Widget bar must match \(state) in \(scheme)")
            try exportQuotaRender(bitmap, name: "widget-\(scheme)-\(Int(remaining))")
        }
    }
}

@MainActor
private func solidQuotaPixel(for state: AgentQuotaDisplayState) throws -> HistoryPixelColor {
    let rgb = AgentQuotaDisplayColor.color(for: state)
    let renderer = ImageRenderer(content: Color(red: rgb.red, green: rgb.green, blue: rgb.blue).frame(width: 4, height: 4))
    let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
    let colors = historyColorCounts(in: bitmap, rows: 0..<bitmap.pixelsHigh, columnInset: 0)
    return try #require(colors.max { $0.value < $1.value }?.key)
}

private func exportQuotaRender(_ bitmap: NSBitmapImageRep, name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["AGENTBAR_RENDER_CHECK_DIR"] else { return }
    let url = URL(fileURLWithPath: directory, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    try bitmap.representation(using: .png, properties: [:])?.write(to: url.appendingPathComponent("\(name).png"))
}

private struct HistoryPixelColor: Hashable {
    let red: Int
    let green: Int
    let blue: Int

    func distance(to other: Self) -> Int {
        max(abs(red - other.red), abs(green - other.green), abs(blue - other.blue))
    }
}

private func historyColorCounts(
    in bitmap: NSBitmapImageRep, rows: Range<Int>, columnInset: Int = 16, columns: Range<Int>? = nil
) -> [HistoryPixelColor: Int] {
    var counts: [HistoryPixelColor: Int] = [:]
    for y in rows {
        for x in columns ?? (columnInset..<(bitmap.pixelsWide - columnInset)) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            let pixel = HistoryPixelColor(
                red: Int((color.redComponent * 255).rounded()),
                green: Int((color.greenComponent * 255).rounded()),
                blue: Int((color.blueComponent * 255).rounded())
            )
            if max(pixel.red, pixel.green, pixel.blue) - min(pixel.red, pixel.green, pixel.blue) > 6 {
                counts[pixel, default: 0] += 1
            }
        }
    }
    return counts
}
