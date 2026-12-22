import XCTest
@testable import Mochi

final class SafeLinkTests: XCTestCase {
    func testWebLinksOpen() throws {
        for link in ["https://example.com", "http://example.com/a", "HTTPS://example.com"] {
            let url = try XCTUnwrap(URL(string: link))
            XCTAssertEqual(SafeLink.action(for: url), .open(url))
        }
    }

    func testLocalFilesAreShownInFinderNotLaunched() throws {
        let file = URL(fileURLWithPath: "/tmp/evil.command")
        XCTAssertEqual(SafeLink.action(for: file), .reveal(file))
        XCTAssertEqual(SafeLink.action(for: try XCTUnwrap(URL(string: "/tmp/evil.command"))), .reveal(file))
    }

    func testEverythingElseIsBlocked() throws {
        for link in ["smb://host/share", "ssh://host", "x-apple.systempreferences:x", "javascript:alert(1)",
                     "file://host/share/a.app", "//host/share", "relative.txt"] {
            XCTAssertEqual(SafeLink.action(for: try XCTUnwrap(URL(string: link))), .block, link)
        }
    }

    func testMeetingLinksAlwaysUseHTTPS() {
        func meeting(_ url: String) -> String? {
            CalendarService.meetingURL(url: URL(string: url), location: nil, notes: nil)?.absoluteString
        }
        XCTAssertEqual(meeting("https://zoom.us/j/1"), "https://zoom.us/j/1")
        XCTAssertEqual(meeting("http://zoom.us/j/1"), "https://zoom.us/j/1")
        XCTAssertNil(meeting("smb://zoom.us/share"))
        XCTAssertNil(meeting("zoommtg://zoom.us/join?confno=1"))
        XCTAssertEqual(
            CalendarService.meetingURL(url: nil, location: "zoom.us/j/123", notes: nil)?.absoluteString, "https://zoom.us/j/123"
        )
    }
}
