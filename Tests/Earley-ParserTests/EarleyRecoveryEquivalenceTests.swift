import Foundation
import Grammar
import Lexer
import Parser
import Testing
@testable import Earley_Parser

struct EarleyRecoveryEquivalenceTests {
    @Test(arguments: ["begin name .", "begin + end .", "begin name end", "begin name ; end ."])
    func recoveryMatchesUnfilteredFullParseSearch(source: String) throws {
        let grammar = try Grammar(bnf: #"<program> ::= "begin" "name" ";" "end" ".""#, start: "program")
        try compare(grammar, source, candidates: [";", "end", "."])
    }

    @Test func patternTerminalsUseScannerMatchingRatherThanEquality() throws {
        let root = NonTerminal(name: "program")
        let grammar = Grammar(productions: [.init(goal: root, rule: [
            .terminal("begin"),
            .terminal(.regularExpression(expression: try NSRegularExpression(pattern: "^[a-z]+$"))),
            .terminal(";"), .terminal(.characterRange(range: "a"..."z")),
            .terminal(.stringList(list: ["end", "stop"])), .terminal(".")])],
            start: root, lexicalTokens: [:])
        try compare(grammar, "begin word x end .", candidates: [";"])
        try compare(grammar, "begin word ; x .", candidates: ["end"])
    }

    @Test func nullableAndAmbiguousGrammarKeepTheSameRepair() throws {
        let nullable = try Grammar(bnf: """
        <program> ::= <optional> <names> "end" "."
        <optional> ::= "prefix" | ""
        <names> ::= "name" <names> | ""
        """, start: "program")
        try compare(nullable, "name name .", candidates: ["end"])
        let ambiguous = try Grammar(bnf: """
        <program> ::= <E> ";"
        <E> ::= <E> "+" <E> | "id"
        """, start: "program")
        try compare(ambiguous, "id + id + id", candidates: [";"])
    }

    @Test func impossibleCandidatesStillConsumeTheSameBudget() throws {
        let grammar = try Grammar(bnf: #"<program> ::= "begin" "name" ";" "end" ".""#, start: "program")
        try compare(grammar, "noise noise .", candidates: [";", "end"], limit: 3)
    }

    @Test func advancedItemsRetainLawfulProductionHashing() throws {
        let grammar = try Grammar(bnf: #"<program> ::= "begin" "name" ";" "end" ".""#, start: "program")
        let production = try #require(grammar.productions.first)
        var item = ParseStateItem(production: production, productionPosition: 0, startTokenIndex: 3)
        for position in 0...production.rule.count {
            let direct = ParseStateItem(production: production, productionPosition: position, startTokenIndex: 3)
            #expect(item == direct)
            #expect(item.hashValue == direct.hashValue)
            #expect(Set([item, direct]).count == 1)
            item = item.advanced()
        }
    }

    @Test func recoveryProbeRetainsTheOriginalChartWithoutASecondPass() throws {
        let grammar = try Grammar(bnf: #"<program> ::= "begin" "name" ";" "end" ".""#, start: "program")
        let parser = EarleyParser(grammar: grammar)
        for source in ["begin name ; end .", "begin name ; .", "begin name ; end"] {
            let stream = TokenizerStream(source: source, symbols: [";", "."], keywords: [])
            let original = try parser.prefixRecognition(after: stream)
            let probe = try parser.recoveryProbe(stream: stream)
            #expect(probe.prefix.states == original.states)
            #expect(probe.prefix.expected == original.expected)
            #expect(probe.prefix.consumed == original.consumed)
            #expect((probe.result != nil) == original.accepted)
            if let accepted = probe.result {
                #expect(try accepted.sppfGraph?.portableSnapshot() == parser.parse(stream: stream).sppfGraph?.portableSnapshot())
            }
        }
    }

    private func compare(_ grammar: Grammar, _ source: String, candidates: [Terminal], limit: Int = 500) throws {
        let parser = EarleyParser(grammar: grammar)
        let stream = TokenizerStream(source: source, symbols: [";", ".", "+"], keywords: [])
        let policy = GeneralizedRecoveryPolicy(maximumEditCost: 2, maximumExploredStates: limit)
        // Independent oracle: the original search enumerates every candidate
        // and asks for a complete parse, independently of the recovery recognition closure.
        // Exact scripts and work budgets must agree, including failed states
        // that need a second edit before they can become a valid repair.
        let oracle = GeneralizedRecoverySearch<Terminal>().recover(
            try stream.terminals().map(\.terminal), insertionCandidates: candidates, policy: policy) { tokens in
                (try? parser.parse(stream: OracleStream(source: source, tokens: tokens)).isSuccessful) == true
            }
        let result = try parser.parseRecovering(stream: stream, insertionCandidates: candidates, policy: policy)
        let actual: [GeneralizedRepairEdit<Terminal>] = result.recoveryEdits.compactMap {
            switch $0 {
            case .insert(let terminal, let index): return .insert(terminal, at: index)
            case .delete(let terminal, let index): return .delete(terminal, at: index)
            case .skip: return nil
            }
        }
        #expect(actual.count == result.recoveryEdits.count)
        #expect(actual == oracle.edits)
        #expect(result.exploredStates == oracle.exploredStates)
        #expect(result.reachedSearchLimit == oracle.reachedSearchLimit)
        #expect((result.parseResult?.isSuccessful == true) == (oracle.repairedInput != nil))
        if result.status == .recovered {
            #expect(result.parseResult?.sppfGraph != nil)
            #expect(result.sourceMap != nil)
        }
    }
}

private struct OracleStream: TokenStream {
    let source: String
    let tokens: [Terminal]
    var count: Int { tokens.count }
    func terminal(at position: Int) -> (terminal: Terminal, range: Range<String.Index>) {
        (tokens[position], source.startIndex..<source.startIndex)
    }
}
