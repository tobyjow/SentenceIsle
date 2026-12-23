import AVFoundation
import FSRS
import UIKit
import XCTest
@testable import SentenceIsle

final class StudyTests: XCTestCase {
    private let day = ISO8601DateFormatter().date(from: "2026-12-20T10:00:00Z")!

    func testAllCuratedSentencesHaveDisplayableImagesAndDecodableAudio() throws {
        let deck = try Deck.bundled()
        XCTAssertFalse(deck.groups.isEmpty)
        XCTAssertEqual(deck.cards.count, 7_298)
        XCTAssertEqual(Set(deck.cards.map(\.key)).count, deck.cards.count)
        XCTAssertEqual(Set(deck.cards.map(\.id)).count, deck.cards.count)
        XCTAssertEqual(Set(deck.groups.map(\.id)).count, deck.groups.count)
        for card in deck.cards {
            XCTAssertFalse(card.en.isEmpty)
            XCTAssertFalse(card.zh.isEmpty)
            XCTAssertNotNil(card.topicLabel, card.id)
            XCTAssertTrue(["A1", "A2", "B1", "B2", "C1", "C2"].contains(card.level), card.id)
            try autoreleasepool {
                XCTAssertNotNil(UIImage(contentsOfFile: card.media("webp").path), card.id)
                XCTAssertGreaterThan(try AVAudioPlayer(contentsOf: card.media("mp3")).duration, 0, card.id)
            }
        }
    }

    @MainActor
    func testIllustrationCacheReusesImagesAndDoesNotCacheMissingFiles() throws {
        let card = try XCTUnwrap(try Deck.bundled().cards.first)
        let cache = IllustrationCache()
        let source = card.media("webp")
        let first = try XCTUnwrap(cache.image(at: source))
        XCTAssertTrue(first === cache.image(at: source))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let new = directory.appendingPathComponent("same-name.webp")
        XCTAssertNil(cache.image(at: new))
        try FileManager.default.copyItem(at: source, to: new)
        let second = try XCTUnwrap(cache.image(at: new))
        XCTAssertFalse(first === second)
        XCTAssertTrue(second === cache.image(at: new))
        XCTAssertEqual(first.size, second.size)
    }

    func testNavigationKeysDependOnRunIdentityAcrossCardCountsAndModes() throws {
        let cards = try Deck.bundled().cards
        for count in [0, 1, 5, 100, cards.count] {
            for mode in SessionMode.allCases {
                for listen in [false, true] {
                    let run = SessionRun(cards: Array(cards.prefix(count)), mode: mode, listenFirst: listen)
                    let other = SessionRun(cards: run.cards, mode: mode, listenFirst: listen)
                    let copy = run
                    XCTAssertEqual(run, copy)
                    XCTAssertNotEqual(run, other)
                    XCTAssertEqual(Set([run, copy, other]).count, 2)
                }
            }
        }
    }

    func testReadingPageSelectionAcrossEverySmallCatalogueTransition() {
        func orders(_ items: [String]) -> [[String]] {
            [[]] + items.flatMap { first in
                orders(items.filter { $0 != first }).map { [first] + $0 }
            }
        }

        let cards = ["due", "first", "second"]
        let catalogues = orders(cards)
        let selections: [String?] = [nil, "retired"] + cards.map(Optional.some)
        for old in catalogues {
            for next in catalogues {
                for selection in selections {
                    let chosen = ReadingPageSelection.reconcile(selection, from: old, to: next)
                    guard let first = next.first else { XCTAssertNil(chosen); continue }
                    if let selection, next.contains(selection) {
                        XCTAssertEqual(chosen, selection)
                    } else if let selection, let position = old.firstIndex(of: selection) {
                        XCTAssertEqual(chosen, next.indices.contains(position) ? next[position] : next.last)
                    } else {
                        XCTAssertEqual(chosen, first)
                    }
                }
            }
            for (index, card) in old.enumerated() {
                XCTAssertEqual(ReadingPageSelection.adjacent(to: card, in: old, forward: false),
                               Array(old.prefix(index)).last)
                XCTAssertEqual(ReadingPageSelection.adjacent(to: card, in: old, forward: true),
                               old.dropFirst(index + 1).first)
            }
            for forward in [false, true] {
                XCTAssertNil(ReadingPageSelection.adjacent(to: "retired", in: old, forward: forward))
            }
        }
    }

    func testDefaultPracticeOrderPreservesLevelsAndVariesTopics() throws {
        let deck = try Deck.bundled()
        let ordered = PracticeOrder.weave(deck.groups)
        XCTAssertEqual(ordered.count, deck.cards.count)
        XCTAssertEqual(Set(ordered.map(\.id)), Set(deck.cards.map(\.id)))
        XCTAssertTrue(ordered.prefix(5).allSatisfy { $0.level == "A1" })
        XCTAssertEqual(Set(ordered.prefix(5).compactMap(\.topic)).count, 5)
        let a1Count = deck.cards.filter { $0.level == "A1" }.count
        XCTAssertTrue(ordered.prefix(a1Count).allSatisfy { $0.level == "A1" })
        XCTAssertTrue(ordered.dropFirst(a1Count).allSatisfy { $0.level != "A1" })
    }

    func testFullCatalogueRetainsAllSourceThemesAndLevels() throws {
        let deck = try Deck.bundled()
        XCTAssertEqual(Set(deck.cards.compactMap(\.topic)), Set(Sentence.topicLabels.keys))
        XCTAssertEqual(Set(deck.cards.map(\.level)), Set(StudySelection.levels))
        let card = try XCTUnwrap(deck.cards.first)
        XCTAssertNil(ReviewCue.audio.prompt(for: card))
        XCTAssertEqual(ReviewCue.chinese.prompt(for: card), card.zh)
    }

    func testTopicAndLevelFilterOnlyLimitNewCards() throws {
        let cards = try Deck.bundled().cards
        let selection = StudySelection(topic: "education", level: "B2")
        let outside = try XCTUnwrap(cards.first { !selection.includes($0) })
        let rating = ReviewEvent(sentenceID: outside.id, at: day, rating: .again)
        let now = try XCTUnwrap(try StudySchedule.dueDates([rating])[outside.id])
        let filtered = try StudySchedule.queues(cards: cards, events: [rating], now: now, dailyGoal: 5, selection: selection)
        let all = try StudySchedule.queues(cards: cards, events: [rating], now: now, dailyGoal: 5)
        XCTAssertEqual(filtered.new.count, 4)
        XCTAssertTrue(filtered.new.allSatisfy(selection.includes))
        XCTAssertEqual(filtered.learnedToday, all.learnedToday, "Changing selection does not reset the global quota")
        XCTAssertEqual(filtered.due.map(\.id), [outside.id], "A filter must not hide due cards")
    }

    func testDailyQuotaResetsOnNextLocalDay() throws {
        let cards = try Deck.bundled().cards
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let events = cards.prefix(5).map { ReviewEvent(sentenceID: $0.id, at: day, rating: .good) }
        let today = try StudySchedule.queues(cards: cards, events: events, now: day, calendar: calendar)
        XCTAssertTrue(today.new.isEmpty)
        XCTAssertEqual(today.learnedToday, 5)
        let tomorrow = try StudySchedule.queues(cards: cards, events: events,
                                                 now: day.addingTimeInterval(24 * 3600), calendar: calendar)
        XCTAssertEqual(tomorrow.learnedToday, 0)
        XCTAssertEqual(tomorrow.new.map(\.id), cards[5..<10].map(\.id))
    }


    func testChangingGoalRespectsAlreadyLearnedAndDoesNotFilterDueReviews() throws {
        let cards = try Deck.bundled().cards
        let events = cards.prefix(4).map { ReviewEvent(sentenceID: $0.id, at: day, rating: .again) }
        let due = try XCTUnwrap(try StudySchedule.dueDates(events)[cards[0].id])
        let low = try StudySchedule.queues(cards: cards, events: events, now: due, dailyGoal: 2)
        let high = try StudySchedule.queues(cards: cards, events: events, now: due, dailyGoal: 8)
        XCTAssertEqual(low.learnedToday, 4)
        XCTAssertTrue(low.new.isEmpty)
        XCTAssertEqual(high.new.count, 4)
        XCTAssertEqual(low.due.map(\.id), high.due.map(\.id))
        XCTAssertEqual(low.due.count, 4)
        XCTAssertEqual(try StudySchedule.queues(cards: cards, events: [], now: day, dailyGoal: 300).new.count, 20)
    }

    func testRetiredSentenceDoesNotConsumeQuotaOrCountAsLearned() throws {
        let cards = try Deck.bundled().cards
        let old = ReviewEvent(sentenceID: "atlas.retired.ex1", at: day, rating: .easy)
        let current = ReviewEvent(sentenceID: cards[0].id, at: day, rating: .good)
        let schedule = try StudySchedule.queues(cards: cards, events: [old, current], now: day, dailyGoal: 2)
        XCTAssertEqual(schedule.learnedToday, 1)
        XCTAssertEqual(schedule.totalLearned, 1)
        XCTAssertEqual(schedule.new.map(\.id), [cards[1].id])
    }

    func testRefreshDeadlineOnlyTracksLiveFutureDueAcrossClockMoves() throws {
        let cards = Array(try Deck.bundled().cards.prefix(3))
        let retired = ReviewEvent(id: "retired", sentenceID: "atlas.retired.ex1", at: day, rating: .again)
        let live = cards.enumerated().map { index, card in
            ReviewEvent(id: card.id, sentenceID: card.id, at: day.addingTimeInterval(Double(index) * 90),
                        rating: .again)
        }
        let catalogue = StudyCatalogue(cards)
        let dates = try StudySchedule.dueDates(live + [retired])
        for mask in 0..<8 {
            let included = live.enumerated().filter { mask & (1 << $0.offset) != 0 }.map(\.element)
            for includeRetired in [false, true] {
                let events = included + (includeRetired ? [retired] : [])
                let projection = try StudyProjection(events: events)
                let liveDates = try included.map { try XCTUnwrap(dates[$0.sentenceID]) }
                var times = dates.values.sorted().flatMap { [ $0.addingTimeInterval(-0.001), $0, $0.addingTimeInterval(0.001) ] }
                times += times.reversed()
                for now in times {
                    let queue = projection.queues(catalogue: catalogue, now: now)
                    XCTAssertEqual(queue.nextDue, liveDates.filter { $0 > now }.min())
                    XCTAssertEqual(queue.due.count, liveDates.filter { $0 <= now }.count)
                }
            }
        }
    }

    func testForgottenCardReturnsBeforeEasyCard() throws {
        let cards = try Deck.bundled().cards
        let events = [ReviewEvent(sentenceID: cards[0].id, at: day, rating: .again),
                      ReviewEvent(sentenceID: cards[1].id, at: day, rating: .easy)]
        let dates = try StudySchedule.dueDates(events)
        let first = try XCTUnwrap(dates[cards[0].id])
        let second = try XCTUnwrap(dates[cards[1].id])
        XCTAssertLessThan(first, second)
        let queue = try StudySchedule.queues(cards: cards, events: events, now: first)
        XCTAssertEqual(queue.due.map(\.id), [cards[0].id])
    }

    func testIncrementalProjectionMatchesBatchForEveryPersistedStep() throws {
        let cards = Array(try Deck.bundled().cards.prefix(12))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try ReviewStore(url: url)
        let baseline = ReviewEvent(id: "z", sentenceID: cards[0].id, at: day, rating: .easy)
        XCTAssertEqual(try store.merge([baseline]), [baseline])
        var projection = try StudyProjection(events: store.all())
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3_600))
        let now = day.addingTimeInterval(3600)
        let selection = StudySelection(topic: cards[0].topic ?? "", level: cards[0].level)
        let equalTimeLateArrival = ReviewEvent(id: "a", sentenceID: cards[0].id, at: day, rating: .again)
        let older = ReviewEvent(id: "clock-rollback", sentenceID: cards[0].id,
                                at: day.addingTimeInterval(-86_400), rating: .good)
        try applyAndCompare([equalTimeLateArrival, baseline, older], inserted: [equalTimeLateArrival, older])
        for i in 0..<54 {
            let card = cards[(i * 17) % cards.count]
            let clockOffset = i.isMultiple(of: 3) ? -i * 120 : i * 17
            let next = ReviewEvent(id: "review-\(i)", sentenceID: card.id,
                                   at: day.addingTimeInterval(Double(clockOffset)),
                                   rating: RecallRating.allCases[i % RecallRating.allCases.count])
            let other = ReviewEvent(id: "other-\(i)", sentenceID: cards[(i + 1) % cards.count].id,
                                    at: next.date, rating: .hard)
            try applyAndCompare([next, other, next], inserted: [next, other])
        }

        func applyAndCompare(_ batch: [ReviewEvent], inserted: [ReviewEvent]) throws {
            let saved = try store.merge(batch)
            XCTAssertEqual(saved, inserted)
            try projection.apply(saved)
            let events = try store.all()
            let dates = try StudySchedule.dueDates(events)
            for card in cards { XCTAssertEqual(projection.dueDate(for: card.id), dates[card.id], card.id) }
            let expected = try StudySchedule.queues(cards: cards, events: events, now: now, dailyGoal: 8,
                                                    calendar: calendar, selection: selection)
            let incremental = projection.queues(cards: cards, now: now, dailyGoal: 8,
                                                calendar: calendar, selection: selection)
            XCTAssertEqual(incremental.new.map(\.id), expected.new.map(\.id))
            XCTAssertEqual(incremental.due.map(\.id), expected.due.map(\.id))
            XCTAssertEqual(incremental.learnedToday, expected.learnedToday)
            XCTAssertEqual(incremental.totalLearned, expected.totalLearned)
            XCTAssertEqual(incremental.eligibleNew, expected.eligibleNew)
            XCTAssertEqual(incremental.nextDue, expected.nextDue)
        }
    }

    func testProgressBackupRoundTripRejectsInvalidVersionAndTimestamp() throws {
        let event = ReviewEvent(id: "example", sentenceID: "atlas.library.ex1", at: day, rating: .good)
        let encoded = try JSONEncoder().encode(ProgressBackup(version: 1, events: [event]))
        let decoded = try ProgressBackup.decode(encoded)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertEqual(decoded.events, [event])
        let incompatible = try JSONEncoder().encode(ProgressBackup(version: 2, events: [event]))
        XCTAssertThrowsError(try ProgressBackup.decode(incompatible))
        let invalid = ReviewEvent(id: event.id, sentenceID: event.sentenceID, timestamp: -1, rating: event.rating)
        let malformed = try JSONEncoder().encode(ProgressBackup(version: 1, events: [invalid]))
        XCTAssertThrowsError(try ProgressBackup.decode(malformed))
    }

    func testTimestampBoundsAgreeBetweenBackupAndSQLiteAcrossBatchOrders() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try ReviewStore(url: url)
        let valid = [Int64(0), 4_102_444_800_000].enumerated().map { index, value in
            ReviewEvent(id: "edge-\(index)", sentenceID: "atlas.library.ex1", timestamp: value, rating: .good)
        }
        XCTAssertEqual(try store.merge(valid), valid)
        for timestamp in [Int64.min, -1, 4_102_444_800_001, .max] {
            let invalid = ReviewEvent(id: "bad", sentenceID: "atlas.library.ex1", timestamp: timestamp, rating: .again)
            let staged = ReviewEvent(id: "pending", sentenceID: "atlas.library.ex1", timestamp: 1, rating: .easy)
            for batch in [[invalid, staged], [staged, invalid]] {
                XCTAssertThrowsError(try ProgressBackup.decode(JSONEncoder().encode(ProgressBackup(version: 1, events: batch))))
                XCTAssertThrowsError(try store.merge(batch))
                XCTAssertEqual(try store.all(), valid)
            }
        }
        let backup = try JSONEncoder().encode(ProgressBackup(version: 1, events: store.all()))
        XCTAssertEqual(try ProgressBackup.decode(backup).events, valid)
    }

    func testQueueQuotaAndFilterIsolationAcrossSchedules() throws {
        let cards = Array(try Deck.bundled().cards.prefix(3))
        let now = day.addingTimeInterval(3_600)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3_600))
        let selections: [StudySelection] = [.init(), .init(level: cards[0].level),
                                             .init(topic: cards[0].topic ?? ""),
                                             .init(topic: cards[0].topic ?? "", level: cards[0].level),
                                             .init(level: "unmatched"), .init(topic: "unmatched")]
        let catalogue = StudyCatalogue(cards)
        let retired = ReviewEvent(id: "retired", sentenceID: "atlas.retired.ex1", at: day, rating: .again)
        for schedule in 0..<27 {
            let states = [schedule % 3, schedule / 3 % 3, schedule / 9]
            let events = zip(cards, states).compactMap { card, status -> ReviewEvent? in
                guard status != 0 else { return nil }
                return ReviewEvent(id: card.id, sentenceID: card.id,
                                   at: status == 1 ? day.addingTimeInterval(-86_400) : day, rating: .again)
            } + [retired]
            let projection = try StudyProjection(events: events)
            let all = projection.queues(catalogue: catalogue, now: now, calendar: calendar)
            for (selection, goal) in selections.flatMap({ selection in [-1, 1, 2, 20, 21].map { (selection, $0) } }) {
                let queue = projection.queues(catalogue: catalogue, now: now, dailyGoal: goal,
                                              calendar: calendar, selection: selection)
                let learnedToday = states.filter { $0 == 2 }.count
                let unseen = zip(cards, states).filter { $0.1 == 0 && selection.includes($0.0) }.map(\.0)
                let limit = max(0, min(20, max(1, goal)) - learnedToday)
                XCTAssertEqual(queue.learnedToday, learnedToday)
                XCTAssertEqual(queue.totalLearned, states.filter { $0 != 0 }.count)
                XCTAssertEqual(queue.eligibleNew, unseen.count)
                XCTAssertEqual(queue.new.map(\.id), Array(unseen.prefix(limit)).map(\.id))
                XCTAssertEqual(queue.due.map(\.id), all.due.map(\.id))
            }
        }
    }

    func testDailyQuotaRespectsExclusiveMidnightOnBothDSTChanges() throws {
        let cards = Array(try Deck.bundled().cards.prefix(3))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let formatter = ISO8601DateFormatter()
        for (stamp, hours) in [("2026-03-08T17:00:00Z", 23), ("2026-11-01T20:00:00Z", 25)] {
            let noon = try XCTUnwrap(formatter.date(from: stamp))
            let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: noon))
            XCTAssertEqual(interval.duration, Double(hours * 3_600))
            let events = [
                ReviewEvent(id: "previous", sentenceID: cards[0].id,
                            at: interval.start.addingTimeInterval(-0.001), rating: .good),
                ReviewEvent(id: "today", sentenceID: cards[1].id, at: interval.start, rating: .good),
                ReviewEvent(id: "next", sentenceID: cards[2].id, at: interval.end, rating: .good)
            ]
            let projection = try StudyProjection(events: events)
            let current = projection.queues(cards: cards, now: noon, calendar: calendar)
            let after = projection.queues(cards: cards, now: interval.end, calendar: calendar)
            XCTAssertEqual(current.learnedToday, 1, stamp)
            XCTAssertEqual(current.totalLearned, 3, stamp)
            XCTAssertEqual(after.learnedToday, 1, stamp)
        }
    }

    func testRotationPreservesEveryGroupInternalOrderAndTakesOneCardPerRound() throws {
        let groups = try Deck.bundled().groups
        let ordered = PracticeOrder.weave(groups)
        for level in StudySelection.levels {
            let buckets = groups.filter { $0.cards.first?.level == level }.map(\.cards)
            let length = try XCTUnwrap(buckets.map(\.count).max())
            XCTAssertTrue(buckets.joined().allSatisfy { $0.level == level })
            let local = ordered.filter { $0.level == level }
            var offset = 0
            for round in 0..<length {
                let expected = buckets.compactMap { round < $0.count ? $0[round].id : nil }
                XCTAssertEqual(Array(local.dropFirst(offset).prefix(expected.count)).map(\.id), expected)
                offset += expected.count
            }
            XCTAssertEqual(offset, local.count)
        }
    }

    func testLegacyAtlasEditionProgressRemainsAddressableAfterBackupRestore() throws {
        let deck = try Deck.bundled()
        let legacyKeys = """
        library librarian return read book classroom teacher homework exam assignment station train ticket platform luggage
        market discount cashier receipt refund doctor nurse appointment medicine recover office colleague meeting deadline report
        environment pollution recycle rubbish climate
        """.split(whereSeparator: \.isWhitespace)
        let legacyIDs = legacyKeys.map { "atlas.\($0).ex1" }
        XCTAssertEqual(Set(legacyIDs).count, 35)
        XCTAssertTrue(Set(legacyIDs).isSubset(of: Set(deck.cards.map(\.id))))
        let events = legacyIDs.enumerated().map { index, id in
            ReviewEvent(id: "legacy-\(index)", sentenceID: id, at: day, rating: RecallRating.allCases[index % 4])
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try ReviewStore(url: url)
        let data = try JSONEncoder().encode(ProgressBackup(version: 1, events: Array(events.reversed())))
        let backup = try ProgressBackup.decode(data)
        XCTAssertEqual(try store.merge(backup.events).count, 35)
        XCTAssertEqual(try store.merge(backup.events), [])
        let projection = try StudyProjection(events: store.all())
        let queue = projection.queues(cards: deck.cards, now: day)
        XCTAssertEqual(queue.totalLearned, 35)
        let canonical = try StudySchedule.dueDates(events)
        for id in legacyIDs { XCTAssertEqual(projection.dueDate(for: id), canonical[id], id) }
    }

    func testSQLiteRollbackAndIdempotenceAcrossEveryBatchOrdering() throws {
        let x = ReviewEvent(id: "x", sentenceID: "atlas.library.ex1", at: day, rating: .good)
        let y = ReviewEvent(id: "y", sentenceID: "atlas.library.ex1", at: day, rating: .again)
        let clash = ReviewEvent(id: x.id, sentenceID: x.sentenceID, at: day, rating: .easy)
        for bad in [[x, y, clash], [x, clash, y], [y, x, clash],
                    [y, clash, x], [clash, x, y], [clash, y, x]] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: url) }
            let store = try ReviewStore(url: url)
            XCTAssertThrowsError(try store.merge(bad))
            XCTAssertTrue(try store.all().isEmpty)
            XCTAssertEqual(try store.merge([y, x, y]), [y, x])
            XCTAssertEqual(try store.merge([x, y, x]), [])
            XCTAssertThrowsError(try store.merge(bad))
            XCTAssertEqual(try ReviewStore(url: url).all(), [x, y])
        }
    }

    func testRejectsInvalidIdentifiersAtBothImportBoundariesWithoutPartialWrite() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let store = try ReviewStore(url: url)
        let existing = ReviewEvent(id: "existing", sentenceID: "atlas.library.ex1", at: day, rating: .good)
        let valid = ReviewEvent(id: "valid-stage", sentenceID: existing.sentenceID, at: day, rating: .hard)
        XCTAssertEqual(try store.merge([existing]), [existing])
        for invalid in ["", "é", "e\u{301}", "with space", "line\nfeed", "zero\u{0}byte",
                        String(repeating: "x", count: 257)] {
            for (id, sentenceID) in [(invalid, existing.sentenceID), ("invalid-stage", invalid)] {
                let malformed = ReviewEvent(id: id, sentenceID: sentenceID, at: day, rating: .again)
                let encoded = try JSONEncoder().encode(ProgressBackup(version: 1, events: [valid, malformed]))
                XCTAssertThrowsError(try ProgressBackup.decode(encoded), String(reflecting: invalid))
                XCTAssertThrowsError(try store.merge([valid, malformed]), String(reflecting: invalid))
                XCTAssertEqual(try store.all(), [existing])
            }
        }
        let longest = ReviewEvent(id: String(repeating: "A_0-.", count: 51) + "Z",
                                  sentenceID: existing.sentenceID, at: day, rating: .easy)
        let validBackup = try JSONEncoder().encode(ProgressBackup(version: 1, events: [longest]))
        XCTAssertEqual(try ProgressBackup.decode(validBackup).events, [longest])
        XCTAssertEqual(try store.merge([longest]), [longest])
    }

    func testLegacyByteDistinctEventIDsBreakUnicodeNormalizationTie() throws {
        let composed = ReviewEvent(id: "é", sentenceID: "atlas.library.ex1", at: day, rating: .easy)
        let decomposed = ReviewEvent(id: "e\u{301}", sentenceID: composed.sentenceID, at: day, rating: .again)
        XCTAssertEqual(composed.id, decomposed.id, "Swift treats the two spellings as canonically equivalent")
        XCTAssertNotEqual(Array(composed.id.utf8), Array(decomposed.id.utf8))
        XCTAssertTrue(ReviewEvent.precedes(decomposed, composed))
        XCTAssertFalse(ReviewEvent.precedes(composed, decomposed))
        var projection = try StudyProjection(events: [composed])
        try projection.apply([decomposed])
        XCTAssertEqual(projection.dueDate(for: composed.sentenceID),
                       try StudySchedule.dueDates([decomposed, composed])[composed.sentenceID])
        XCTAssertEqual(try StudySchedule.dueDates([composed, decomposed]),
                       try StudySchedule.dueDates([decomposed, composed]))
    }

    func testSQLitePersistsAndMergesRepeatedOfflineEvents() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let a = ReviewEvent(id: "a", sentenceID: "atlas.library.ex1", at: day, rating: .hard)
        let b = ReviewEvent(id: "b", sentenceID: a.sentenceID, at: day, rating: .good)
        try ReviewStore(url: url).merge([b])
        let reopened = try ReviewStore(url: url)
        XCTAssertEqual(try reopened.merge([b, a, a]), [a])
        XCTAssertTrue(try reopened.merge([b, a]).isEmpty)
        let records = try reopened.all()
        XCTAssertEqual(records, [a, b])
        XCTAssertEqual(try StudySchedule.dueDates(records), try StudySchedule.dueDates([b, a]))
        let c = ReviewEvent(id: "c", sentenceID: a.sentenceID, at: day, rating: .easy)
        let conflict = ReviewEvent(id: "a", sentenceID: a.sentenceID, at: day, rating: .again)
        XCTAssertThrowsError(try reopened.merge([c, conflict]))
        XCTAssertEqual(try reopened.all(), [a, b])
        let stagedConflict = ReviewEvent(id: c.id, sentenceID: c.sentenceID, at: day, rating: .good)
        XCTAssertThrowsError(try reopened.merge([c, stagedConflict]))
        XCTAssertEqual(try reopened.all(), [a, b])
        XCTAssertEqual(try reopened.merge([c]), [c])
    }
}


private extension StudySchedule {
    static func dueDates(_ events: [ReviewEvent]) throws -> [String: Date] {
        var states: [String: Card] = [:]
        for event in events.sorted(by: ReviewEvent.precedes) {
            states[event.sentenceID] = try review(states[event.sentenceID], event: event)
        }
        return states.mapValues(\.due)
    }

    static func queues(cards: [Sentence], events: [ReviewEvent], now: Date,
                       dailyGoal: Int = defaultDailyGoal, calendar: Calendar = .current,
                       selection: StudySelection = .init()) throws -> StudyQueues {
        let known = Set(cards.map(\.id))
        let history = events.filter { known.contains($0.sentenceID) }
        let first = Dictionary(grouping: history, by: \.sentenceID).compactMapValues { $0.map(\.date).min() }
        let learned = first.values.filter { calendar.isDate($0, inSameDayAs: now) }.count
        let remaining = max(0, min(dailyGoalRange.upperBound, max(dailyGoalRange.lowerBound, dailyGoal)) - learned)
        let candidates = cards.filter { first[$0.id] == nil && selection.includes($0) }
        let dueDates = try dueDates(history)
        let due = cards.compactMap { card -> (Sentence, Date)? in
            guard let date = dueDates[card.id], date <= now else { return nil }
            return (card, date)
        }.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }
        let byCard = Dictionary(grouping: history, by: \.sentenceID)
        let todayReviewed = cards.compactMap { card -> (Sentence, Int64)? in
            guard let firstToday = byCard[card.id]?
                .sorted(by: ReviewEvent.precedes)
                .first(where: { calendar.isDate($0.date, inSameDayAs: now) }) else { return nil }
            return (card, firstToday.timestamp)
        }.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }
        return StudyQueues(new: Array(candidates.prefix(remaining)), due: due.map(\.0),
                           todayReviewed: todayReviewed.map(\.0), learnedToday: learned,
                           totalLearned: first.count, eligibleNew: candidates.count,
                           nextDue: dueDates.values.filter { $0 > now }.min())
    }
}


private extension StudyProjection {
    func queues(cards: [Sentence], now: Date, dailyGoal: Int = StudySchedule.defaultDailyGoal,
                calendar: Calendar = .current, selection: StudySelection = .init()) -> StudyQueues {
        queues(catalogue: StudyCatalogue(cards), now: now, dailyGoal: dailyGoal, calendar: calendar, selection: selection)
    }
}


extension StudyTests {
    func testPlaybackClaimsIgnoreStaleAndDuplicateCompletions() {
        final class FakePlayer {}
        enum Event: CaseIterable {
            case start, stop, firstCompletion, lastCompletion
        }
        let events = Event.allCases
        var checked = 0

        func verify(_ script: [Event]) {
            var playback = PlaybackClaim<FakePlayer>()
            var players: [FakePlayer] = []
            var expectedIndex: Int?
            for event in script {
                switch event {
                case .start:
                    let previous = playback.take()
                    XCTAssertTrue(previous === expectedIndex.map { players[$0] })
                    players.append(FakePlayer())
                    expectedIndex = players.count - 1
                    playback.register(players[players.count - 1])
                case .stop:
                    XCTAssertTrue(playback.take() === expectedIndex.map { players[$0] })
                    expectedIndex = nil
                case .firstCompletion, .lastCompletion:
                    guard !players.isEmpty else { continue }
                    let index = event == .firstCompletion ? 0 : players.count - 1
                    let expected = expectedIndex == index ? players[index] : nil
                    XCTAssertTrue(playback.take(matching: players[index]) === expected)
                    if expected != nil { expectedIndex = nil }
                }
            }
            XCTAssertTrue(playback.take() === expectedIndex.map { players[$0] })
            XCTAssertNil(playback.take())
            checked += 1
        }

        func enumerate(_ path: [Event], remaining: Int) {
            verify(path)
            guard remaining > 0 else { return }
            for event in events { enumerate(path + [event], remaining: remaining - 1) }
        }
        enumerate([], remaining: 6)
        XCTAssertEqual(checked, 5_461)
    }
}

extension StudyTests {
    func testQueueReuseMatchesUncachedAcrossDeadlineAndKeyTransitions() throws {
        let cards = Array(try Deck.bundled().cards.prefix(5))
        let catalogue = StudyCatalogue(cards)
        let reversed = StudyCatalogue(Array(cards.reversed()))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        var shifted = utc
        shifted.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 14 * 3600))
        let event = ReviewEvent(id: "first", sentenceID: cards[0].id, at: day, rating: .again)
        var projection = try StudyProjection(events: [event])
        let due = try XCTUnwrap(projection.dueDate(for: cards[0].id))
        let midnight = try XCTUnwrap(utc.dateInterval(of: .day, for: due)).end
        let boundaryTimes = [due.addingTimeInterval(-1), due, due.addingTimeInterval(1),
                             midnight.addingTimeInterval(-1), midnight, midnight.addingTimeInterval(1)]
        for order in [boundaryTimes, Array(boundaryTimes.reversed())] {
            for scope in [StudySelection(), .init(topic: "unmatched")] {
                for cal in [utc, shifted] {
                    for cat in [catalogue, reversed] {
                        for now in order {
                            let actual = projection.cachedQueues(catalogue: cat, now: now, dailyGoal: 21,
                                                                calendar: cal, selection: scope)
                            let expected = projection.queues(catalogue: cat, now: now, dailyGoal: 20, calendar: cal, selection: scope)
                            assertSameQueue(actual.value, expected)
                            XCTAssertTrue(projection.cachedQueues(catalogue: cat, now: now, dailyGoal: 22,
                                                                  calendar: cal, selection: scope).reused)
                        }
                    }
                }
            }
        }

        let seenDue = projection.cachedQueues(catalogue: catalogue, now: due, dailyGoal: 5, calendar: utc, selection: .init())
        XCTAssertEqual(seenDue.value.due.map(\.id), [event.sentenceID])
        let rollback = projection.cachedQueues(catalogue: catalogue, now: due.addingTimeInterval(-0.001), dailyGoal: 5,
                                               calendar: utc, selection: .init())
        XCTAssertFalse(rollback.reused)
        XCTAssertTrue(rollback.value.due.isEmpty)
        try projection.apply([ReviewEvent(id: "new", sentenceID: cards[1].id, at: day, rating: .good)])
        let committed = projection.cachedQueues(catalogue: catalogue, now: due, dailyGoal: 5, calendar: utc, selection: .init())
        XCTAssertFalse(committed.reused)
        XCTAssertEqual(committed.value.totalLearned, 2)
    }

    func testProjectionPreflightFailurePreservesAllStatesAndCache() throws {
        let cards = Array(try Deck.bundled().cards.prefix(4))
        let catalogue = StudyCatalogue(cards)
        let baseline = cards.enumerated().map { ReviewEvent(id: "old-\($0.offset)", sentenceID: $0.element.id, at: day, rating: .good) }
        let batch = cards.enumerated().map { index, card in
            ReviewEvent(id: "added-\(index)", sentenceID: card.id,
                        at: day.addingTimeInterval(index.isMultiple(of: 2) ? -3_600 : 3_600), rating: .easy)
        }
        let now = day.addingTimeInterval(7_200)
        let expected = try StudySchedule.queues(cards: cards, events: baseline + batch, now: now)
        let original = try StudySchedule.queues(cards: cards, events: baseline, now: now)
        for order in [batch, Array(batch.reversed())] {
            for failAt in 1...6 {
                var projection = try StudyProjection(events: baseline)
                let seed = projection.cachedQueues(catalogue: catalogue, now: now, dailyGoal: 5, calendar: .current, selection: .init())
                assertSameQueue(seed.value, original)
                var calls = 0
                XCTAssertThrowsError(try projection.apply(order) { card, event in
                    calls += 1
                    if calls == failAt { throw StoreError.invalidRecord }
                    return try StudySchedule.review(card, event: event)
                })
                XCTAssertEqual(calls, failAt)
                let unchanged = projection.cachedQueues(catalogue: catalogue, now: now, dailyGoal: 5, calendar: .current, selection: .init())
                XCTAssertTrue(unchanged.reused)
                assertSameQueue(unchanged.value, original)
                assertSameQueue(projection.queues(catalogue: catalogue, now: now), original)
                try projection.apply(order)
                assertSameQueue(projection.queues(catalogue: catalogue, now: now), expected)
            }
        }
    }

    func testTodayReviewedOrdersChronologicallyRespectsLocalDayAndExcludesRetired() throws {
        let cards = Array(try Deck.bundled().cards.prefix(6))
        let catalogue = StudyCatalogue(cards)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: day))
        let tied = [cards[1], cards[2]].sorted { $0.id < $1.id }
        let events = [
            ReviewEvent(id: "before-midnight", sentenceID: cards[0].id,
                        at: interval.start.addingTimeInterval(-0.001), rating: .good),
            ReviewEvent(id: "after-midnight", sentenceID: cards[5].id, at: interval.end, rating: .good),
            ReviewEvent(id: "retired-today", sentenceID: "atlas.retired.ex1",
                        at: interval.start.addingTimeInterval(60), rating: .easy),
            ReviewEvent(id: "prior-day-first", sentenceID: cards[3].id,
                        at: interval.start.addingTimeInterval(-3_600), rating: .again),
            ReviewEvent(id: "re-reviewed-today", sentenceID: cards[3].id,
                        at: interval.start.addingTimeInterval(300), rating: .good),
            ReviewEvent(id: "tie-high", sentenceID: tied[1].id, at: interval.start, rating: .hard),
            ReviewEvent(id: "tie-low", sentenceID: tied[0].id, at: interval.start, rating: .good),
            ReviewEvent(id: "repeat-later", sentenceID: tied[0].id,
                        at: interval.start.addingTimeInterval(600), rating: .easy),
            ReviewEvent(id: "last-today", sentenceID: cards[4].id,
                        at: interval.end.addingTimeInterval(-0.001), rating: .good)
        ]
        let projection = try StudyProjection(events: events)
        let reviewed = projection.queues(catalogue: catalogue, now: day, calendar: calendar).todayReviewed
        XCTAssertEqual(reviewed.map(\.id), [tied[0].id, tied[1].id, cards[3].id, cards[4].id])
        let nextDay = projection.queues(catalogue: catalogue, now: interval.end, calendar: calendar).todayReviewed
        XCTAssertEqual(nextDay.map(\.id), [cards[5].id])
    }

    func testMoreNewIgnoresDailyGoalAndRespectsSelectionAndLimit() throws {
        let cards = try Deck.bundled().cards
        let catalogue = StudyCatalogue(cards)
        let selection = StudySelection(topic: "education", level: "B2")
        let matching = cards.filter(selection.includes)
        XCTAssertGreaterThan(matching.count, 5)
        let learnedEvents = matching.prefix(2).enumerated().map { index, card in
            ReviewEvent(id: "learned-\(index)", sentenceID: card.id, at: day, rating: .good)
        }
        let projection = try StudyProjection(events: learnedEvents)
        let queue = projection.queues(catalogue: catalogue, now: day, dailyGoal: 2, selection: selection)
        XCTAssertTrue(queue.new.isEmpty)
        XCTAssertEqual(queue.learnedToday, 2)

        let extra = projection.moreNew(catalogue: catalogue, selection: selection, limit: 3)
        XCTAssertEqual(extra.map(\.id), matching[2..<5].map(\.id))
        XCTAssertTrue(projection.moreNew(catalogue: catalogue, selection: selection, limit: 0).isEmpty)
        XCTAssertTrue(projection.moreNew(catalogue: catalogue, selection: selection, limit: -2).isEmpty)
        XCTAssertTrue(projection.moreNew(catalogue: catalogue, selection: .init(topic: "unmatched"), limit: 5).isEmpty)

        let smallCatalogue = StudyCatalogue(Array(matching.prefix(2)))
        XCTAssertTrue(projection.moreNew(catalogue: smallCatalogue, selection: selection, limit: 5).isEmpty)
        XCTAssertTrue(projection.moreNew(catalogue: smallCatalogue, limit: 5).isEmpty)
    }

    private func assertSameQueue(_ a: StudyQueues, _ b: StudyQueues, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.new.map(\.id), b.new.map(\.id), file: file, line: line)
        XCTAssertEqual(a.due.map(\.id), b.due.map(\.id), file: file, line: line)
        XCTAssertEqual(a.todayReviewed.map(\.id), b.todayReviewed.map(\.id), file: file, line: line)
        XCTAssertEqual(a.learnedToday, b.learnedToday, file: file, line: line)
        XCTAssertEqual(a.totalLearned, b.totalLearned, file: file, line: line)
        XCTAssertEqual(a.eligibleNew, b.eligibleNew, file: file, line: line)
        XCTAssertEqual(a.nextDue, b.nextDue, file: file, line: line)
    }
}
