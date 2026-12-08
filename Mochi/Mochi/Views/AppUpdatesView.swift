import SwiftUI

struct AppUpdatesView: View {
    @AppStorage("includeBetaUpdates") private var includeBeta = true
    private let updater = AppUpdateService.shared

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.sectionSpacing) {
            Text("Updates").panelFont(.headline, weight: .semibold)
            Text("Installed: \(updater.currentVersion) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"))")
                .panelFont(.caption)
            Toggle("Include Beta Releases", isOn: $includeBeta)
                .onChange(of: includeBeta) { _, _ in Task { await updater.check(includeBeta: includeBeta) } }
            Button(updater.busy ? "Working…" : "Check for Updates") {
                Task { await updater.check(includeBeta: includeBeta) }
            }.buttonStyle(.bordered).disabled(updater.busy)
            Text(updater.message).panelFont(.caption).textSelection(.enabled)
            Link("Open GitHub Releases", destination: URL(string: "https://github.com/mktaher/mochi/releases")!)
            Button("Back Up Current App") { Task { await updater.backUpCurrentApp() } }
                .buttonStyle(.bordered).disabled(updater.busy)
            if let backup = updater.rollbackApp {
                Button("Restore Previous Version and Restart") { Task { await updater.install(rollback: true) } }
                    .buttonStyle(.bordered).disabled(updater.busy)
                Button("Show Rollback Copy") { NSWorkspace.shared.activateFileViewerSelecting([backup]) }
                    .buttonStyle(.bordered)
            }
            if let date = updater.lastChecked {
                Text("Last checked: \(date.formatted(date: .abbreviated, time: .shortened))")
                    .panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
            }
            if let release = updater.release {
                Divider()
                Text(release.tag_name + (release.prerelease ? " · Beta" : ""))
                    .panelFont(.body, weight: .semibold)
                Text(release.body ?? "No release notes provided.")
                    .panelFont(.caption).textSelection(.enabled)
                Button("Download Verified ZIP") { Task { await updater.download() } }
                    .buttonStyle(.borderedProminent).disabled(updater.busy)
                if let url = updater.downloadedArchive {
                    Button("Install and Restart") { Task { await updater.install() } }
                        .buttonStyle(.borderedProminent).disabled(updater.busy)
                    Button("Show Download in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                        .buttonStyle(.bordered)
                }
                Link("View Release on GitHub", destination: release.html_url)
                Text("Mochi checks the checksum, app signature, version, and architecture before installing. Certificate-signed apps require the same signing identity. Early betas may use ad-hoc signatures; check the release notes. Updates need startup confirmation support or they will roll back automatically.")
                    .panelFont(.caption).foregroundStyle(TerminalColors.secondaryText)
            }
        }.foregroundStyle(TerminalColors.primaryText)
        .alert("Update could not be installed", isPresented: Binding(
            get: { updater.installError != nil },
            set: { if !$0 { updater.dismissInstallError() } }
        )) {
            Button("OK", role: .cancel) { updater.dismissInstallError() }
        } message: {
            Text(updater.installError ?? "Your installed app was left unchanged.")
        }
        .onAppear { updater.loadInstallResult() }
    }
}
