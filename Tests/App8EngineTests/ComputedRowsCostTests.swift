import XCTest
@testable import App8Engine

/// Cost of a computed list built from several sources with nested map/merge, a filter whose
/// condition repeats the whole inner expression, sortBy and date functions per item.
@MainActor
final class ComputedRowsCostTests: XCTestCase {
    static let inner = "map(map(map(map(map(concat(feed, local, extra), merge(item, {'kind': item.src == 'f' ? 'a' : 'b'})), merge(item, {'days': daysUntil(item.date)})), merge(item, {'label': formatDate(item.date, 'd MMM')})), merge(item, {'soon': item.days < 7})), merge(item, {'title': item.name + ' ' + item.label}))"
    static var rows: String {
        "{{sortBy(filter(\(inner), length(filter(\(inner), item.days > -400)) > 0 && length(filter(\(inner), item.kind != '')) > 0 && item.days > -400), 'days')}}"
    }

    func makeStore(local: Int) throws -> VariableStore {
        let store = VariableStore()
        func list(_ n: Int, _ src: String) -> [[String: Any]] {
            (0..<n).map { ["id": "\(src)\($0)", "src": src, "name": "Item \($0)", "date": String(format: "2027-01-%02d", ($0 % 27) + 1)] }
        }
        try store.defineVariable(name: "feed", definition: VariableDefinition(type: .array, initialValue: list(4, "f")))
        try store.defineVariable(name: "local", definition: VariableDefinition(type: .array, initialValue: list(local, "l")))
        try store.defineVariable(name: "extra", definition: VariableDefinition(type: .array, initialValue: list(2, "x")))
        try store.defineVariable(name: "scrollY", definition: VariableDefinition(type: .number, initialValue: 0))
        try store.defineVariable(name: "rows", definition: VariableDefinition(type: .array, computed: Self.rows))
        return store
    }

    func testClockPulseRecomputesOnlyTimeReaders() throws {
        let store = try makeStore(local: 12)
        try store.defineVariable(name: "stamp", definition: VariableDefinition(type: .string, computed: "{{now()}}"))
        var sent: [String] = []
        let c = store.anyVariableChanged.sink { sent.append($0) }
        defer { c.cancel() }
        // Same day: the list that reads only the day is not computed again, nor sent.
        store.pulseClock()
        XCTAssertFalse(sent.contains("rows"), "day readers wait for a new day: \(sent)")
        XCTAssertTrue(sent.contains(DependencyExtractor.clockDependency))
        XCTAssertFalse(sent.contains(DependencyExtractor.dayDependency))
    }

    func testEqualComputedListIsNotSentOn() throws {
        let store = try makeStore(local: 3)
        var rowsSent = 0
        let c = store.anyVariableChanged.sink { if $0 == "rows" { rowsSent += 1 } }
        defer { c.cancel() }
        // A write that leaves the list as it was (same feed again) sends nothing for it.
        try store.setValue(name: "extra", value: [] as [Any])
        XCTAssertEqual(rowsSent, 1)
        try store.setValue(name: "feed", value: (store.getValue(name: "feed") as? [Any] ?? []).map { ($0 as? [String: Any]).map { d in d.merging(["note": 1]) { a, _ in a } } ?? $0 })
        XCTAssertEqual(rowsSent, 2, "the merged-in key shows in rows, so it changes")
        try store.setValue(name: "scrollY", value: 5.0)
        XCTAssertEqual(rowsSent, 2)
    }

    /// Work, not time: the parser parses each text once, and a date format makes one
    /// formatter, however many items an evaluation formats.
    func testEvaluationReusesParsesAndFormatters() throws {
        let store = try makeStore(local: 12)
        let parsed = ExpressionParser.parsed, made = ExpressionFormatters.made
        for n in 0..<5 {
            try store.setValue(name: "extra", value: (0..<n).map { ["id": "x\($0)", "src": "x", "name": "N", "date": "2027-02-01"] } as [Any])
        }
        XCTAssertEqual(ExpressionParser.parsed - parsed, 0, "the expression was parsed when it was defined")
        XCTAssertLessThanOrEqual(ExpressionFormatters.made - made, 0, "formatters made once per format, not per item")
    }
    func testNowWithTodayFollowsEveryTick() throws {
        let deps = { (e: String) in DependencyExtractor().extractDependencies(from: try! ExpressionParser().parse(e)) }
        XCTAssertTrue(deps("{{daysUntil(x) + (now() == '' ? 1 : 0)}}").contains(DependencyExtractor.clockDependency))
        XCTAssertTrue(deps("{{formatDate(now(), 'd MMM')}}").contains(DependencyExtractor.clockDependency))
        XCTAssertTrue(deps("{{daysUntil(now())}}").contains(DependencyExtractor.clockDependency))
        XCTAssertEqual(deps("{{daysUntil(x)}}"), ["x", DependencyExtractor.dayDependency])
        XCTAssertEqual(deps("{{today()}}"), [DependencyExtractor.dayDependency])
    }

    func testNewDayRecomputesDayReaders() throws {
        let store = try makeStore(local: 1)
        try store.defineVariable(name: "dayText", definition: VariableDefinition(type: .string, computed: "{{today()}}"))
        var sent: [String] = []
        let c = store.anyVariableChanged.sink { sent.append($0) }
        defer { c.cancel() }
        store.pulseClock()
        XCTAssertFalse(sent.contains(DependencyExtractor.dayDependency))
        // The next pulse on another day (a screen left open over midnight).
        store.pulseClock(at: Date().addingTimeInterval(86_400))
        XCTAssertTrue(sent.contains(DependencyExtractor.dayDependency))
        sent.removeAll()
        store.pulseClock(at: Date().addingTimeInterval(86_400))
        XCTAssertFalse(sent.contains(DependencyExtractor.dayDependency), "once per day")
    }

    func testComputedOnComputedFollows() throws {
        let store = try makeStore(local: 2)
        try store.defineVariable(name: "count", definition: VariableDefinition(type: .number, computed: "{{length(rows)}}"))
        XCTAssertEqual(store.getValue(name: "count") as? Int, 8)
        try store.setValue(name: "extra", value: [] as [Any])
        XCTAssertEqual(store.getValue(name: "count") as? Int, 6)
    }

    func testWritingTheSameValueStillSends() throws {
        let store = try makeStore(local: 0)
        var feedSent = 0
        let c = store.anyVariableChanged.sink { if $0 == "feed" { feedSent += 1 } }
        defer { c.cancel() }
        try store.setValue(name: "feed", value: store.getValue(name: "feed"))
        XCTAssertEqual(feedSent, 1, "an explicit write of an equal list keeps today's behaviour")
    }

    func testJSONEquality() {
        XCTAssertTrue(ValueEquality.equal([["a": [1, 2]], "x"] as [Any], [["a": [1, 2]], "x"] as [Any]))
        XCTAssertFalse(ValueEquality.equal([["a": [1, 2]]] as [Any], [["a": [2, 1]]] as [Any]), "order of lists")
        XCTAssertFalse(ValueEquality.equal([["a": [1, 2]]] as [Any], [["a": [1, 3]]] as [Any]), "nested change")
        XCTAssertFalse(ValueEquality.equal(1, "1"))
        XCTAssertFalse(ValueEquality.equal(true, 1))
        XCTAssertFalse(ValueEquality.equal(["a": NSNull()] as [String: Any], [:] as [String: Any]), "null against missing")
        XCTAssertTrue(ValueEquality.equal(NSNull(), nil as Any?) == false)
        XCTAssertTrue(ValueEquality.equal(2, 2.0))
    }

    func testFormatterKeyAndThreads() {
        let de = ExpressionFormatters.date(format: "d MMM", locale: Locale(identifier: "de_DE"))
        let en = ExpressionFormatters.date(format: "d MMM", locale: Locale(identifier: "en_US"))
        XCTAssertFalse(de === en)
        XCTAssertFalse(ExpressionFormatters.date(format: "d MMM", locale: nil, timeZone: TimeZone(identifier: "UTC")!) === ExpressionFormatters.date(format: "d MMM", locale: nil, timeZone: TimeZone(identifier: "Asia/Tokyo")!))
        XCTAssertFalse(ExpressionFormatters.date(format: "d MMM", locale: Locale(identifier: "en_US@calendar=buddhist")) === en)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let expected = en.string(from: date)
        var results = [String](repeating: "", count: 200)
        results.withUnsafeMutableBufferPointer { buffer in
            let base = buffer.baseAddress!
            DispatchQueue.concurrentPerform(iterations: 200) { i in
                base[i] = ExpressionFormatters.date(format: "d MMM", locale: Locale(identifier: "en_US")).string(from: date)
            }
        }
        XCTAssertTrue(results.allSatisfy { $0 == expected })
    }
}
