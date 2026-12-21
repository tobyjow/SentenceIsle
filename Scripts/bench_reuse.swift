import Foundation

func sample(_ body: () throws -> Int) rethrows -> (Double, Int) {
    let start = DispatchTime.now().uptimeNanoseconds
    let result = try body()
    return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6, result)
}
func median(_ x: [Double]) -> Double { x.sorted()[x.count / 2] }
let deck = try JSONDecoder().decode(Deck.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
let catalogue = StudyCatalogue(deck.cards)
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(secondsFromGMT: 0)!
let now = Date(timeIntervalSince1970: 1_800_014_400)
let denseData = deck.cards.prefix(7_000).enumerated().map {
    ReviewEvent(id: "dense-\($0.offset)", sentenceID: $0.element.id, at: now.addingTimeInterval(-86_400), rating: .again)
}
var dense = try StudyProjection(events: denseData)
func query() -> StudyQueues {
    #if NEW
    return dense.cachedQueues(catalogue: catalogue, now: now, dailyGoal: 5, calendar: calendar, selection: .init()).value
    #else
    return dense.queues(catalogue: catalogue, now: now, dailyGoal: 5, calendar: calendar)
    #endif
}
print("Initial dense \(query().due.count) due")
var q: [Double] = []
var checksum = 0
for _ in 0..<7 {
    let (elapsed, result) = sample {
        var count = 0
        for _ in 0..<50 {
            let output = query()
            count += output.due.count + output.eligibleNew + output.totalLearned
        }
        return count
    }
    q.append(elapsed)
    checksum += result
}
print("dense warm x50 median_ms \(median(q)) sum \(checksum) raw \(q)")
let id = deck.cards[0].id
let hot = (0..<50_000).map {
    ReviewEvent(id: "old-\($0)", sentenceID: id, at: now.addingTimeInterval(Double($0) * 60 - 4_000_000), rating: .again)
}
let adds = (0..<500).map {
    ReviewEvent(id: "new-\($0)", sentenceID: id, at: now.addingTimeInterval(Double($0) * 60 - 1_000_000), rating: .again)
}
var a: [Double] = []
for _ in 0..<7 {
    var projection = try StudyProjection(events: hot)
    let (elapsed, result) = try sample {
        for event in adds { try projection.apply([event]) }
        return Int(projection.dueDate(for: id)!.timeIntervalSince1970)
    }
    a.append(elapsed)
    checksum += result
}
print("50k same-card history, 500 individual appends median_ms \(median(a)) sum \(checksum) raw \(a)")
