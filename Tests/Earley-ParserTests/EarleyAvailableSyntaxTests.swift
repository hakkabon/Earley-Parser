import Earley_Parser
import Grammar
import Testing

struct EarleyAvailableSyntaxTests {
    private let grammar = try! Grammar(bnf: """
    <program> ::= <heading> <body> "."
    <heading> ::= "program" <name> ";"
    <name> ::= "name"
    <body> ::= "begin" "end"
    """, start: "program")

    @Test(arguments: ["program name ; begin", "program name ; + noise", "program name ; begin end ."])
    func completedRuleIslandsKeepNativeTokenExtents(source: String) throws {
        let parser = EarleyParser(grammar: grammar)
        let forest = try parser.availableSyntax(source, rules: ["heading"])
        let heading = try #require(forest.nodes.first { $0.kind == .symbol && $0.label == "heading" })
        #expect(heading.leftExtent == 0 && heading.rightExtent == 3)
        #expect(forest.nodes.contains { $0.kind == .symbol && $0.label == "name" })
        #expect(!forest.nodes.contains { $0.label == "body" || $0.label == "program" })
        #expect(!forest.edges.isEmpty)
    }

    @Test func incompleteOrUnknownRootsDoNotManufactureCompletedSyntax() throws {
        let parser = EarleyParser(grammar: grammar)
        #expect(try parser.availableSyntax("program", rules: ["heading"]).nodes.isEmpty)
        #expect(try parser.availableSyntax("program name ;", rules: ["missing"]).nodes.isEmpty)
        #expect(throws: (any Error).self) { try parser.parse("program name ; + noise") }
        #expect(try parser.parse("program name ; begin").isSuccessful == false)
        #expect(try parser.parse("program name ; begin end .").isSuccessful)
    }
}
