import SwiftUI
import XCTest
@testable import Mochi

final class HoverTimingPreferenceTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let name = "HoverTimingPreferenceTests.\(UUID().uuidString)"
        return (UserDefaults(suiteName: name)!, name)
    }

    func testDefaultsAreTheCurrentTiming() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(MochiPreferences.hoverOpenDelay(in: defaults), .milliseconds(220))
        XCTAssertEqual(MochiPreferences.hoverCloseDelay(in: defaults), .milliseconds(350))
        XCTAssertEqual(MochiPreferences.HoverPreset.matching(open: 220, close: 350), .normal)
    }

    func testDelaysAreClampedToTheSliderRange() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(5_000, forKey: MochiPreferences.hoverOpenDelayKey)
        defaults.set(-40, forKey: MochiPreferences.hoverCloseDelayKey)
        XCTAssertEqual(MochiPreferences.hoverOpenDelay(in: defaults), .milliseconds(600))
        XCTAssertEqual(MochiPreferences.hoverCloseDelay(in: defaults), .milliseconds(0))
    }

    func testPresetsAreDistinct() {
        let pairs = MochiPreferences.HoverPreset.allCases.map { "\($0.delays.open)-\($0.delays.close)" }
        XCTAssertEqual(Set(pairs).count, pairs.count)
        XCTAssertNil(MochiPreferences.HoverPreset.matching(open: 10, close: 20))
    }

    func testHiddenCalendarsRoundTrip() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        MochiPreferences.setCalendar("work", hidden: true, in: defaults)
        MochiPreferences.setCalendar("home", hidden: true, in: defaults)
        MochiPreferences.setCalendar("work", hidden: false, in: defaults)
        XCTAssertEqual(MochiPreferences.hiddenCalendarIDs(in: defaults), ["home"])
    }

    func testGlassStrengthIsClamped() {
        let (defaults, name) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(MochiPreferences.glassStrength(in: defaults), 1)
        defaults.set(3.0, forKey: MochiPreferences.glassStrengthKey)
        XCTAssertEqual(MochiPreferences.glassStrength(in: defaults), 1)
        defaults.set(-1.0, forKey: MochiPreferences.glassStrengthKey)
        XCTAssertEqual(MochiPreferences.glassStrength(in: defaults), 0)
    }
}

final class CalendarMathTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func testDecember2026StartsOnTuesday() {
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let sundayFirst = MonthGrid.cells(for: date, weekStartsOnMonday: false, calendar: calendar)
        let mondayFirst = MonthGrid.cells(for: date, weekStartsOnMonday: true, calendar: calendar)
        XCTAssertEqual(sundayFirst.prefix(3).map { $0 }, [nil, nil, 1])
        XCTAssertEqual(mondayFirst.prefix(2).map { $0 }, [nil, 1])
        XCTAssertEqual(sundayFirst.compactMap { $0 }.count, 31)
    }

    func testWeekdaySymbolsRotateForMonday() {
        let sunday = MonthGrid.weekdaySymbols(weekStartsOnMonday: false, calendar: calendar)
        let monday = MonthGrid.weekdaySymbols(weekStartsOnMonday: true, calendar: calendar)
        XCTAssertEqual(monday.first, sunday[1])
        XCTAssertEqual(monday.last, sunday[0])
    }

    func testMonthNavigationSelectsFirstDayOfDestinationAcrossYearBoundary() {
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11))!
        let selected = calendar.date(from: DateComponents(year: 2026, month: 12, day: 31))!

        XCTAssertEqual(
            MonthGrid.selectedDay(afterShiftingMonthBy: 1, from: selected, today: today, calendar: calendar),
            calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))
        )
        XCTAssertEqual(
            MonthGrid.selectedDay(afterShiftingMonthBy: -1, from: selected, today: today, calendar: calendar),
            calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))
        )
    }

    func testMonthNavigationSelectsTodayWhenReturningToCurrentMonth() {
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 14))!
        let selected = calendar.date(from: DateComponents(year: 2027, month: 1, day: 1))!

        XCTAssertEqual(
            MonthGrid.selectedDay(afterShiftingMonthBy: -1, from: selected, today: today, calendar: calendar),
            calendar.startOfDay(for: today)
        )
    }

    func testFindsMeetingLinks() {
        XCTAssertEqual(
            CalendarService.meetingURL(url: nil, location: "Room 2", notes: "Join: https://us02web.zoom.us/j/123 thanks")?.host,
            "us02web.zoom.us"
        )
        XCTAssertEqual(CalendarService.meetingURL(url: URL(string: "https://meet.google.com/abc-defg-hij"), location: nil, notes: nil)?.host, "meet.google.com")
        XCTAssertNil(CalendarService.meetingURL(url: URL(string: "https://example.com"), location: "Office", notes: "Agenda"))
    }
}

final class VolumeKeyTests: XCTestCase {
    func testDecodesVolumeKeys() {
        let upDown = (0 << 16) | (0xA << 8)
        let downUp = (1 << 16) | (0xB << 8)
        let muteDown = (7 << 16) | (0xA << 8)
        XCTAssertEqual(VolumeKeyInterceptor.decode(data1: upDown)?.key, .up)
        XCTAssertEqual(VolumeKeyInterceptor.decode(data1: upDown)?.isDown, true)
        XCTAssertEqual(VolumeKeyInterceptor.decode(data1: downUp)?.isDown, false)
        XCTAssertEqual(VolumeKeyInterceptor.decode(data1: muteDown)?.key, .mute)
        XCTAssertEqual(VolumeKeyInterceptor.decode(data1: (2 << 16) | (0xA << 8))?.key, .brightnessUp)
        XCTAssertEqual(VolumeKeyInterceptor.decode(data1: (3 << 16) | (0xB << 8))?.key, .brightnessDown)
        XCTAssertEqual(VolumeKeyInterceptor.decode(data1: (3 << 16) | (0xB << 8))?.isDown, false)
        XCTAssertNil(VolumeKeyInterceptor.decode(data1: (16 << 16) | (0xA << 8)), "play/pause is left alone")
    }

    /// The tap must answer macOS from its own thread without touching the main thread,
    /// so a busy main thread can never hold up the computer's keyboard and mouse.
    func testKeyGateDecidesWithoutTheMainThread() async {
        let gate = VolumeKeyGate()
        gate.setVolumeAvailability(volume: true, mute: true)
        let decisions = await Task.detached {
            [
                gate.shouldSwallow(.up, isDown: true),
                gate.shouldSwallow(.up, isDown: true),   // key repeat
                gate.shouldSwallow(.up, isDown: false),  // release pairs with the press
                gate.shouldSwallow(.up, isDown: false),  // a stray release is left alone
                gate.shouldSwallow(.mute, isDown: true),
            ]
        }.value
        XCTAssertEqual(decisions, [true, true, true, false, true])
    }

    func testBrightnessKeysPassThroughWhenMochiCannotControlTheDisplay() {
        let gate = VolumeKeyGate()
        XCTAssertFalse(gate.shouldSwallow(.brightnessUp, isDown: true))
        gate.setBrightnessAvailable(true)
        XCTAssertFalse(gate.shouldSwallow(.brightnessUp, isDown: true, isRepeat: true))
        XCTAssertFalse(gate.shouldSwallow(.brightnessUp, isDown: false))
        XCTAssertTrue(gate.shouldSwallow(.brightnessDown, isDown: true))
        gate.setBrightnessAvailable(false)
        XCTAssertTrue(gate.shouldSwallow(.brightnessDown, isDown: true, isRepeat: true))
        XCTAssertTrue(gate.shouldSwallow(.brightnessDown, isDown: false))
        XCTAssertFalse(gate.shouldSwallow(.brightnessDown, isDown: true))
    }

    func testVolumeAndMuteRequireTheirOwnCapability() {
        let gate = VolumeKeyGate()
        XCTAssertFalse(gate.shouldSwallow(.up, isDown: true))
        XCTAssertFalse(gate.shouldSwallow(.up, isDown: false))
        gate.setVolumeAvailability(volume: true, mute: false)
        XCTAssertTrue(gate.shouldSwallow(.down, isDown: true))
        XCTAssertFalse(gate.shouldSwallow(.mute, isDown: true))
        XCTAssertFalse(gate.shouldSwallow(.mute, isDown: false))
        gate.setVolumeAvailability(volume: false, mute: true)
        XCTAssertTrue(gate.shouldSwallow(.down, isDown: false))
        XCTAssertFalse(gate.shouldSwallow(.down, isDown: true))
        XCTAssertFalse(gate.shouldSwallow(.down, isDown: false))
        XCTAssertTrue(gate.shouldSwallow(.mute, isDown: true))
        XCTAssertTrue(gate.shouldSwallow(.mute, isDown: false))
    }

    /// macOS can swallow a release (the tap was briefly disabled, or the Mac slept mid-press),
    /// so the next press has to be judged on its own.
    func testPressAfterALostReleaseIsJudgedAgain() {
        let gate = VolumeKeyGate()
        gate.setVolumeAvailability(volume: true, mute: true)
        XCTAssertTrue(gate.shouldSwallow(.up, isDown: true))
        gate.setVolumeAvailability(volume: false, mute: false)
        XCTAssertFalse(gate.shouldSwallow(.up, isDown: true))
        XCTAssertFalse(gate.shouldSwallow(.up, isDown: true, isRepeat: true))
        XCTAssertFalse(gate.shouldSwallow(.up, isDown: false))

        XCTAssertFalse(gate.shouldSwallow(.down, isDown: true))
        gate.setVolumeAvailability(volume: true, mute: true)
        XCTAssertTrue(gate.shouldSwallow(.down, isDown: true))
        XCTAssertTrue(gate.shouldSwallow(.down, isDown: false))
    }

    func testNewTapLeavesAnAlreadyHeldKeyAlone() {
        let gate = VolumeKeyGate()
        gate.setVolumeAvailability(volume: true, mute: true)
        XCTAssertFalse(gate.shouldSwallow(.down, isDown: true, isRepeat: true))
        XCTAssertFalse(gate.shouldSwallow(.down, isDown: false))
        XCTAssertTrue(gate.shouldSwallow(.down, isDown: true))
    }

    func testBrightnessStepsClampAndSupportFineAdjustment() {
        XCTAssertEqual(BrightnessMonitor.steppedLevel(0.5, up: true, fine: false), 0.5625)
        XCTAssertEqual(BrightnessMonitor.steppedLevel(0.5, up: false, fine: true), 0.484375)
        XCTAssertEqual(BrightnessMonitor.steppedLevel(1, up: true, fine: false), 1)
        XCTAssertEqual(BrightnessMonitor.steppedLevel(0, up: false, fine: false), 0)
    }

    func testFineStepsAreQuarterSteps() {
        XCTAssertEqual(VolumeMonitor.stepSize(fine: false), 1.0 / 16.0)
        XCTAssertEqual(VolumeMonitor.stepSize(fine: true) * 4, VolumeMonitor.stepSize(fine: false))
    }

    func testVolumeStepsClampAndMuteAtZero() {
        XCTAssertEqual(VolumeMonitor.steppedLevel(0.0625, up: false, fine: false), 0)
        XCTAssertEqual(VolumeMonitor.steppedLevel(0, up: false, fine: false), 0)
        XCTAssertEqual(VolumeMonitor.steppedLevel(0, up: true, fine: false), 0.0625)
        XCTAssertEqual(VolumeMonitor.steppedLevel(0, up: true, fine: true), 0.015625)
        XCTAssertEqual(VolumeMonitor.steppedLevel(1, up: true, fine: false), 1)
        XCTAssertTrue(VolumeMonitor.shouldMute(forLevel: 0))
        XCTAssertTrue(VolumeMonitor.shouldMute(forLevel: 0.001))
        XCTAssertFalse(VolumeMonitor.shouldMute(forLevel: 0.015625))
    }

    func testFullScreenWindowMatchesTheScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        XCTAssertTrue(FullScreenMonitor.covers(CGRect(x: 0, y: 1, width: 1512, height: 981), screen))
        XCTAssertFalse(FullScreenMonitor.covers(CGRect(x: 0, y: 33, width: 1512, height: 949), screen))
    }
}

final class GlassStrengthTests: XCTestCase {
    func testFullGlassIsMostlyClear() {
        XCTAssertLessThanOrEqual(ExpandedGlassBackground.tintOpacity(strength: 1), 0.15)
        XCTAssertEqual(ExpandedGlassBackground.tintOpacity(strength: 0), 1, accuracy: 0.0001)
        XCTAssertLessThan(ExpandedGlassBackground.tintOpacity(strength: 0.8), ExpandedGlassBackground.tintOpacity(strength: 0.4))
    }
}

final class GeminiEmotionProviderTests: XCTestCase {
    func testBuildsTheGenerateContentURL() {
        let base = GeminiEmotionAnalysisProvider.defaultModelsURL
        XCTAssertEqual(
            GeminiEmotionAnalysisProvider.generateURL(modelsURL: base, model: "gemini-2.5-flash-lite").absoluteString,
            "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash-lite:generateContent"
        )
        XCTAssertEqual(
            GeminiEmotionAnalysisProvider.generateURL(modelsURL: base, model: "models/gemini-2.5-flash").lastPathComponent,
            "gemini-2.5-flash:generateContent"
        )
    }

    func testDefaultEndpointAndCustomBase() {
        XCTAssertEqual(EmotionAnalysisProvider.gemini.endpointURL(fromBaseURL: nil), GeminiEmotionAnalysisProvider.defaultModelsURL)
        XCTAssertEqual(
            EmotionAnalysisProvider.gemini.endpointURL(fromBaseURL: "proxy.example.com")?.absoluteString,
            "https://proxy.example.com/v1beta/models"
        )
    }

    func testRequestAsksForTheEmotionSchema() throws {
        let body = GeminiEmotionAnalysisProvider.requestBody(prompt: "thanks!", systemPrompt: "classify", maxOutputTokens: 80)
        let config = try XCTUnwrap(body["generationConfig"] as? [String: Any])
        XCTAssertEqual(config["responseMimeType"] as? String, "application/json")
        XCTAssertEqual(config["maxOutputTokens"] as? Int, 80)
        let contents = try XCTUnwrap(body["contents"] as? [[String: Any]])
        let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.first?["text"] as? String, "thanks!")
    }

    func testReadsTheCandidateText() throws {
        let json = #"{"candidates":[{"content":{"parts":[{"text":"{\"emotion\":"},{"text":"\"happy\",\"intensity\":0.7}"}]}}]}"#
        let text = try GeminiEmotionAnalysisProvider.responseText(from: Data(json.utf8))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(parsed["emotion"] as? String, "happy")
        XCTAssertEqual(parsed["intensity"] as? Double ?? 0, 0.7, accuracy: 0.0001)
        XCTAssertThrowsError(try GeminiEmotionAnalysisProvider.responseText(from: Data("{}".utf8)))
    }

    func testCurrentPresetLimitsThinkingAndGivesItRoomToAnswer() throws {
        let model = EmotionAnalysisModel.defaultModel(for: .gemini)
        let body = GeminiEmotionAnalysisProvider.requestBody(
            prompt: "thanks!", systemPrompt: "classify", maxOutputTokens: model.maxOutputTokens, model: model.rawValue
        )
        let config = try XCTUnwrap(body["generationConfig"] as? [String: Any])
        XCTAssertEqual((config["thinkingConfig"] as? [String: String])?["thinkingLevel"], "minimal")
        XCTAssertGreaterThan(model.maxOutputTokens, 80)
    }

    func testThoughtsAndTruncatedResponses() throws {
        let thought = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"thinking"},{"text":"answer"}]}}]}"#
        XCTAssertEqual(try GeminiEmotionAnalysisProvider.responseText(from: Data(thought.utf8)), "answer")
        let truncated = #"{"candidates":[{"finishReason":"MAX_TOKENS"}]}"#
        XCTAssertThrowsError(try GeminiEmotionAnalysisProvider.responseText(from: Data(truncated.utf8))) {
            XCTAssertEqual($0 as? EmotionAnalysisRequestError, .truncatedResponse)
        }
    }

    func testGeminiHasPresetModels() {
        XCTAssertEqual(EmotionAnalysisModel.defaultModel(for: .gemini).rawValue, "gemini-3.5-flash-lite")
        XCTAssertEqual(EmotionAnalysisModel.replacementForLegacyGeminiPreset("gemini-2.5-flash-lite"), .geminiFlashLite)
        XCTAssertNil(EmotionAnalysisModel.replacementForLegacyGeminiPreset("gemini-custom"))
        XCTAssertEqual(EmotionAnalysisModel.models(for: .gemini).count, 2)
    }
}
