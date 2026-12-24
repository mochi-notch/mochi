import Foundation
import XCTest
@testable import Mochi

final class RawJSONMemberTests: XCTestCase {
    private func value(_ key: String, in json: String) -> String? {
        RawJSONMember.value(forKey: key, in: Data(json.utf8)).map { String(decoding: $0, as: UTF8.self) }
    }

    func testReturnsTheBytesOfATopLevelMember() {
        XCTAssertEqual(value("a", in: #"{"b": [1, {"a": 2}], "a": {"x": 1.0, "y": "}, \" {"}, "c": 3}"#), #"{"x": 1.0, "y": "}, \" {"}"#)
        XCTAssertEqual(value("c", in: #"{"b": 1, "c": 3 }"#)?.trimmingCharacters(in: .whitespaces), "3")
    }

    func testIgnoresTheKeyInsideOtherMembersAndStrings() {
        XCTAssertNil(value("a", in: #"{"b": {"a": 1}, "c": "\"a\": 2", "d": ["a"], "e": "a"}"#))
    }

    func testAKeyThatAppearsTwiceIsNotTrusted() {
        XCTAssertNil(value("a", in: #"{"a": 1, "a": 2}"#))
    }

    func testAnAllowedRequestGoesBackExactlyAsItCame() throws {
        let raw = #"{"limit": 1.0, "note": null, "id": 9223372036854775809}"#
        for decision in [PermissionRequestDecision.allowOnce, .allowAndRemember] {
            let response = try XCTUnwrap(HookInteractionResponse.makePermissionRequestResponse(
                decision: decision,
                hookEventName: "PermissionRequest",
                toolInput: ["limit": AnyCodable(1)],
                toolInputJSON: Data(raw.utf8),
                permissionSuggestions: [AnyCodable(["behavior": "allow", "destination": "localSettings"])]
            ))

            XCTAssertTrue(String(decoding: response, as: UTF8.self).contains(#""updatedInput":\#(raw)"#), "\(decision)")
            let decoded = try XCTUnwrap(JSONSerialization.jsonObject(with: response) as? [String: Any])
            let output = try XCTUnwrap(decoded["hookSpecificOutput"] as? [String: Any])
            let body = try XCTUnwrap(output["decision"] as? [String: Any])
            XCTAssertEqual(body["behavior"] as? String, "allow")
            XCTAssertEqual(body["updatedPermissions"] != nil, decision == .allowAndRemember)
        }
    }

    func testADeniedRequestCarriesNoInput() throws {
        let response = try XCTUnwrap(HookInteractionResponse.makePermissionRequestResponse(
            decision: .deny, hookEventName: "PermissionRequest", toolInput: nil,
            toolInputJSON: Data(#"{"command":"ls"}"#.utf8), permissionSuggestions: nil
        ))

        XCTAssertFalse(String(decoding: response, as: UTF8.self).contains("updatedInput"))
    }
}
