import AppKit
import os.log
import SwiftUI

private let logger = Logger(subsystem: "com.mktaher.mochi", category: "AppDelegate")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var notchPanel: NotchPanel?
    private let windowHeightSlack: CGFloat = 50
    private var observedPanelScale = AppSettings.expandedPanelScale
    private var observedExpandOnHover = AppSettings.expandOnHover
    private let integrationCoordinator = IntegrationCoordinator.shared
    private let globalShortcutService = GlobalShortcutService.shared
    private var minimizeShortcutMonitor: Any?
    private var defaultsObserverToken: NSObjectProtocol?

    private var isRunningTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let setup = isRunningTests ? OnboardingState.Launch.completed : OnboardingState.prepare(
            defaults: .standard, bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.mktaher.mochi")
        if setup == .firstInstall {
            for provider in AgentProvider.allCases { AppSettings.setHooksEnabled(false, for: provider) }
            for source in MusicSource.allCases { UserDefaults.standard.set(false, forKey: source.integrationEnabledKey) }
            UserDefaults.standard.set(false, forKey: MochiPreferences.showLyricsKey)
        }
        AppSettings.registerDefaults()
        guard !isRunningTests else { return }

        NSApplication.shared.setActivationPolicy(.accessory)
        setupNotchWindow()
        globalShortcutService.start()
        installMinimizeShortcutGuard()
        observeScreenChanges()
        observePanelExpansionChanges()
        observeWakeNotifications()
        startProviderServices()
        MusicService.shared.start()
        LyricsService.shared.start()
        VolumeMonitor.shared.start()
        BrightnessMonitor.shared.start()
        BudgetAlertCenter.shared.start()
        BatteryIndicator.shared.start()
        VolumeKeyInterceptor.shared.applySetting()
        AppInstaller.acknowledgeLaunch()
        if setup.shouldPresent { SetupGuideController.shared.show() }
        // Personal build: never contact the original project's update server.
    }

    // WHY: launch preparation and hook installation can run shell probes with
    // multi-second timeouts, so they must stay off the main thread to keep the
    // launch animation responsive. Usage polling starts afterwards so its CLI
    // probes reuse the cached config resolution.
    private func startProviderServices() {
        Task.detached(priority: .utility) { [integrationCoordinator] in
            integrationCoordinator.prepareForLaunch()
            integrationCoordinator.installHooksIfNeeded()
            await MainActor.run {
                NotificationCenter.default.post(name: .mochiLaunchHookInstallDidFinish, object: nil)
            }
            integrationCoordinator.start { event in
                MochiStateMachine.shared.handleEvent(event)
            }
            await MainActor.run {
                MochiStateMachine.shared.onExternalHookEvent = { event in
                    T3CodeSessionMonitor.shared.reconcileIfHookClaimed(event)
                }
                T3CodeSessionMonitor.shared.start()
            }
            if AppSettings.areHooksEnabled(for: .claude) {
                ClaudeStatusLineUsage.installIfNeeded()
            }
            await ClaudeUsageService.shared.startPolling()
            // Builds the account list after the hooks install, which also starts each other account's usage.
            await ClaudeAccountStore.shared.refreshInBackground()
            await CodexUsageService.shared.startPolling()
            await AntigravityUsageService.shared.startPolling()
            await CostHistoryStore.shared.start()
            await CostHistoryStore.sharedCodex.start()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        removeMinimizeShortcutGuard()
        globalShortcutService.stop()
        integrationCoordinator.stop()
        T3CodeSessionMonitor.shared.stop()
        ClaudeUsageService.shared.stopPolling()
        ClaudeUsageServices.shared.stopPolling()
        CodexUsageService.shared.stopPolling()
        AntigravityUsageService.shared.stopPolling()
    }

    @MainActor private func setupNotchWindow() {
        ScreenSelector.shared.refreshScreens()
        guard let screen = ScreenSelector.shared.selectedScreen else { return }
        NotchPanelManager.shared.updateGeometry(for: screen)

        let panel = NotchPanel(frame: windowFrame(for: screen))

        let contentView = NotchContentView()
        let hostingView = NSHostingView(rootView: contentView)

        let hitTestView = NotchHitTestView()
        hitTestView.panelManager = NotchPanelManager.shared
        hitTestView.addSubview(hostingView)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            hostingView.topAnchor.constraint(equalTo: hitTestView.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: hitTestView.bottomAnchor),
            hostingView.leadingAnchor.constraint(equalTo: hitTestView.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: hitTestView.trailingAnchor),
        ])

        panel.contentView = hitTestView
        // File drops are handled by the hit-test view, not SwiftUI.
        hostingView.unregisterDraggedTypes()
        panel.orderFrontRegardless()
        AnimationVisibility.shared.start(observing: panel)

        self.notchPanel = panel
        FullScreenMonitor.shared.attach(to: panel)
    }

    private func installMinimizeShortcutGuard() {
        guard minimizeShortcutMonitor == nil else { return }
        minimizeShortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  NSApp.activationPolicy() == .accessory,
                  notchPanel?.isVisible == true,
                  NotchPanel.isMiniaturizeShortcut(event) else {
                return event
            }

            return nil
        }
    }

    private func removeMinimizeShortcutGuard() {
        if let minimizeShortcutMonitor {
            NSEvent.removeMonitor(minimizeShortcutMonitor)
            self.minimizeShortcutMonitor = nil
        }
    }

    private func observeScreenChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(repositionWindow),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    private func observePanelExpansionChanges() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(refreshPanelTrackingAreas),
            name: .mochiPanelExpansionDidChange,
            object: nil
        )
        defaultsObserverToken = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.repositionWindowIfPanelScaleChanged()
                self?.refreshPanelTrackingAreasIfExpandOnHoverChanged()
            }
        }
    }

    private func repositionWindowIfPanelScaleChanged() {
        let scale = AppSettings.expandedPanelScale
        guard scale != observedPanelScale else { return }
        observedPanelScale = scale
        repositionWindow()
    }

    // Every defaults write in the process lands here, and rebuilding the tracking areas
    // can re-fire hover enter and exit, so only react to the one setting they read.
    private func refreshPanelTrackingAreasIfExpandOnHoverChanged() {
        let expandOnHover = AppSettings.expandOnHover
        guard expandOnHover != observedExpandOnHover else { return }
        observedExpandOnHover = expandOnHover
        refreshPanelTrackingAreas()
    }

    @objc private func refreshPanelTrackingAreas() {
        MainActor.assumeIsolated {
            notchPanel?.contentView?.updateTrackingAreas()
        }
    }

    private func observeWakeNotifications() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleSystemWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func repositionWindow() {
        MainActor.assumeIsolated {
            guard let panel = notchPanel else { return }
            ScreenSelector.shared.refreshScreens()
            guard let screen = ScreenSelector.shared.selectedScreen else { return }

            NotchPanelManager.shared.updateGeometry(for: screen)
            panel.setFrame(windowFrame(for: screen), display: true)
            panel.contentView?.updateTrackingAreas()
        }
    }

    @objc private func handleSystemWake() {
        MainActor.assumeIsolated {
            ClaudeUsageService.shared.startPolling(afterSystemWake: true)
            ClaudeUsageServices.shared.startPolling(afterSystemWake: true)
            Task { await CodexUsageService.shared.refreshFromAPI() }
        }
    }

    private func windowFrame(for screen: NSScreen) -> NSRect {
        let screenFrame = screen.frame
        let windowHeight = NotchPanelManager.shared.panelRect.height + windowHeightSlack
        return NSRect(
            x: screenFrame.origin.x,
            y: screenFrame.maxY - windowHeight,
            width: screenFrame.width,
            height: windowHeight
        )
    }

}

extension Notification.Name {
    static let mochiLaunchHookInstallDidFinish = Notification.Name("mochiLaunchHookInstallDidFinish")
}
