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
    private var samples: [GeminiQuotaSample] { service.historySamples.filter { $0.bucket == bucket } }
    private var segmentsByID: [String: Int] {
        var segments: [String: Int] = [:]
        var previous: GeminiQuotaSample?
        var segment = 0
        for sample in samples {
            if let previous, sample.reset != previous.reset || sample.date.timeIntervalSince(previous.date) > 600 { segment += 1 }
            segments[sample.id] = segment
            previous = sample
        }
        return segments
    }
    private var selected: GeminiQuotaSample? {
        guard let selectedDate else { return nil }
        return samples.min { abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate)) }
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
            let segments = segmentsByID
            Chart {
                ForEach(samples) { point in
                    // A reset or a long offline gap begins a new segment.
                    LineMark(x: .value("Time", point.date), y: .value("Quota used", point.used), series: .value("Window", segments[point.id] ?? 0))
                        .foregroundStyle(TerminalColors.green)
                    PointMark(x: .value("Time", point.date), y: .value("Quota used", point.used))
                        .foregroundStyle(TerminalColors.green).symbolSize(samples.count < 3 ? 24 : 6)
                        .accessibilityLabel(point.date.formatted(date: .abbreviated, time: .shortened))
                        .accessibilityValue("\(Int(point.used)) percent used")
                }
            }
            .chartYScale(domain: 0...100)
            .chartXScale(domain: Date.now.addingTimeInterval(-7 * 86400)...Date.now)
            .chartYAxis { AxisMarks(values: [0, 50, 100]) { value in
                AxisGridLine(); AxisValueLabel { if let percent = value.as(Int.self) { Text("\(percent)%") } }
            } }
            .chartXSelection(value: $selectedDate)
            .frame(height: min(chartHeight, 90) * panelScale)
            .overlay(alignment: .topLeading) {
                if let selected {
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
                if samples.isEmpty {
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
