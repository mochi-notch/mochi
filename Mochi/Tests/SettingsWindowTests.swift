import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Mochi

@MainActor
final class SettingsWindowTests: XCTestCase {
    private final class Probe {
        var isPaused: Bool?
        var appearances = 0
        var saved: [String] = []
        // Avoid Swift's main-actor deinit back-deploy crash on macOS 15.
        nonisolated deinit {}
    }

    private struct ProbeView: View {
        let probe: Probe
        @State private var draft = "old"

        var body: some View {
            TextField("Name", text: $draft)
                .frame(width: 200, height: 60)
                .background(PauseReader(probe: probe))
                .onAppear { probe.appearances += 1 }
                .onWindowClose { probe.saved.append(draft) }
        }
    }

    private struct PauseReader: View {
        let probe: Probe
        @Environment(\.isAnimationPaused) private var isAnimationPaused

        var body: some View {
            Color.clear
                .onAppear { probe.isPaused = isAnimationPaused }
                .onChange(of: isAnimationPaused) { _, paused in probe.isPaused = paused }
        }
    }

    private struct Root: View {
        let navigation: SettingsNavigation
        let probe: Probe

        var body: some View {
            // The same containers as the real window, so the flag is checked through them.
            NavigationSplitView {
                Color.clear
            } detail: {
                NavigationStack { ProbeView(probe: probe) }
            }
            .frame(width: 500, height: 300)
            .pausedWhileSettingsClosed(navigation)
        }
    }

    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        super.tearDown()
    }

    private func makeController(
        navigation: SettingsNavigation,
        probe: Probe,
        isAppActive: @escaping () -> Bool = { false }
    ) -> SettingsWindowController {
        SettingsWindowController(
            navigation: navigation,
            rootView: { AnyView(Root(navigation: navigation, probe: probe)) },
            frameAutosaveName: nil,
            isAppActive: isAppActive,
            present: { [unowned self] window in putOnScreenUnseen(window) }
        )
    }

    private func putOnScreenUnseen(_ window: NSWindow) {
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.orderFront(nil)
        windows.append(window)
    }

    private func wait(until condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        for _ in 0..<1000 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func textField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap { self.textField(in: $0) }.first
    }

    private func click(_ location: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            )))
        }
    }

    func testClosingKeepsTheWindowAndPausesItsAnimationsUntilItReopens() async throws {
        let navigation = SettingsNavigation()
        let probe = Probe()
        let controller = makeController(navigation: navigation, probe: probe)

        controller.show()
        let window = try XCTUnwrap(controller.window)
        await wait(until: { probe.isPaused == false })
        try await Task.sleep(for: .milliseconds(100))
        // The split view may show its content more than once while first laying out.
        let appearances = probe.appearances

        window.close()
        XCTAssertFalse(navigation.isWindowVisible)
        await wait(until: { probe.isPaused == true })

        controller.show()
        await wait(until: { probe.isPaused == false })
        XCTAssertIdentical(controller.window, window)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(probe.appearances, appearances, "the views must survive a close")
    }

    func testOnlyAReopenWhileActiveNeedsAnnouncing() {
        var isActive = false
        let navigation = SettingsNavigation()
        let controller = makeController(navigation: navigation, probe: Probe(), isAppActive: { isActive })

        controller.show()
        controller.window?.close()
        controller.show()
        XCTAssertEqual(navigation.activeReopenCount, 0, "activating the app announces this one")

        isActive = true
        controller.show()
        XCTAssertEqual(navigation.activeReopenCount, 0, "the window was never closed")

        controller.window?.close()
        controller.show()
        XCTAssertEqual(navigation.activeReopenCount, 1)
    }

    func testClosingSavesWhatIsStillBeingTypedOncePerClose() async throws {
        let probe = Probe()
        let controller = makeController(navigation: SettingsNavigation(), probe: probe)
        controller.show()
        let window = try XCTUnwrap(controller.window)
        let content = try XCTUnwrap(window.contentView)
        await wait(until: { self.textField(in: content) != nil && probe.appearances > 0 })
        let field = try XCTUnwrap(textField(in: content))
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("renamed", replacementRange: editor.selectedRange())

        let otherWindow = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        otherWindow.isReleasedWhenClosed = false
        otherWindow.close()
        XCTAssertEqual(probe.saved, [])

        window.close()

        XCTAssertEqual(probe.saved, ["renamed"])
        XCTAssertNil(field.currentEditor())
    }

    func testClosingWhileRecordingAShortcutRestoresShortcutsWithoutAnswering() async throws {
        var nextRef = 1
        var live: [EventHotKeyRef: UInt32] = [:]
        let service = GlobalShortcutService(
            togglePanel: { XCTFail("closing must not toggle the panel") },
            registerHotKey: { _, id in
                let ref = EventHotKeyRef(bitPattern: nextRef)!
                nextRef += 1
                live[ref] = id.id
                return (noErr, ref)
            },
            unregisterHotKey: { live[$0] = nil },
            agentShortcutsEnabled: { true }
        )
        service.start()
        defer { service.stop() }
        service.setApprovalCardShowing(true)
        let beforeRecording = Set(live.values)
        let approvalIDs = [AgentShortcutAction.allow, .deny].map(\.hotKeyID.id)
        XCTAssertTrue(beforeRecording.isSuperset(of: approvalIDs))

        var answers = 0
        let token = NotificationCenter.default.addObserver(forName: .mochiAgentShortcut, object: nil, queue: nil) { _ in
            answers += 1
        }
        defer { NotificationCenter.default.removeObserver(token) }

        var isRecording = false
        let recorder = ShortcutRecorderView(
            shortcut: .defaultTogglePanel,
            onBeginRecording: {
                isRecording = true
                service.suspendShortcut()
            },
            onCancelRecording: {
                isRecording = false
                service.reloadShortcut()
            },
            onReset: {},
            onShortcutChange: { _ in XCTFail("nothing was recorded") }
        )
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: recorder.frame(width: 200, height: 100))
        putOnScreenUnseen(window)
        // Clicked again until the view is laid out enough to take it; a second click does nothing.
        for _ in 0..<200 where !isRecording {
            try await Task.sleep(for: .milliseconds(50))
            try click(NSPoint(x: 100, y: 50), in: window)
        }
        await wait(until: { isRecording })
        XCTAssertTrue(live.isEmpty)

        window.close()

        XCTAssertFalse(isRecording)
        XCTAssertEqual(Set(live.values), beforeRecording)
        XCTAssertEqual(answers, 0)
    }
}
