import XCTest

final class StudyJourneyTests: XCTestCase {
    @MainActor func testStudyRatingSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "ui-\(UUID().uuidString)"
        app.launch()
        let start = app.buttons["begin-study"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.tap()
        XCTAssertTrue(app.staticTexts["study-answer"].waitForExistence(timeout: 8))
        let firstAnswer = app.staticTexts["study-answer"].label
        XCTAssertFalse(firstAnswer.isEmpty)
        app.buttons["rate-3"].tap()
        let nextAnswer = app.staticTexts["study-answer"].label
        XCTAssertNotEqual(nextAnswer, firstAnswer)
        app.terminate()
        app.launch()
        app.buttons["open-settings"].tap()
        let record = app.buttons["open-goal"]
        XCTAssertTrue(record.waitForExistence(timeout: 10))
        record.tap()
        let count = app.staticTexts["learned-count"]
        XCTAssertTrue(count.waitForExistence(timeout: 8))
        XCTAssertTrue(count.label == "1" || count.label.hasSuffix(", 1") || (count.value as? String) == "1")
        backFromSettingsPage("学习记录", in: app)
        app.buttons["settings-done"].tap()
        app.buttons["begin-study"].tap()
        XCTAssertTrue(app.staticTexts["study-answer"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["study-answer"].label, nextAnswer)
    }

    @MainActor func testPrivacyIsAvailableOfflineFromSettings() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "privacy-\(UUID().uuidString)"
        app.launch()
        let settings = app.buttons["open-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.buttons["export-progress"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["import-progress"].exists)
        let privacy = app.buttons["open-privacy"]
        if !privacy.isHittable {
            let form = app.collectionViews.firstMatch
            if form.exists { form.swipeUp() } else { app.swipeUp() }
        }
        XCTAssertTrue(privacy.waitForExistence(timeout: 8))
        privacy.tap()
        XCTAssertTrue(app.staticTexts["privacy-local"].waitForExistence(timeout: 8))
    }

    @MainActor func testGoalIsAdjustableInSettingsAndSurvivesRelaunch() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "goal-\(UUID().uuidString)"
        app.launch()
        app.buttons["open-settings"].tap()
        let goal = app.buttons["open-goal"]
        XCTAssertTrue(goal.waitForExistence(timeout: 15))
        goal.tap()
        let plus = app.buttons["goal-plus"]
        XCTAssertTrue(plus.waitForExistence(timeout: 8))
        plus.tap()
        XCTAssertEqual(app.staticTexts["goal-value"].label, "6 句")
        backFromSettingsPage("学习记录", in: app)
        app.buttons["settings-done"].tap()
        XCTAssertTrue(app.buttons["begin-study"].waitForExistence(timeout: 8))
        app.terminate()
        app.launch()
        app.buttons["open-settings"].tap()
        XCTAssertTrue(goal.waitForExistence(timeout: 10))
        goal.tap()
        XCTAssertTrue(app.staticTexts["goal-value"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.staticTexts["goal-value"].label, "6 句")
    }
    @MainActor func testStudyScopeIsAvailableInSettings() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "scope-\(UUID().uuidString)"
        app.launch()
        app.buttons["open-settings"].tap()
        let scope = app.buttons["open-scope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 15))
        scope.tap()
        XCTAssertTrue(app.navigationBars["新句范围"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.descendants(matching: .any)["scope-topic"].firstMatch.exists)
        let level = app.descendants(matching: .any)["scope-level"].firstMatch
        XCTAssertTrue(level.exists)
        level.tap()
        let b2 = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "B2")).firstMatch
        XCTAssertTrue(b2.waitForExistence(timeout: 8))
        b2.tap()
        backFromSettingsPage("新句范围", in: app)
        XCTAssertTrue(scope.label.contains("B2") || app.staticTexts["B2"].exists)
        app.buttons["settings-done"].tap()
        XCTAssertTrue(app.buttons["begin-study"].waitForExistence(timeout: 8))
        app.buttons["begin-study"].tap()
        XCTAssertTrue(app.staticTexts["study-answer"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label ENDSWITH %@", " · B2")).firstMatch.exists)
    }

    @MainActor func testSwipeStartsTheSelectedNote() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "notes-\(UUID().uuidString)"
        app.launch()
        let note = app.staticTexts["current-note-copy"]
        XCTAssertTrue(note.waitForExistence(timeout: 12))
        let first = note.label
        XCTAssertNotNil(first.range(of: "[A-Za-z]", options: .regularExpression))
        XCTAssertNil(first.range(of: "[一-龥]", options: .regularExpression))
        let shelf = app.scrollViews["note-shelf"]
        let hint = app.descendants(matching: .any)["note-swipe-hint"].firstMatch
        XCTAssertTrue(shelf.exists)
        XCTAssertTrue(hint.exists)
        XCTAssertGreaterThanOrEqual(hint.frame.minY, shelf.frame.maxY - 1)
        shelf.swipeLeft()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label != %@", first), object: note)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        XCTAssertTrue(hint.exists)
        let selected = note.label
        app.buttons["begin-study"].tap()
        let answer = app.staticTexts["study-answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 8))
        XCTAssertEqual(answer.label, selected)
        XCTAssertFalse(app.staticTexts["study-translation"].exists)
        app.navigationBars["今日新句"].buttons.firstMatch.tap()
        XCTAssertTrue(note.waitForExistence(timeout: 8))
        XCTAssertEqual(note.label, selected)
        shelf.swipeRight()
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", first), object: note)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 6), .completed)
    }

    @MainActor func testHomeArrowsFollowThePagerAndStopAtBothEnds() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "arrow-notes-\(UUID().uuidString)"
        app.launch()
        let current = app.staticTexts["current-note-copy"]
        XCTAssertTrue(current.waitForExistence(timeout: 12))
        let first = current.label
        let previous = app.buttons["note-previous"]
        let next = app.buttons["note-next"]
        XCTAssertEqual(previous.label, "上一句")
        XCTAssertEqual(next.label, "下一句")
        XCTAssertFalse(previous.isEnabled)
        XCTAssertTrue(next.isEnabled)
        for arrow in [previous, next] {
            XCTAssertGreaterThanOrEqual(arrow.frame.width, 44)
            XCTAssertGreaterThanOrEqual(arrow.frame.height, 44)
        }
        for _ in 0..<4 {
            let before = current.label
            next.tap()
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND label != %@", before), object: current)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        }
        XCTAssertFalse(next.isEnabled)
        XCTAssertTrue(previous.isEnabled)

        let last = current.label
        previous.tap()
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND label != %@", last), object: current)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        let selected = current.label
        XCTAssertNotEqual(selected, first)
        XCTAssertTrue(next.isEnabled)
        let details = app.buttons["begin-study"]
        XCTAssertEqual(details.label, "查看详情")
        details.tap()
        let answer = app.staticTexts["study-answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 8))
        XCTAssertEqual(answer.label, selected)
    }

    @MainActor func testSwipeHintIsHiddenWhenOnlyOneSentenceIsAvailable() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "single-note-\(UUID().uuidString)"
        app.launch()
        let hint = app.descendants(matching: .any)["note-swipe-hint"].firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 12))

        app.buttons["open-settings"].tap()
        let goal = app.buttons["open-goal"]
        XCTAssertTrue(goal.waitForExistence(timeout: 8))
        goal.tap()
        let value = app.staticTexts["goal-value"]
        XCTAssertTrue(value.waitForExistence(timeout: 8))
        let minus = app.buttons["goal-minus"]
        for _ in 0..<4 { minus.tap() }
        XCTAssertEqual(value.label, "1 句")
        backFromSettingsPage("学习记录", in: app)
        app.buttons["settings-done"].tap()

        XCTAssertTrue(app.buttons["begin-study"].waitForExistence(timeout: 8))
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: hint)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 8), .completed)
        XCTAssertFalse(app.buttons["note-previous"].exists)
        XCTAssertFalse(app.buttons["note-next"].exists)
    }

    @MainActor func testHomeAudioPlaysInPlaceAndResetsAfterFinishing() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "audio-\(UUID().uuidString)"
        app.launch()
        let play = app.buttons["play-home-sentence"]
        XCTAssertTrue(play.waitForExistence(timeout: 15))
        XCTAssertTrue(play.isHittable)
        let note = app.staticTexts["current-note-copy"]
        let english = note.label
        XCTAssertEqual(play.label, "发音")
        play.tap()
        XCTAssertEqual(play.label, "停止朗读")
        XCTAssertEqual(note.label, english)
        XCTAssertFalse(app.staticTexts["study-answer"].exists)
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "发音"), object: play)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 10), .completed)

        app.scrollViews["note-shelf"].swipeLeft()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label != %@", english), object: note)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        let selected = note.label
        play.tap()
        XCTAssertEqual(play.label, "停止朗读")
        app.buttons["begin-study"].tap()
        XCTAssertEqual(app.staticTexts["study-answer"].label, selected)
        XCTAssertEqual(app.buttons["play-sentence"].label, "发音")
    }

    @MainActor func testInkRatingsKeepFourReadableAndTappableActions() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "ink-ratings-\(UUID().uuidString)"
        app.launch()
        let start = app.buttons["begin-study"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.tap()
        let answer = app.staticTexts["study-answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 8))

        let frames = (1...4).map { app.buttons["rate-\($0)"].frame }
        XCTAssertEqual(frames[0].midY, frames[1].midY, accuracy: 1)
        XCTAssertEqual(frames[2].midY, frames[3].midY, accuracy: 1)
        XCTAssertEqual(frames[0].midX, frames[2].midX, accuracy: 1)
        XCTAssertEqual(frames[1].midX, frames[3].midX, accuracy: 1)
        XCTAssertLessThanOrEqual(frames[0].maxX, frames[1].minX)
        XCTAssertLessThanOrEqual(frames[0].maxY, frames[2].minY)

        for (offset, name) in ["忘了", "困难", "记得", "轻松"].enumerated() {
            let rating = app.buttons["rate-\(offset + 1)"]
            XCTAssertTrue(rating.isHittable, name)
            XCTAssertEqual(rating.label, name)
            XCTAssertGreaterThanOrEqual(rating.frame.width, 104)
            XCTAssertGreaterThanOrEqual(rating.frame.height, 44)
            let previous = answer.label
            rating.tap()
            let changed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == YES AND label != %@", previous), object: answer)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 5), .completed)
        }
    }

    @MainActor func testStoreScreenshots() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "screenshots-\(UUID().uuidString)"
        app.launch()
        let start = app.buttons["begin-study"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["今天，读一句。"].exists)
        XCTAssertFalse(app.staticTexts["从一幅场景里，遇见一句英语。"].exists)
        XCTAssertFalse(app.buttons["note-page-0"].exists)
        XCTAssertFalse(app.buttons["open-goal"].exists)
        XCTAssertFalse(app.buttons["open-scope"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["deck-scope"].firstMatch.exists)
        let play = app.buttons["play-home-sentence"]
        XCTAssertTrue(play.isHittable)
        let sentence = app.staticTexts["current-note-copy"]
        XCTAssertEqual(play.frame.minX, sentence.frame.minX, accuracy: 1)
        XCTAssertGreaterThanOrEqual(play.frame.minY, sentence.frame.maxY)
        let shelf = app.scrollViews["note-shelf"]
        XCTAssertGreaterThanOrEqual(start.frame.minY, shelf.frame.maxY - 1)
        XCTAssertEqual(start.frame.midX, app.frame.midX, accuracy: 2)
        for button in [play, start] {
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
        }
        let hint = app.descendants(matching: .any)["note-swipe-hint"].firstMatch
        XCTAssertTrue(hint.exists)
        XCTAssertGreaterThan(hint.frame.midY, app.frame.maxY - 100)
        XCTAssertGreaterThanOrEqual(hint.frame.minY, start.frame.maxY)
        XCTAssertLessThanOrEqual(app.buttons["note-previous"].frame.maxX, hint.frame.minX)
        XCTAssertGreaterThanOrEqual(app.buttons["note-next"].frame.minX, hint.frame.maxX)
        capture("01-Today", app)
        start.tap()
        XCTAssertTrue(app.buttons["play-sentence"].waitForExistence(timeout: 10))
        let original = app.staticTexts["study-answer"]
        let translation = app.staticTexts["study-translation"]
        let toggle = app.buttons["toggle-translation"]
        XCTAssertTrue(original.exists)
        XCTAssertFalse(translation.exists)
        XCTAssertEqual(toggle.label, "显示译文")
        capture("02-Sentence", app)
        toggle.tap()
        XCTAssertTrue(translation.waitForExistence(timeout: 5))
        XCTAssertLessThan(original.frame.minY, translation.frame.minY)
        XCTAssertEqual(toggle.label, "收起译文")
        toggle.tap()
        XCTAssertFalse(translation.exists)
        toggle.tap()
        XCTAssertTrue(translation.exists)
        app.buttons["play-sentence"].tap()
        app.buttons["rate-3"].tap()
        XCTAssertTrue(app.staticTexts["study-answer"].exists)
        XCTAssertFalse(translation.exists)
        XCTAssertEqual(toggle.label, "显示译文")
    }

    @MainActor func testCompletedHomeShowsTodaySentencesAndAllowsLearningMore() {
        let app = XCUIApplication()
        app.launchEnvironment["SENTENCE_ISLE_TEST_DATABASE"] = "completed-home-\(UUID().uuidString)"
        app.launch()
        let settings = app.buttons["open-settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        let goal = app.buttons["open-goal"]
        XCTAssertTrue(goal.waitForExistence(timeout: 8))
        goal.tap()
        let value = app.staticTexts["goal-value"]
        XCTAssertTrue(value.waitForExistence(timeout: 8))
        let minus = app.buttons["goal-minus"]
        for _ in 0..<4 { minus.tap() }
        XCTAssertEqual(value.label, "1 句")
        backFromSettingsPage("学习记录", in: app)
        app.buttons["settings-done"].tap()

        let start = app.buttons["begin-study"]
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        let answer = app.staticTexts["study-answer"]
        XCTAssertTrue(answer.waitForExistence(timeout: 8))
        let firstSentence = answer.label
        XCTAssertFalse(firstSentence.isEmpty)
        app.buttons["rate-3"].tap()

        let backHome = app.buttons["回到今日"]
        XCTAssertTrue(backHome.waitForExistence(timeout: 8))
        backHome.tap()

        let current = app.staticTexts["current-note-copy"]
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        XCTAssertEqual(current.label, firstSentence)
        let revisit = app.buttons["revisit-today"]
        let studyMore = app.buttons["study-more"]
        XCTAssertTrue(revisit.exists)
        XCTAssertTrue(studyMore.exists)

        revisit.tap()
        XCTAssertTrue(app.navigationBars["今日已读"].waitForExistence(timeout: 8))
        XCTAssertTrue(answer.waitForExistence(timeout: 8))
        XCTAssertEqual(answer.label, firstSentence)
        XCTAssertTrue(app.buttons["toggle-translation"].exists)
        XCTAssertFalse(app.buttons["rate-3"].exists)
        app.navigationBars["今日已读"].buttons.firstMatch.tap()

        XCTAssertTrue(studyMore.waitForExistence(timeout: 8))
        studyMore.tap()
        XCTAssertTrue(app.navigationBars["今日新句"].waitForExistence(timeout: 8))
        XCTAssertTrue(answer.waitForExistence(timeout: 8))
        XCTAssertNotEqual(answer.label, firstSentence)
        app.buttons["rate-3"].tap()
        app.navigationBars["今日新句"].buttons.firstMatch.tap()

        XCTAssertTrue(current.waitForExistence(timeout: 8))
        let next = app.buttons["note-next"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertTrue(next.isEnabled)
    }

    @MainActor private func backFromSettingsPage(_ title: String, in app: XCUIApplication) {
        let back = app.navigationBars[title].buttons.firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 8))
        back.tap()
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
