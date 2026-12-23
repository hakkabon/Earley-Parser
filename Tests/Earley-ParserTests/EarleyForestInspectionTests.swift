import Grammar
import Parser
import Testing
@testable import Earley_Parser

@Suite("Forest-derived Earley inspection")
struct EarleyForestInspectionTests {
    @Test func exportedNodeOrderLabelsAndCountUnitsArePreserved() {
        let forest = ParseForestSnapshot(nodes: [
            .init(id: "s", kind: .symbol, label: "Root", leftExtent: 0, rightExtent: 2),
            .init(id: "t", kind: .token, label: "a", leftExtent: 0, rightExtent: 1),
            .init(id: "i", kind: .intermediate, productionID: .init(rawValue: "rule42"),
                  position: 2, leftExtent: 1, rightExtent: 2),
            .init(id: "p", kind: .packed, leftExtent: 0, rightExtent: 2),
        ], edges: [], roots: ["s"], ambiguityNodes: ["s"])
        let view = EarleyForestInspection(forest: forest, accepted: true,
            tokenCount: 2, bsrEntryCount: 11, startSymbol: "Root")
        #expect(view.trace.map(\.action) == [.predict, .scan, .complete, .complete, .accept])
        #expect(view.trace.map(\.id) == [0, 1, 2, 3, 4])
        // A right extent of 2 before one of 1 demonstrates forest order, not
        // chronological execution order. Nothing re-sorts these display rows.
        #expect(view.trace.map(\.chartIndex) == [2, 1, 2, 2, 2])
        #expect(view.trace.map(\.production) == ["Root", "a", "rule42", "packed", "Root"])
        #expect(view.trace.map(\.dot) == [0, 0, 2, 0, 0])
        #expect(view.trace.map(\.origin) == [0, 0, 1, 0, 0])
        #expect(view.accepted && view.acceptedTokenCount == 2)
        #expect(view.bsrEntryCount == 11 && view.forestNodeCount == 4 && view.displayEventCount == 5)
        #expect(view.forest == forest && view.forest?.isAmbiguous == true)
    }

    struct Fixture: Sendable {
        let grammar: String
        let source: String
        let tokenCount: Int
        let accepted: Bool
        let ambiguous: Bool
    }
    static let fixtures = [
        Fixture(grammar: "Root ::= 'a' 'b'", source: "a b", tokenCount: 2, accepted: true, ambiguous: false),
        Fixture(grammar: "Root ::= 'a' 'b'", source: "a", tokenCount: 1, accepted: false, ambiguous: false),
        Fixture(grammar: "Root ::= ''", source: "", tokenCount: 0, accepted: true, ambiguous: false),
        Fixture(grammar: "Root ::= Root Root | 'a'", source: "a a a", tokenCount: 3, accepted: true, ambiguous: true),
    ]

    @Test(arguments: fixtures)
    func nativeAcceptanceAmbiguityAndNullableForestsRemainUnchanged(_ fixture: Fixture) throws {
        let grammar = try Grammar(bnf: fixture.grammar, start: "Root")
        let result = try EarleyParser(grammar: grammar).parse(fixture.source)
        let view = try EarleyForestInspection(result, tokenCount: fixture.tokenCount, startSymbol: grammar.start.name)
        #expect(view.accepted == fixture.accepted)
        #expect(view.acceptedTokenCount == (fixture.accepted ? fixture.tokenCount : 0))
        #expect(view.bsrEntryCount == result.bsr.count)
        #expect(view.forest == (try result.sppfGraph?.portableSnapshot()))
        #expect(view.forestNodeCount == (view.forest?.nodes.count ?? 0))
        #expect(!view.trace.contains { $0.action == .reuse })
        if fixture.accepted {
            #expect(view.forest?.isAmbiguous == fixture.ambiguous)
            #expect(view.trace.last?.action == .accept && view.trace.last?.production == "Root")
            #expect(view.displayEventCount == view.forestNodeCount + 1)
        } else {
            #expect(view.forest == nil && view.trace.isEmpty)
        }
    }

    @Test func nilAndEmptyForestsKeepDistinctDisplaySemantics() throws {
        let result = Parser.ParseResult<NodeLabel>(isSuccessful: true, bsr: [], sppfGraph: nil)
        let absent = try EarleyForestInspection(result, tokenCount: 7, startSymbol: "Root")
        #expect(absent.accepted && absent.acceptedTokenCount == 7)
        #expect(absent.trace.isEmpty && absent.forestNodeCount == 0 && absent.bsrEntryCount == 0)
        let empty = EarleyForestInspection(forest: .init(nodes: [], edges: [], roots: [], ambiguityNodes: []),
            accepted: true, tokenCount: 0, bsrEntryCount: 0, startSymbol: "Empty")
        #expect(empty.trace == [.init(id: 0, action: .accept, chartIndex: 0, production: "Empty", dot: 0, origin: 0)])
        #expect(empty.forestNodeCount == 0 && empty.displayEventCount == 1)
    }

    @Test func resumedRowsKeepNativeFactsSeparateFromDisplayMarkers() throws {
        let grammar = try Grammar(bnf: "Root ::= 'a' 'b'", start: "Root")
        let session = EarleyIncrementalSession(grammar: grammar)
        _ = try session.parse("a b")
        let warm = try session.parse("a b")
        let view = try EarleyForestInspection(warm, tokenCount: 2, startSymbol: "Root")
        let cold = try EarleyForestInspection(EarleyParser(grammar: grammar).parse("a b"),
                                              tokenCount: 2, startSymbol: "Root")
        #expect(warm.reusedChartColumnCount == 3)
        #expect(view.trace.first == .init(id: -1, action: .reuse, chartIndex: 2,
            production: "native Earley chart prefix", dot: 0, origin: 0))
        #expect(Array(view.trace.dropFirst()) == cold.trace)
        #expect(view.bsrEntryCount == cold.bsrEntryCount && view.forest == cold.forest)
        #expect(view.displayEventCount == cold.displayEventCount + 1)
        let rejected = try session.parse("a")
        let failed = try EarleyForestInspection(rejected, tokenCount: 1, startSymbol: "Root")
        #expect(!failed.accepted && failed.acceptedTokenCount == 0 && failed.forest == nil)
        #expect(failed.bsrEntryCount == rejected.result.bsr.count)
        #expect(failed.trace.count == 1 && failed.trace.first?.action == .reuse)
        session.reset()
        #expect(try EarleyForestInspection(session.parse("a b"), tokenCount: 2,
            startSymbol: "Root").trace.contains { $0.action == .reuse } == false)
    }
}
