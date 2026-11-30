import AppKit

#if canImport(AgentBarCore)
import AgentBarCore
#endif

enum MenuBarStatusImage {
    struct Bar: Equatable {
        let provider: AgentProviderKind?
        let label: String
        let remainingPercent: Double?
        let resetsAt: Date?
        let windowDuration: TimeInterval?
        let isError: Bool
        let workingHours: AgentQuotaWorkingHours

        init(
            provider: AgentProviderKind?,
            label: String? = nil,
            remainingPercent: Double?,
            resetsAt: Date? = nil,
            windowDuration: TimeInterval? = nil,
            isError: Bool = false,
            workingHours: AgentQuotaWorkingHours = .default
        ) {
            self.provider = provider
            self.label = label ?? Self.defaultLabel(for: provider)
            self.remainingPercent = remainingPercent
            self.resetsAt = resetsAt
            self.windowDuration = windowDuration
            self.isError = isError
            self.workingHours = workingHours
        }

        private static func defaultLabel(for provider: AgentProviderKind?) -> String {
            switch provider {
            case .codex:
                return "cx"
            case .githubCopilot:
                return "cp"
            case .gemini:
                return "gm"
            case .claude:
                return "cl"
            case .zai:
                return "za"
            case .junie:
                return "jn"
            case nil:
                return "--"
            }
        }
    }

    @MainActor
    static func make(
        bars: [Bar],
        now: Date = Date(),
        menuBarAppearance: NSAppearance? = nil
    ) -> NSImage {
        let appearance = NSAppearance(named: drawingAppearanceName(for: menuBarAppearance))!
        var image: NSImage!
        // Status-button appearances can be private/vibrant variants. Keep font
        // measurement as well as drawing inside a standard appearance scope.
        appearance.performAsCurrentDrawingAppearance {
            image = makeBitmap(bars: bars, now: now)
        }
        return image
    }

    @MainActor
    static func drawingAppearanceName(for appearance: NSAppearance?) -> NSAppearance.Name {
        let match = (appearance ?? NSApp?.effectiveAppearance)?.bestMatch(from: [
            .aqua, .darkAqua, .vibrantLight, .vibrantDark,
            .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua,
            .accessibilityHighContrastVibrantLight, .accessibilityHighContrastVibrantDark
        ])
        switch match {
        case .darkAqua, .vibrantDark:
            return .darkAqua
        case .accessibilityHighContrastAqua, .accessibilityHighContrastVibrantLight:
            return .accessibilityHighContrastAqua
        case .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark:
            return .accessibilityHighContrastDarkAqua
        default:
            return .aqua
        }
    }

    private static func makeBitmap(bars: [Bar], now: Date) -> NSImage {
        let values = Array((bars.isEmpty ? [Bar(provider: nil, remainingPercent: nil)] : bars).prefix(3))
        let labelWidth = labelWidth(for: values)
        let size = imageSize(labelWidth: labelWidth)
        // A tagged sRGB bitmap avoids lockFocus inheriting a display's color profile.
        let scale: CGFloat = 2
        guard let context = CGContext(
            data: nil, width: Int(size.width * scale), height: Int(size.height * scale),
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return NSImage(size: size) }
        context.scaleBy(x: scale, y: scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        defer { NSGraphicsContext.restoreGraphicsState() }

        let spacing: CGFloat = values.count == 1 ? 0 : 2
        let availableHeight = size.height - 2 - spacing * CGFloat(max(values.count - 1, 0))
        let barHeight = min(maxBarHeight(for: values.count), floor(availableHeight / CGFloat(values.count)))
        let totalHeight = barHeight * CGFloat(values.count) + spacing * CGFloat(max(values.count - 1, 0))
        let startY = (size.height - totalHeight) / 2

        for (index, value) in values.enumerated() {
            let y = startY + CGFloat(values.count - index - 1) * (barHeight + spacing)
            let labelRect = NSRect(x: horizontalPadding, y: y - 1, width: labelWidth, height: barHeight + 3)
            let rect = NSRect(
                x: horizontalPadding + labelWidth + labelGap,
                y: y,
                width: barWidth,
                height: barHeight
            )
            drawLabel(for: value, in: labelRect, rowCount: values.count, now: now)
            drawBar(in: rect, bar: value, now: now)
        }
        guard let bitmap = context.makeImage() else { return NSImage(size: size) }
        let image = NSImage(cgImage: bitmap, size: size)
        image.isTemplate = false
        return image
    }

    private static let horizontalPadding: CGFloat = 1
    private static let labelGap: CGFloat = 2
    private static let barWidth: CGFloat = 38
    private static let imageHeight: CGFloat = 18
    private static let minimumLabelWidth: CGFloat = 8

    private static func imageSize(labelWidth: CGFloat) -> NSSize {
        NSSize(width: horizontalPadding * 2 + labelWidth + labelGap + barWidth, height: imageHeight)
    }

    private static func labelWidth(for bars: [Bar]) -> CGFloat {
        let rowCount = max(bars.count, 1)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: labelFont(rowCount: rowCount)
        ]
        let measuredWidth = bars
            .map { ceil(($0.label as NSString).size(withAttributes: attributes).width) }
            .max() ?? minimumLabelWidth

        return max(minimumLabelWidth, measuredWidth)
    }

    private static func maxBarHeight(for rowCount: Int) -> CGFloat {
        switch rowCount {
        case 1:
            return 8
        case 2:
            return 7
        default:
            return 4
        }
    }

    private static func drawBar(
        in rect: NSRect,
        bar: Bar,
        now: Date
    ) {
        let trackPath = NSBezierPath(roundedRect: rect, xRadius: 1.6, yRadius: 1.6)
        trackColor(for: bar).setFill()
        trackPath.fill()

        guard let remainingPercent = bar.remainingPercent else {
            if bar.isError {
                drawUnavailableMarker(in: rect, color: fillColor(for: bar, now: now))
            }
            return
        }

        let fillFraction = fillFraction(for: remainingPercent)
        let fillRect = NSRect(
            x: rect.minX,
            y: rect.minY,
            width: max(2, rect.width * fillFraction),
            height: rect.height
        )
        let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: 1.6, yRadius: 1.6)
        fillColor(for: bar, now: now).setFill()
        fillPath.fill()

        if let baseline = AgentQuotaDisplayColor.baselineRemainingPercent(
            resetsAt: bar.resetsAt,
            windowDuration: bar.windowDuration,
            now: now,
            workingHours: bar.workingHours
        ) {
            drawBaselineMarker(in: rect, baselinePercent: baseline)
        }
    }

    private static func drawBaselineMarker(
        in rect: NSRect,
        baselinePercent: Double
    ) {
        let fraction = min(max(CGFloat(baselinePercent / 100), 0), 1)
        let x = min(max(rect.minX + 0.5, rect.minX + rect.width * fraction), rect.maxX - 0.5)

        let outline = NSBezierPath()
        outline.lineWidth = min(2, max(1, rect.height * 0.5))
        outline.move(to: NSPoint(x: x, y: rect.minY - 0.5))
        outline.line(to: NSPoint(x: x, y: rect.maxY + 0.5))
        NSColor.windowBackgroundColor.withAlphaComponent(0.85).setStroke()
        outline.stroke()

        let marker = NSBezierPath()
        marker.lineWidth = 1
        marker.move(to: NSPoint(x: x, y: rect.minY - 0.5))
        marker.line(to: NSPoint(x: x, y: rect.maxY + 0.5))
        NSColor.labelColor.withAlphaComponent(0.9).setStroke()
        marker.stroke()
    }

    private static func drawUnavailableMarker(
        in rect: NSRect,
        color: NSColor
    ) {
        let markerRect = rect.insetBy(dx: 1.4, dy: max(0.5, rect.height * 0.18))
        let markerPath = NSBezierPath()
        markerPath.lineWidth = max(1, min(1.4, rect.height * 0.35))
        markerPath.lineCapStyle = .round
        markerPath.move(to: NSPoint(x: markerRect.minX, y: markerRect.minY))
        markerPath.line(to: NSPoint(x: markerRect.maxX, y: markerRect.maxY))
        markerPath.move(to: NSPoint(x: markerRect.minX, y: markerRect.maxY))
        markerPath.line(to: NSPoint(x: markerRect.maxX, y: markerRect.minY))
        color.setStroke()
        markerPath.stroke()
    }

    private static func drawLabel(
        for bar: Bar,
        in rect: NSRect,
        rowCount: Int,
        now: Date
    ) {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .right

        let attributes: [NSAttributedString.Key: Any] = [
            .font: labelFont(rowCount: rowCount),
            .foregroundColor: fillColor(for: bar, now: now),
            .paragraphStyle: paragraphStyle
        ]

        bar.label.draw(in: rect, withAttributes: attributes)
    }

    private static func labelFont(rowCount: Int) -> NSFont {
        NSFont.monospacedSystemFont(
            ofSize: labelFontSize(rowCount: rowCount),
            weight: .bold
        )
    }

    private static func labelFontSize(rowCount: Int) -> CGFloat {
        switch rowCount {
        case 1:
            8.8
        case 2:
            7.4
        default:
            5.8
        }
    }

    private static func fillFraction(for remainingPercent: Double) -> CGFloat {
        return max(0, min(1, CGFloat(remainingPercent / 100)))
    }

    private static func trackColor(for bar: Bar) -> NSColor {
        return NSColor.labelColor.withAlphaComponent(bar.remainingPercent == nil ? 0.18 : 0.22)
    }

    private static func fillColor(for bar: Bar, now: Date) -> NSColor {
        if bar.isError {
            return color(from: AgentQuotaDisplayColor.empty)
        }

        return progressColor(for: bar, now: now).withAlphaComponent(bar.remainingPercent == nil ? 0.5 : 1)
    }

    private static func progressColor(for bar: Bar, now: Date) -> NSColor {
        guard let remainingPercent = bar.remainingPercent else { return .labelColor }

        return color(
            from: AgentQuotaDisplayColor.color(
                for: remainingPercent,
                resetsAt: bar.resetsAt,
                windowDuration: bar.windowDuration,
                now: now,
                workingHours: bar.workingHours
            )
        )
    }

    private static func color(from rgb: AgentQuotaDisplayRGB) -> NSColor {
        NSColor(
            srgbRed: CGFloat(rgb.red),
            green: CGFloat(rgb.green),
            blue: CGFloat(rgb.blue),
            alpha: 1
        )
    }

}
