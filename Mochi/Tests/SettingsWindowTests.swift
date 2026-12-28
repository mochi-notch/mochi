import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import Mochi

@MainActor
final class SettingsWindowTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
        super.tearDown()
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

    private func click(_ location: NSPoint, in window: NSWindow) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: location, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
            )))
        }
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
