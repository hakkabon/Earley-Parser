import Foundation
import Earley_Parser
import Grammar
import Lexer
import Testing

struct EarleySyntaxContinuationTests {
    private let grammar = try! Grammar(bnf: """
    <program> ::= "head" <decls> <routines> <body> "."
    <decls> ::= "var" <name> ";" <more> | ""
    <more> ::= <name> ";" <more> | ""
    <routines> ::= "proc" <body> ";" | ""
    <body> ::= "begin" <use> "end"
    <use> ::= "use" <name> | ""
    <name> ::= "name"
    """, start: "program")
    private let source = "head proc begin end ; var name ; begin use name end ."
    private func stream(_ text: String) -> TokenizerStream {
        TokenizerStream(source: text, symbols: [";", "."], keywords: [])
    }

    @Test func completeIslandContinuesWithOriginalCoordinatesAndNoAcceptanceClaim() throws {
        let parser = EarleyParser(grammar: grammar)
        let input = stream(source)
        let island = try #require(try parser.syntaxFragment(stream: input, at: 5, rule: "decls"))
        #expect(island.originalTokenRange == 5..<8)
        let view = try parser.continueSyntax(stream: input, past: [island], rules: ["body", "decls", "routines", "name"])
        #expect(view.recognitionCompleted)
        #expect(view.recognitionSourceMap.originalTokenIndex(at: 5) == 8)
        #expect(view.originalForest.nodes.contains { $0.label == "body" && $0.leftExtent == 8 && $0.rightExtent == 12 })
        #expect(view.originalForest.nodes.contains { $0.label == "name" && $0.leftExtent == 6 && $0.rightExtent == 7 })
        #expect(!view.originalForest.nodes.contains { $0.label == "program" })
        let ids = Set(view.originalForest.nodes.map(\.id))
        #expect(ids.count == view.originalForest.nodes.count)
        #expect(view.originalForest.edges.allSatisfy { ids.contains($0.parent) && ids.contains($0.child) })
        #expect(view.originalForest.nodes.allSatisfy { node in
            node.leftExtent >= 0 && node.rightExtent <= input.count
                && (node.pivot.map { node.leftExtent <= $0 && $0 <= node.rightExtent } ?? true)
        })
        #expect(throws: (any Error).self) { try parser.parse(stream: input) }
    }

    @Test func completionUsesTheProvenViewAndRejectsStaleEvidence() throws {
        let parser = EarleyParser(grammar: grammar)
        let input = stream(source)
        let island = try #require(try parser.syntaxFragment(stream: input, at: 5, rule: "decls"))
        #expect(try parser.expectedTerminals(after: input, past: [island])
            == parser.expectedTerminals(after: stream("head proc begin end ; begin use name end .")))
        #expect(throws: EarleySyntaxContinuationError.self) {
            try parser.expectedTerminals(after: stream(source + " extra"), past: [island])
        }
        #expect(throws: EarleySyntaxContinuationError.self) {
            try parser.expectedTerminals(after: input, past: [island, island])
        }
    }

    @Test func insertionProvesTheWholeSectionAtTheNativeFailure() throws {
        let parser = EarleyParser(grammar: grammar)
        let text = "head proc begin end ; var name begin use name end ."
        let proof = try #require(try parser.syntaxInsertion(stream: stream(text), at: 5,
            rule: "decls", terminal: Terminal(string: ";"), following: "name"))
        #expect(proof.tokenIndex == 7)
        #expect(proof.originalTokenRange == 5..<7)
        #expect(proof.range.location == (text as NSString).range(of: "begin use").location)
        #expect(proof.range.length == 0)
        #expect(try parser.syntaxInsertion(stream: stream(text), at: 5,
            rule: "decls", terminal: Terminal(string: ";"), following: "body") == nil)
        #expect(try parser.syntaxInsertion(stream: stream(text), at: 5,
            rule: "decls", terminal: Terminal(string: ".")) == nil)
        // A second unfinished declaration must not be truncated to the earlier
        // completion obtained by the insertion. No scan for the later body.
        #expect(try parser.syntaxInsertion(stream: stream("head proc begin end ; var name name begin end ."),
            at: 5, rule: "decls", terminal: Terminal(string: ";")) == nil)
    }

    @Test func incompleteIslandDoesNotGuessALaterBoundary() throws {
        let parser = EarleyParser(grammar: grammar)
        let input = stream("head proc begin end ; var name ; name begin end .")
        #expect(try parser.syntaxFragment(stream: input, at: 5, rule: "decls") == nil)
        #expect(try parser.syntaxFragment(stream: input, at: 5, rule: "missing") == nil)
    }

    @Test func staleAndOverlappingFragmentsAreRejected() throws {
        let parser = EarleyParser(grammar: grammar)
        let island = try #require(try parser.syntaxFragment(stream: stream(source), at: 5, rule: "decls"))
        #expect(throws: EarleySyntaxContinuationError.self) {
            try parser.continueSyntax(stream: stream(source), past: [island, island], rules: ["body"])
        }
        #expect(throws: EarleySyntaxContinuationError.self) {
            try parser.continueSyntax(stream: stream(source + " extra"), past: [island], rules: ["body"])
        }
    }

    @Test func incompleteFollowingBodyRetainsItsRealFailureBoundary() throws {
        let parser = EarleyParser(grammar: grammar)
        let input = stream("head proc begin end ; var name ; begin use name end")
        let island = try #require(try parser.syntaxFragment(stream: input, at: 5, rule: "decls"))
        let view = try parser.continueSyntax(stream: input, past: [island], rules: ["body"])
        #expect(!view.recognitionCompleted)
        #expect(view.recognitionBoundary.tokenIndex == view.recognitionSourceMap.tokens.count)
        #expect(view.recognitionBoundary.expected == [Terminal(string: ".")])
    }
}
