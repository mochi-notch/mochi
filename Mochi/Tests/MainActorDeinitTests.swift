import XCTest
@testable import Mochi

// On macOS 15 a main-actor class without a nonisolated deinit aborts in the
// isolated-deinit back-deploy shim when freed. AppKit subclasses are freed
// through Objective-C dealloc and don't hit it.
@MainActor
final class MainActorDeinitTests: XCTestCase {
    func testSoundSelectorIsFreedWhenItsPickerGoesAway() {
        weak var freed: SoundSelector?
        autoreleasepool {
            let selector = SoundSelector()
            freed = selector
        }
        XCTAssertNil(freed)
    }

    func testProcessExitWatcherIsFreedWhileWatching() {
        weak var freed: ProcessExitWatcher?
        autoreleasepool {
            let watcher = ProcessExitWatcher()
            watcher.watch(pid: getpid()) {}
            freed = watcher
        }
        XCTAssertNil(freed)
    }

    func testEventMonitorIsFreedWhileRunning() {
        weak var freed: EventMonitor?
        autoreleasepool {
            let monitor = EventMonitor(mask: .scrollWheel, scope: .local) { _ in }
            monitor.start()
            freed = monitor
        }
        XCTAssertNil(freed)
    }
}
