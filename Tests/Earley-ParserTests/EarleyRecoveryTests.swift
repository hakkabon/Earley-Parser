import Foundation
import Earley_Parser
import Grammar
import Parser
import Testing

@Suite("Generalized recovery")
struct EarleyRecoveryTests {
    private let grammar = try! Grammar(
        bnf: #"<program> ::= "begin" "name" ";" "end" ".""#,
        start: "program"
    )

    @Test("Accepted input does not invent repairs")
    func accepted() throws {
        let result = try EarleyParser(grammar: grammar).parseRecovering(
            "begin name ; end .", insertionCandidates: [";", "."]
        )

        #expect(result.status == .accepted)
        #expect(result.recoveryEdits.isEmpty)
        #expect(result.sourceMap?.tokens.map(\.originalTokenIndex) == [0, 1, 2, 3, 4])
        #expect(result.parseResult?.isSuccessful == true)
    }

    @Test("Two insertions produce a real recovered SPPF")
    func insertsMissingPunctuation() throws {
        let result = try EarleyParser(grammar: grammar).parseRecovering(
            "begin name end",
            insertionCandidates: [";", "."],
            policy: .init(maximumEditCost: 2, maximumExploredStates: 100)
        )

        #expect(result.status == .recovered)
        #expect(result.recoveryEdits.count == 2)
        #expect(result.diagnostics.map(\.reason) == [.missingToken, .missingToken])
        #expect(result.parseResult?.isSuccessful == true)
        #expect(result.parseResult?.sppfGraph != nil)
        let map = try #require(result.sourceMap)
        #expect(map.tokens.map(\.originalTokenIndex) == [0, 1, nil, 2, nil])
        #expect(map.tokens[2].range.length == 0)
        #expect(map.tokens[4].range.location == "begin name end".utf16.count)
        let snapshot = try result.parseResult?.sppfGraph?.portableSnapshot()
        let forest = try #require(snapshot)
        for node in forest.nodes {
            #expect(map.sourceRange(leftExtent: node.leftExtent, rightExtent: node.rightExtent) != nil)
        }
    }

    @Test("Budget exhaustion rejects and remains finite")
    func rejectsAtBudget() throws {
        let result = try EarleyParser(grammar: grammar).parseRecovering(
            "noise noise noise",
            insertionCandidates: [";", "."],
            policy: .init(maximumEditCost: 3, maximumExploredStates: 3)
        )

        #expect(result.status == .rejected)
        #expect(result.reachedSearchLimit)
        #expect(result.sourceMap == nil)
        #expect(result.exploredStates == 3)
    }

    @Test func unrepairedErrorUsesTheFirstFailingTokenAndNativeExpectations() throws {
        let source = "begin name + end ."
        let result = try EarleyParser(grammar: grammar).parseRecovering(source,
            insertionCandidates: [";"], policy: .init(maximumEditCost: 0))
        let issue = try #require(result.diagnostics.first)
        #expect(issue.reason == .unexpectedToken)
        #expect(NSRange(try #require(issue.range), in: source) == (source as NSString).range(of: "+"))
        #expect(issue.expected == [Terminal(string: ";")])
        #expect(issue.found == Terminal(string: "+"))
        #expect(result.reusedRecognitionColumns >= 3)
        let eof = try EarleyParser(grammar: grammar).parseRecovering("begin name",
            policy: .init(maximumEditCost: 0))
        #expect(eof.diagnostics.first?.reason == .prematureEndOfInput)
        #expect(eof.diagnostics.first?.range?.isEmpty == true)
    }

    @Test func recoveryPrefixReuseDoesNotChangeMinimumEditSearch() throws {
        // A repair before the first failure must still be considered. The
        // cache changes recognition work, never the search's candidate space.
        let parser = EarleyParser(grammar: grammar)
        let result = try parser.parseRecovering("begin name + end .",
            insertionCandidates: [";"], policy: .init(maximumEditCost: 2, maximumExploredStates: 500))
        #expect(result.status == .recovered)
        #expect(result.recoveryEdits.count == 2)
        #expect(result.reusedRecognitionColumns > result.exploredStates)
        #expect(result.parseResult?.isSuccessful == true)
        #expect(try parser.parse("begin name ; end .").isSuccessful)
    }

    @Test("Deletion and insertion share original-source diagnostic coordinates")
    func mixedRepairsMapSurvivingTokens() throws {
        let source = "begin name + end ."
        let result = try EarleyParser(grammar: grammar).parseRecovering(source,
            insertionCandidates: [";"],
            policy: .init(maximumEditCost: 2, maximumExploredStates: 500))
        #expect(result.status == .recovered)
        let map = try #require(result.sourceMap)
        #expect(map.tokens.map(\.originalTokenIndex) == [0, 1, nil, 3, 4])
        #expect(map.editRanges.count == result.diagnostics.count)
        for (range, diagnostic) in zip(map.editRanges, result.diagnostics) {
            let original = NSRange(try #require(diagnostic.range), in: source)
            #expect(range.location == original.location)
            #expect(range.length == original.length)
        }
    }

    @Test("Recovery resumes the retained minimum-edit search")
    func resumesSearch() throws {
        let session = GeneralizedRecoverySearchSession<Terminal>()
        let limited = try EarleyParser(grammar: grammar).parseRecovering(
            "begin name end", insertionCandidates: [";", "."],
            policy: .init(maximumEditCost: 2, maximumExploredStates: 3),
            searchSession: session)
        #expect(limited.reachedSearchLimit)

        let resumed = try EarleyParser(grammar: grammar).parseRecovering(
            "begin name end", insertionCandidates: [";", "."],
            policy: .init(maximumEditCost: 2, maximumExploredStates: 100),
            searchSession: session)
        #expect(resumed.status == .recovered)
        #expect(resumed.quality.editCost == 2)
        #expect(resumed.quality.resumedStates == 3)
        // A retained search caches terminal edits, not document positions.
        // Reusing it for relocated source must rebuild source mapping evidence.
        let relocatedSource = "  begin   name    end  "
        let relocated = try EarleyParser(grammar: grammar).parseRecovering(
            relocatedSource, insertionCandidates: [";", "."],
            policy: .init(maximumEditCost: 2, maximumExploredStates: 100),
            searchSession: session)
        #expect(relocated.status == .recovered)
        #expect(relocated.sourceMap?.tokens.first?.range.location == 2)
        #expect(relocated.sourceMap?.tokens.last?.range.location == relocatedSource.utf16.count)
    }
}
