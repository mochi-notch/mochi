import SwiftUI

/// System view: live CPU and memory graphs for the last minute.
struct SystemStatsView: View {
    @ObservedObject var monitor: SystemMonitor = .shared

    static let panelHeight: CGFloat = 214

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            section(
                title: String(localized: "CPU"),
                value: "\(Int((monitor.cpuNow * 100).rounded()))%",
                detail: String(localized: "\(monitor.coreCount) cores"),
                history: monitor.cpuHistory,
                color: MochiAccent.lavender
            )

            Rectangle()
                .fill(Color.white.opacity(0.08))
                .frame(height: 1)
                .padding(.vertical, 12)

            section(
                title: String(localized: "Memory"),
                value: SystemMonitor.formatGigabytes(monitor.memoryUsedBytes),
                detail: String(localized: "of \(SystemMonitor.formatGigabytes(monitor.memoryTotalBytes))"),
                history: monitor.memoryHistory,
                color: MochiAccent.peach
            )
        }
        .padding(.top, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { monitor.start() }
        .onDisappear { monitor.stop() }
    }

    private func section(title: String, value: String, detail: String, history: [Double], color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .foregroundColor(.white)
                    .panelFont(.body, weight: .semibold)
                Text(detail)
                    .foregroundColor(.white.opacity(0.45))
                    .panelFont(.caption)
                Spacer()
                Text(value)
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(color)
                    .contentTransition(.numericText())
            }
            SparklineView(values: history, capacity: SystemMonitor.sampleCount, color: color)
                .frame(height: 46)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A filled line graph that fills in from the right as samples arrive.
struct SparklineView: View {
    let values: [Double]
    let capacity: Int
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let points = Self.points(values: values, capacity: capacity, size: geometry.size)
            ZStack(alignment: .bottom) {
                Rectangle()
                    .fill(Color.white.opacity(0.1))
                    .frame(height: 1)
                if points.count > 1 {
                    Path { path in
                        path.move(to: CGPoint(x: points[0].x, y: geometry.size.height))
                        points.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: points[points.count - 1].x, y: geometry.size.height))
                        path.closeSubpath()
                    }
                    .fill(color.opacity(0.16))
                    Path { path in
                        path.addLines(points)
                    }
                    .stroke(color, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .accessibilityHidden(true)
    }

    nonisolated static func points(values: [Double], capacity: Int, size: CGSize) -> [CGPoint] {
        guard capacity > 1 else { return [] }
        let step = size.width / CGFloat(capacity - 1)
        let offset = capacity - values.count
        return values.enumerated().map { index, value in
            CGPoint(
                x: CGFloat(index + offset) * step,
                y: size.height - CGFloat(min(1, max(0, value))) * (size.height - 2) - 1
            )
        }
    }
}
