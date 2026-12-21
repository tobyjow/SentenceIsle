import Foundation

let deck = try JSONDecoder().decode(Deck.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let start = ContinuousClock.now
#if !BEFORE
let catalogue = StudyCatalogue(deck.cards)
print("index setup: \(start.duration(to: .now))")
#endif

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(secondsFromGMT: 0)!
let now = Date(timeIntervalSince1970: 1_798_000_000)
let choices: [StudySelection] = [.init(), .init(topic: "education", level: "B2"), .init(topic: "unmatched")]
var checksum = 0

@inline(never)
func get(_ p: StudyProjection, _ selection: StudySelection, _ when: Date) -> Int {
    #if BEFORE
    let q = p.queues(cards: deck.cards, now: when, calendar: calendar, selection: selection)
    let next = p.nextDue(after: when)
    #else
    let q = p.queues(catalogue: catalogue, now: when, calendar: calendar, selection: selection)
    let next = q.nextDue
    #endif
    return q.eligibleNew &+ (q.learnedToday * 3) &+ (q.totalLearned * 5) &+ (q.due.first?.id.utf8.count ?? 0)
        &+ q.due.count &+ (q.new.first?.id.utf8.count ?? 0) &+ Int(next?.timeIntervalSince1970 ?? 0)
}

for n in [0, 20, 100, 1000, 7000] {
    let events = deck.cards.prefix(n).enumerated().map { index, card in
        ReviewEvent(id: "bench-\(index)", sentenceID: card.id, at: now.addingTimeInterval(-Double(index % 9) * 3_600),
                    rating: RecallRating.allCases[index % 4])
    }
    let projection = try StudyProjection(events: events)
    for (label, selection) in zip(["all", "filtered", "missing"], choices) {
        for i in 0..<10 { checksum &+= get(projection, selection, now.addingTimeInterval(Double(i))) }
        let samples = (0..<21).map { _ in
            let t0 = ContinuousClock.now
            for i in 0..<30 { checksum &+= get(projection, selection, now.addingTimeInterval(Double(i))) }
            let d = t0.duration(to: .now).components
            return (Double(d.seconds) * 1e6 + Double(d.attoseconds) / 1e12) / 30
        }.sorted()
        print("\(n) \(label): \(String(format: "%.3f", samples[10])) µs p50; \(String(format: "%.3f", samples[19])) µs p95")
    }
}
print("checksum \(checksum)")
