import Foundation
import FSRS

struct Deck: Decodable {
    let revision: String
    let groups: [LessonScene]
    let cards: [Sentence]

    private enum CodingKeys: String, CodingKey { case revision, groups }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        revision = try data.decode(String.self, forKey: .revision)
        groups = try data.decode([LessonScene].self, forKey: .groups)
        cards = groups.flatMap(\.cards)
        guard Set(cards.map(\.id)).count == cards.count else {
            throw DecodingError.dataCorruptedError(forKey: .groups, in: data, debugDescription: "Duplicate sentence ID")
        }
    }

    static func bundled() throws -> Deck {
        let file = Bundle.main.bundleURL.appendingPathComponent("Content/deck.json")
        return try JSONDecoder().decode(Deck.self, from: Data(contentsOf: file))
    }
}

struct LessonScene: Decodable, Identifiable {
    let id: String
    let cards: [Sentence]
}

enum ReviewCue: Equatable {
    case chinese, audio

    func prompt(for card: Sentence) -> String? {
        self == .audio ? nil : card.zh
    }
}

struct StudySelection: Hashable {
    static let levels = ["A1", "A2", "B1", "B2", "C1", "C2"]
    var topic = ""
    var level = ""

    func includes(_ card: Sentence) -> Bool {
        (topic.isEmpty || card.topic == topic) && (level.isEmpty || card.level == level)
    }
}

struct Sentence: Decodable, Identifiable, Hashable {
    let id: String
    let key: String
    let en: String
    let zh: String
    let level: String
    let focus: String
    let topic: String?

    var topicLabel: String? { topic.flatMap { Self.topicLabels[$0] } }

    static let topicLabels = [
        "arts": "艺术", "city": "城市", "daily": "日常", "economy": "经济",
        "education": "教育", "emotion": "情绪", "environment": "环境", "government": "公共事务",
        "health": "健康", "history": "历史", "media": "媒体", "nature": "自然",
        "science": "科学", "society": "社会", "sport": "体育", "technology": "科技",
        "thinking": "思考", "travel": "旅行", "work": "职场"
    ]

    func media(_ type: String) -> URL {
        Bundle.main.bundleURL.appendingPathComponent("Content/Media/\(key).\(type)")
    }
}

enum RecallRating: Int, Codable, CaseIterable {
    case again = 1, hard, good, easy

    var label: String {
        switch self {
        case .again: "忘了"
        case .hard: "困难"
        case .good: "记得"
        case .easy: "轻松"
        }
    }

    var grade: Rating {
        switch self {
        case .again: .again
        case .hard: .hard
        case .good: .good
        case .easy: .easy
        }
    }
}

struct ReviewEvent: Codable, Equatable {
    let id: String
    let sentenceID: String
    let timestamp: Int64
    let rating: RecallRating

    init(id: String = UUID().uuidString.lowercased(), sentenceID: String, at: Date, rating: RecallRating) {
        self.init(id: id, sentenceID: sentenceID, timestamp: Int64((at.timeIntervalSince1970 * 1000).rounded()),
                  rating: rating)
    }

    init(id: String, sentenceID: String, timestamp: Int64, rating: RecallRating) {
        self.id = id
        self.sentenceID = sentenceID
        self.timestamp = timestamp
        self.rating = rating
    }

    static func precedes(_ left: Self, _ right: Self) -> Bool {
        if left.timestamp != right.timestamp { return left.timestamp < right.timestamp }
        return left.id.utf8.lexicographicallyPrecedes(right.id.utf8)
    }

    var isValid: Bool {
        (0...4_102_444_800_000).contains(timestamp) && Self.validKey(id) && Self.validKey(sentenceID)
    }

    private static func validKey(_ key: String) -> Bool {
        (1...256).contains(key.utf8.count) && key.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) ||
            $0 == 45 || $0 == 46 || $0 == 95
        }
    }

    var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1000) }
}

struct StudyQueues {
    var new: [Sentence] = []
    var due: [Sentence] = []
    var todayReviewed: [Sentence] = []
    var learnedToday = 0
    var totalLearned = 0
    var eligibleNew = 0
    var nextDue: Date?
}

final class StudyCatalogue: Equatable, Sendable {
    static func == (left: StudyCatalogue, right: StudyCatalogue) -> Bool { left === right }
    let cards: [Sentence]
    let byID: [String: Int]
    private let scopes: [StudySelection: [Int]]

    init(_ cards: [Sentence]) {
        self.cards = cards
        byID = Dictionary(cards.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var scopes: [StudySelection: [Int]] = [:]
        for (index, card) in cards.enumerated() {
            if !card.level.isEmpty { scopes[.init(level: card.level), default: []].append(index) }
            if let topic = card.topic, !topic.isEmpty {
                scopes[.init(topic: topic), default: []].append(index)
                if !card.level.isEmpty {
                    scopes[.init(topic: topic, level: card.level), default: []].append(index)
                }
            }
        }
        self.scopes = scopes
    }

    func indices(for selection: StudySelection) -> [Int]? {
        scopes[selection]
    }
}

enum StudySchedule {
    static let defaultDailyGoal = 5
    static let dailyGoalRange = 1...20
    static func goal(_ value: Int) -> Int { min(dailyGoalRange.upperBound, max(dailyGoalRange.lowerBound, value)) }

    static let scheduler = FSRS(parameters: .init(w: FSRSDefaults.defaultWv6, enableFuzz: false))

    static func review(_ prior: Card?, event: ReviewEvent) throws -> Card {
        let card = prior ?? FSRSDefaults().createEmptyCard(now: event.date)
        return try scheduler.next(card: card, now: event.date, grade: event.rating.grade).card
    }

}

struct StudyProjection {
    private struct History {
        var events: [ReviewEvent] = []
        var state: Card?
    }

    private struct QueueKey: Equatable {
        let catalogue: StudyCatalogue
        let goal: Int
        let calendar: Calendar
        let selection: StudySelection
    }

    private var histories: [String: History] = [:]
    private var cached: (key: QueueKey, observedAt: Date, expiresAt: Date, value: StudyQueues)?

    init(events: [ReviewEvent] = []) throws { try apply(events) }

    mutating func apply(_ events: [ReviewEvent],
                        step: (Card?, ReviewEvent) throws -> Card = StudySchedule.review) throws {
        guard !events.isEmpty else { return }
        var staged: [(id: String, events: [ReviewEvent], state: Card?, replaces: Bool)] = []
        for (id, added) in Dictionary(grouping: events, by: \.sentenceID) {
            var sorted = added.sorted(by: ReviewEvent.precedes)
            let prior = histories[id]
            let late = prior?.events.last.map { ReviewEvent.precedes(sorted[0], $0) } ?? false
            if late, let prior {
                sorted += prior.events
                sorted.sort(by: ReviewEvent.precedes)
            }
            let state = try sorted.reduce(late ? nil : prior?.state) { try step($0, $1) }
            staged.append((id, sorted, state, late))
        }
        for update in staged {
            if update.replaces {
                histories[update.id] = History(events: update.events, state: update.state)
            } else {
                histories[update.id, default: History()].events.append(contentsOf: update.events)
                histories[update.id, default: History()].state = update.state
            }
        }
        cached = nil
    }

    mutating func cachedQueues(catalogue: StudyCatalogue, now: Date, dailyGoal: Int,
                               calendar: Calendar, selection: StudySelection) -> (value: StudyQueues, reused: Bool) {
        let key = QueueKey(catalogue: catalogue, goal: StudySchedule.goal(dailyGoal),
                           calendar: calendar, selection: selection)
        if let cached, cached.key == key, cached.observedAt <= now, now < cached.expiresAt {
            return (cached.value, true)
        }
        let day = calendar.dateInterval(of: .day, for: now)
        let value = queues(catalogue: catalogue, now: now, dailyGoal: key.goal, calendar: calendar,
                           selection: selection, day: day)
        cached = day.map { (key, now, min($0.end, value.nextDue ?? $0.end), value) }
        return (value, false)
    }

    func dueDate(for sentenceID: String) -> Date? { histories[sentenceID]?.state?.due }

    func queues(catalogue: StudyCatalogue, now: Date, dailyGoal: Int = StudySchedule.defaultDailyGoal,
                calendar: Calendar = .current, selection: StudySelection = .init()) -> StudyQueues {
        queues(catalogue: catalogue, now: now, dailyGoal: dailyGoal, calendar: calendar,
               selection: selection, day: calendar.dateInterval(of: .day, for: now))
    }

    private func queues(catalogue: StudyCatalogue, now: Date, dailyGoal: Int, calendar: Calendar,
                        selection: StudySelection, day: DateInterval?) -> StudyQueues {
        let goal = StudySchedule.goal(dailyGoal)
        let allTopics = selection == StudySelection()
        let scoped = catalogue.indices(for: selection) ?? []
        var eligibleNew = allTopics ? catalogue.cards.count : scoped.count
        var learnedToday = 0
        var totalLearned = 0
        var due: [(Sentence, Date)] = []
        var todayReviewed: [(Sentence, Int64)] = []
        var nextDue: Date?
        func inToday(_ date: Date) -> Bool {
            day.map { $0.start <= date && date < $0.end } ?? calendar.isDate(date, inSameDayAs: now)
        }
        for (id, history) in histories {
            guard let index = catalogue.byID[id], let firstEvent = history.events.first else { continue }
            let card = catalogue.cards[index]
            let first = firstEvent.date
            totalLearned += 1
            if selection.includes(card) { eligibleNew -= 1 }
            if inToday(first) {
                learnedToday += 1
                todayReviewed.append((card, firstEvent.timestamp))
            } else if let last = history.events.last?.date,
                      day.map({ last >= $0.start }) ?? true,
                      let firstToday = history.events.first(where: { inToday($0.date) }) {
                todayReviewed.append((card, firstToday.timestamp))
            }
            if let date = history.state?.due {
                if date <= now {
                    due.append((card, date))
                } else if nextDue.map({ date < $0 }) ?? true {
                    nextDue = date
                }
            }
        }

        let limit = min(eligibleNew, max(0, goal - learnedToday))
        let new = moreNew(catalogue: catalogue, selection: selection, limit: limit)
        due.sort { a, b in a.1 == b.1 ? a.0.id < b.0.id : a.1 < b.1 }
        todayReviewed.sort { a, b in a.1 == b.1 ? a.0.id < b.0.id : a.1 < b.1 }
        return StudyQueues(new: new, due: due.map(\.0), todayReviewed: todayReviewed.map(\.0),
                           learnedToday: learnedToday, totalLearned: totalLearned,
                           eligibleNew: eligibleNew, nextDue: nextDue)
    }

    func moreNew(catalogue: StudyCatalogue, selection: StudySelection = .init(),
                 limit: Int = StudySchedule.defaultDailyGoal) -> [Sentence] {
        let count = max(0, limit)
        guard count > 0 else { return [] }
        if selection == StudySelection() {
            return Array(catalogue.cards.lazy.filter { histories[$0.id] == nil }.prefix(count))
        }
        let scoped = catalogue.indices(for: selection) ?? []
        return Array(scoped.lazy.map { catalogue.cards[$0] }.filter { histories[$0.id] == nil }.prefix(count))
    }
}
