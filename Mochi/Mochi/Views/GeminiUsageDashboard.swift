import Charts
import SwiftUI

struct GeminiUsageDashboard: View {
    let service: AntigravityUsageService
    let chartHeight: CGFloat
    @State private var selectedBucket = "gemini-5h"
    @State private var selectedDate: Date?
    @Environment(\.panelScale) private var panelScale

    private var bucket: String {
        service.periods[selectedBucket] != nil ? selectedBucket : service.primaryId ?? selectedBucket
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 18) {
                stat("5h remaining", usage: service.sessionUsage)
                stat("Weekly remaining", usage: service.weeklyUsage)
                VStack(alignment: .leading, spacing: 3) {
                    Text(service.isStale ? "Last updated · stale" : "Last updated")
                        .panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
                    if let date = service.updatedAt {
                        Text(date, style: .time).panelFont(.body, weight: .semibold)
                    } else { Text("Waiting for AGY").panelFont(.body) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("Quota used · 7 days").panelFont(.footnote, weight: .medium)
                Spacer()
                Picker("Quota window", selection: $selectedBucket) {
                    Text("5-hour").tag("gemini-5h")
                    Text("Weekly").tag("gemini-weekly")
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 140 * panelScale)
            }
            let series = service.quotaSeries[bucket]
            let end = Date.now
            Chart {
                ForEach(series?.points ?? []) { point in
                    let sample = point.sample
                    LineMark(x: .value("Time", sample.date), y: .value("Quota used", sample.used),
                             series: .value("Window", point.segment))
                        .foregroundStyle(TerminalColors.green)
                        .accessibilityValue("\(Int(sample.used)) percent used")
                    if point.needsDot {
                        PointMark(x: .value("Time", sample.date), y: .value("Quota used", sample.used))
                            .foregroundStyle(TerminalColors.green).symbolSize(20)
                    }
                }
                if let selectedDate, let sample = series?.nearest(to: selectedDate) {
                    PointMark(x: .value("Time", sample.date), y: .value("Quota used", sample.used))
                        .foregroundStyle(TerminalColors.green).symbolSize(42)
                }
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: end.addingTimeInterval(-7 * 86400)...end)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in
                AxisGridLine(); AxisValueLabel { if let percent = value.as(Int.self) { Text("\(percent)%") } }
            } }
            .chartXSelection(value: $selectedDate)
            .frame(height: min(chartHeight, 90) * panelScale)
            .overlay(alignment: .topLeading) {
                if let selectedDate, let selected = series?.nearest(to: selectedDate) {
                    Text("\(selected.date.formatted(date: .abbreviated, time: .shortened)) · \(selected.used.formatted(.number.precision(.fractionLength(0))))% used")
                        .panelFont(.caption)
                        .lineLimit(2)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .onHover { hovering in if !hovering { selectedDate = nil } }
            .overlay {
                if series?.points.isEmpty != false {
                    Text("Quota history starts with the next successful refresh.")
                        .panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
                }
            }
            Text("Quota history is saved locally while Mochi runs.")
                .panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
                .help("AGY reports quota percentages and reset times. Token totals and dollar spend are not included in this quota response.")
        }
        .foregroundStyle(TerminalColors.primaryText)
        .onChange(of: selectedBucket) { _, _ in selectedDate = nil }
    }

    private func stat(_ label: LocalizedStringKey, usage: QuotaPeriod?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
            Text(usage.map { "\(max(0, 100 - $0.utilization).formatted(.number.precision(.fractionLength(0))))%" } ?? "—")
                .panelFont(.title, weight: .semibold)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
