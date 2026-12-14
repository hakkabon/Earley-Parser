import Earley_Parser
import Grammar
import Testing

struct EarleyCompletionTests {
    private let grammar = try! Grammar(bnf: """
    <program> ::= <optional> <body> "end"
    <optional> ::= "var" | ""
    <body> ::= "name" <body> | "begin"
    """, start: "program")

    @Test func nativeClosureIncludesNullableAndRecursiveAlternatives() throws {
        let parser = EarleyParser(grammar: grammar)
        #expect(try parser.expectedTerminals(after: "") == [Terminal(string: "var"), Terminal(string: "name"), Terminal(string: "begin")])
        #expect(try parser.expectedTerminals(after: "var name name") == [Terminal(string: "name"), Terminal(string: "begin")])
        #expect(try parser.expectedTerminals(after: "var name begin") == [Terminal(string: "end")])
        #expect(try parser.expectedTerminals(after: "begin end").isEmpty)
    }

    @Test func invalidPrefixDoesNotReturnExpectationsFromBeforeTheError() throws {
        let parser = EarleyParser(grammar: grammar)
        #expect(try parser.expectedTerminals(after: "var + name").isEmpty)
        #expect(try parser.parse("var name begin end").isSuccessful)
        #expect(try parser.expectedTerminals(after: "var name begin") == [Terminal(string: "end")])
    }

    @Test func changingGrammarChangesSuggestionsWithoutAKeywordTable() throws {
        let parser = EarleyParser(grammar: try Grammar(bnf: "<program> ::= \"start\" \"finish\"", start: "program"))
        #expect(try parser.expectedTerminals(after: "") == [Terminal(string: "start")])
        #expect(try parser.expectedTerminals(after: "start") == [Terminal(string: "finish")])
    }
}
