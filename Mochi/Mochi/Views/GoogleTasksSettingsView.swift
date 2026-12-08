import SwiftUI

struct GoogleTasksSettingsView: View {
    @ObservedObject var service: GoogleTasksService
    @State private var confirmingDisconnect = false

    private var hasBundledClient: Bool {
        Bundle.main.url(forResource: "google-tasks-client", withExtension: "json") != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Google Tasks").font(.headline)
            Text("Optionally import your Google tasks. Completing or removing them in Mochi only affects Mochi.")
                .font(.callout).foregroundStyle(.secondary)
            if service.isConnected {
                HStack {
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Spacer()
                    if service.isBusy { ProgressView().controlSize(.small) }
                    Button("Refresh") { service.refresh() }.disabled(service.isBusy)
                }
                if let refreshed = service.lastRefresh {
                    Text("Last refreshed \(refreshed.formatted(date: .omitted, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            Picker("Time for imported dates", selection: Binding(get: { service.defaultHour }, set: { service.setDefaultHour($0) })) {
                ForEach(0..<24, id: \.self) { hour in
                    Text(hourLabel(hour)).tag(hour)
                }
            }
            Text("Google shares dates, but not times. Dated tasks use this local time unless you edit their deadline. Tasks without a date stay unscheduled.")
                .font(.caption).foregroundStyle(.secondary)

            if let message = service.message {
                Text(message).font(.callout).foregroundStyle(.orange).textSelection(.enabled)
            }
            if service.isConnecting {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Finish signing in in your browser.").font(.callout)
                    Spacer()
                    Button("Cancel") { service.cancelConnection() }
                }
            } else {
                if !hasBundledClient && !service.isConnected {
                    Text("Google sign-in isn’t configured for this build yet. For testing, choose your Google Cloud Desktop app client JSON.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button(service.isConnected ? "Reconnect…" : hasBundledClient ? "Connect Google Tasks…" : "Choose Client & Connect…") {
                        service.connect()
                    }
                    .disabled(service.isBusy)
                    Spacer()
                    if service.isConnected {
                        Button("Disconnect…") { confirmingDisconnect = true }.disabled(service.isBusy)
                    }
                }
            }
            if service.isConnected {
                Text("Refreshes every 5 minutes while the Tasks tab is open. Disconnecting keeps imported tasks as local copies.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16).frame(width: 350)
        .preferredColorScheme(.dark)
        .alert("Disconnect Google Tasks?", isPresented: $confirmingDisconnect) {
            Button("Cancel", role: .cancel) { }
            Button("Disconnect", role: .destructive) { service.disconnect() }
        } message: { Text("Your imported tasks and deadlines will stay in Mochi as local copies.") }
    }

    private func hourLabel(_ hour: Int) -> String {
        Calendar.autoupdatingCurrent.date(bySettingHour: hour, minute: 0, second: 0, of: .now)!
            .formatted(date: .omitted, time: .shortened)
    }
}
