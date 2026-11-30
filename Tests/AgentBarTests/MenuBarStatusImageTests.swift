import AgentBarCore
import AppKit
import Testing
@testable import AgentBar

@Test
@MainActor
func menuBarStatusImageContainsVisiblePixels() throws {
    let image = MenuBarStatusImage.make(
        bars: [
            MenuBarStatusImage.Bar(provider: .codex, label: "cx", remainingPercent: 34),
            MenuBarStatusImage.Bar(provider: .githubCopilot, label: "cp", remainingPercent: 77),
        ]
    )

    let representation = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: representation))
    var visiblePixelCount = 0

    #expect(image.size.width < 56)

    for x in 0..<bitmap.pixelsWide {
        for y in 0..<bitmap.pixelsHigh {
            guard let color = bitmap.colorAt(x: x, y: y) else { continue }
            if color.alphaComponent > 0.1 {
                visiblePixelCount += 1
            }
        }
    }

    #expect(visiblePixelCount > 50)
}

@Test
@MainActor
func unavailableMenuBarStatusImageMarksErrorAcrossBar() throws {
    let image = MenuBarStatusImage.make(
        bars: [
            MenuBarStatusImage.Bar(provider: .codex, label: "cx", remainingPercent: nil, isError: true),
        ]
    )

    let representation = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: representation))
    var strongRightSideRedPixels = 0
    let rightSideStart = Int(Double(bitmap.pixelsWide) * 0.72)

    for x in rightSideStart..<bitmap.pixelsWide {
        for y in 0..<bitmap.pixelsHigh {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
            if color.alphaComponent > 0.55,
               color.redComponent > 0.65,
               color.greenComponent < 0.45,
               color.blueComponent < 0.45 {
                strongRightSideRedPixels += 1
            }
        }
    }

    #expect(strongRightSideRedPixels > 0)
}

@Test
@MainActor
func menuBarStatusImageDrawsScheduleBaselineMarker() throws {
    let reset = Date().addingTimeInterval(2.5 * 60 * 60)
    let withBaseline = MenuBarStatusImage.make(
        bars: [
            MenuBarStatusImage.Bar(
                provider: .codex,
                remainingPercent: 80,
                resetsAt: reset,
                windowDuration: 5 * 60 * 60
            ),
        ]
    )
    let withoutBaseline = MenuBarStatusImage.make(
        bars: [
            MenuBarStatusImage.Bar(provider: .codex, remainingPercent: 80),
        ]
    )

    let markedRepresentation = try #require(withBaseline.tiffRepresentation)
    let plainRepresentation = try #require(withoutBaseline.tiffRepresentation)
    #expect(markedRepresentation != plainRepresentation)
}

@Test
@MainActor
func menuBarQuotaFillStaysStableAcrossMenuBarAppearances() throws {
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    let reset = now.addingTimeInterval(5 * 3600)
    let menuAppearances: [NSAppearance.Name] = [
        .aqua, .darkAqua, .vibrantLight, .vibrantDark,
        .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
        .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark
    ]
    for remaining in [90.0, 70, 50, 30, 10] {
        let bars = [MenuBarStatusImage.Bar(
            provider: .codex, remainingPercent: remaining, resetsAt: reset,
            windowDuration: 10 * 3600,
            workingHours: .init(weeklyHours: Array(repeating: Array(0..<24), count: 7))
        )]
        let reference = MenuBarStatusImage.make(bars: bars, now: now, menuBarAppearance: NSAppearance(named: .aqua))
        let expected = try menuBarFillPixel(in: reference)
        for menuName in menuAppearances {
            let image = MenuBarStatusImage.make(
                bars: bars, now: now,
                menuBarAppearance: NSAppearance(named: menuName)
            )
            let actual = try menuBarFillPixel(in: image)
            #expect(actual == expected,
                    "Quota fill changed at \(remaining)% in \(menuName)")
        }
    }
}

@MainActor
private func menuBarFillPixel(in image: NSImage) throws -> [Int] {
    let data = try #require(image.tiffRepresentation)
    let bitmap = try #require(NSBitmapImageRep(data: data))
    let scale = Double(bitmap.pixelsWide) / image.size.width
    // Sample the opaque interior of the 38pt bar, away from the baseline and rounded edges.
    let x = Int((image.size.width - 39 + 2) * scale)
    let color = try #require(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
    #expect(color.alphaComponent == 1)
    return [color.redComponent, color.greenComponent, color.blueComponent].map { Int(($0 * 255).rounded()) }
}

@Test
@MainActor
func menuBarStatusImageUsesStandardNonVibrantDrawingAppearances() throws {
    let pairs: [(NSAppearance.Name, NSAppearance.Name)] = [
        (.aqua, .aqua), (.darkAqua, .darkAqua),
        (.vibrantLight, .aqua), (.vibrantDark, .darkAqua)
    ]
    for (input, expected) in pairs {
        let appearance = try #require(NSAppearance(named: input))
        #expect(MenuBarStatusImage.drawingAppearanceName(for: appearance) == expected)
    }
    // Some macOS versions resolve high-contrast names to regular appearances
    // when Increase Contrast is off. Check the resolved name, not the request.
    for name in [NSAppearance.Name.accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark] {
        let appearance = try #require(NSAppearance(named: name))
        let expected: NSAppearance.Name
        switch appearance.name {
        case .accessibilityHighContrastVibrantLight: expected = .accessibilityHighContrastAqua
        case .accessibilityHighContrastVibrantDark: expected = .accessibilityHighContrastDarkAqua
        case .vibrantDark: expected = .darkAqua
        default: expected = .aqua
        }
        #expect(MenuBarStatusImage.drawingAppearanceName(for: appearance) == expected)
    }
}

@Test
@MainActor
func menuBarStatusImageSurvivesRepeatedAppearanceChangesAndRestoresDrawingState() async throws {
    let names: [NSAppearance.Name] = [
        .aqua, .darkAqua, .vibrantLight, .vibrantDark,
        .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark
    ]
    let appearances = try names.map { try #require(NSAppearance(named: $0)) }
    let bars = [
        MenuBarStatusImage.Bar(provider: .codex, label: "cx1", remainingPercent: 21),
        MenuBarStatusImage.Bar(provider: .githubCopilot, label: "cp2", remainingPercent: 72),
        MenuBarStatusImage.Bar(provider: .gemini, label: "gm3", remainingPercent: nil)
    ]
    for iteration in 0..<600 {
        try autoreleasepool {
            let ambientAppearance = appearances[iteration % appearances.count]
            let buttonAppearance = appearances[(iteration + 1) % appearances.count]
            var renderedImage: NSImage?
            ambientAppearance.performAsCurrentDrawingAppearance {
                let priorContext = NSGraphicsContext.current
                let image = MenuBarStatusImage.make(
                    bars: Array(bars.prefix(iteration % 3 + 1)),
                    menuBarAppearance: buttonAppearance
                )
                #expect(image.size.width > 40 && image.size.width < 65)
                #expect(image.size.height == 18)
                #expect(!image.isTemplate)
                #expect(NSAppearance.currentDrawing() === ambientAppearance)
                #expect(NSGraphicsContext.current === priorContext)
                renderedImage = image
            }
            let image = try #require(renderedImage)
            let representation = try #require(image.tiffRepresentation)
            let bitmap = try #require(NSBitmapImageRep(data: representation))
            #expect(bitmap.pixelsHigh == 36)
        }
        if iteration.isMultiple(of: 20) { await Task.yield() }
    }
}

@Test
func nonHyphenatingLabelDoesNotInsertBreaksOrHyphens() {
    let label = "xiaocong.li@newsbreak.com"
    let displayText = NonHyphenatingLabel.displayText(for: label)

    #expect(displayText == label)
    #expect(!displayText.contains("\n"))
    #expect(!displayText.contains(".-"))
}
