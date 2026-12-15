import Earley_Parser
import Grammar
import Lexer
import Testing

struct EarleyBoundaryTests {
    private let parser = EarleyParser(grammar: try! Grammar(bnf: """
    <program> ::= "head" <decls> <body>
    <decls> ::= "type" "name" ";" | "var" "name" ";" | ""
    <body> ::= "begin" "end"
    """, start: "program"))

    @Test func namedContextDistinguishesDeclarationsFromAStartedBody() throws {
        let late = try boundary("head var name ; type name ;")
        #expect(late.tokenIndex == 4)
        #expect(late.expected == [Terminal(string: "begin")])
        #expect(late.contexts.contains { $0.rule == "decls" && $0.start == 1 && $0.end == 4 && $0.completed })
        #expect(late.contexts.contains { $0.rule == "body" && $0.start == 4 && !$0.completed })
        let body = try boundary("head begin var name ;")
        #expect(body.tokenIndex == 2)
        #expect(body.contexts.contains { $0.rule == "body" && $0.start == 1 && $0.end == 2 && !$0.completed })
        #expect(!body.contexts.contains { $0.rule == "decls" && $0.end == 2 })
    }

    @Test func unfinishedSectionsDoNotManufactureCompletedContext() throws {
        let unfinished = try boundary("head var")
        #expect(unfinished.tokenIndex == 2)
        #expect(!unfinished.contexts.contains { $0.rule == "decls" && $0.completed && $0.end == 2 })
        #expect(try parser.parse("head var name ; begin end").isSuccessful)
    }

    private func boundary(_ source: String) throws -> EarleyParseBoundary {
        try parser.parseBoundary(stream: TokenizerStream(source: source, symbols: [";"], keywords: []),
                                 rules: ["decls", "body"])
    }
}
