import Foundation
import Grammar
import IncrementalParsing
import Lexer
import Parser

/// A complete authored-rule island, positioned in the original token stream.
/// Construction stays engine-owned: callers cannot invent a synchronization
/// boundary merely because a token looks like a delimiter.
public struct EarleySyntaxFragment: Sendable, Equatable {
    public let originalTokenRange: Range<Int>
    public let originalForest: ParseForestSnapshot
    fileprivate let source: String
    fileprivate let artifact: IncrementalArtifactIdentity
}

/// Partial tooling syntax, never acceptance of the original document.
/// The recognition boundary uses the filtered stream; recognitionSourceMap translates it
/// to original tokens. The forest already uses original token coordinates.
public struct EarleySyntaxContinuation {
    public let originalForest: ParseForestSnapshot
    public let recognitionBoundary: EarleyParseBoundary
    public let recognitionSourceMap: ParseRecoverySourceMap
    public let recognitionCompleted: Bool
}

public enum EarleySyntaxContinuationError: Error {
    case invalidFragments
}

private struct SyntaxTokenView<Base: TokenStream>: TokenStream {
    let base: Base
    let indices: [Int]
    var source: String { base.source }
    var count: Int { indices.count }
    func terminal(at position: Int) throws -> (terminal: Terminal, range: Range<String.Index>) {
        try base.terminal(at: indices[position])
    }
}

extension EarleyParser {
    /// Recognize one complete rule at an exact token boundary. An unfinished
    /// section is not shortened to its last valid declaration: the final native
    /// column must complete the requested root. No search for a later delimiter.
    public func syntaxFragment<S: TokenStream>(stream: S, at start: Int,
                                               rule: String) throws -> EarleySyntaxFragment? {
        guard start >= 0, start < stream.count,
              grammar.productions.contains(where: { $0.goal.name == rule }) else { return nil }
        let parser = EarleyParser(grammar: Grammar(productions: grammar.productions,
            start: NonTerminal(name: rule), empty: grammar.epsilon,
            lexicalTokens: grammar.lexicalTokens, generatedNonTerminals: grammar.generatedNonTerminals))
        let suffix = SyntaxTokenView(base: stream, indices: Array(start..<stream.count))
        let prefix = try parser.prefixRecognition(after: suffix)
        guard prefix.consumed > 0, prefix.states.last!.contains(where: {
            $0.production.goal.name == rule && $0.isCompleted && $0.startTokenIndex == 0
        }) else { return nil }
        let indices = Array(start..<(start + prefix.consumed))
        let result = try parser.parse(stream: SyntaxTokenView(base: stream, indices: indices))
        guard result.isSuccessful, let forest = try result.sppfGraph?.portableSnapshot() else { return nil }
        return .init(originalTokenRange: start..<(start + prefix.consumed),
            originalForest: originalCoordinates(forest, indices: indices, end: start + prefix.consumed,
                                        namespace: "island:\(start):\(rule):"),
            source: stream.source, artifact: incrementalArtifactIdentity)
    }

    /// Continue the original grammar around diagnosed, complete islands. Skips
    /// are a private recognition view, not source edits or offered quick fixes.
    /// Shared recovery mapping owns every original-coordinate conversion.
    public func continueSyntax<S: TokenStream>(stream: S, past fragments: [EarleySyntaxFragment],
                                               rules: Set<String>) throws -> EarleySyntaxContinuation {
        let prepared = try continuationView(stream: stream, past: fragments)
        let view = prepared.view
        let map = prepared.sourceMap
        let indices = view.indices
        let prefix = try prefixRecognition(after: view)
        let boundary = try parseBoundary(stream: view, rules: rules)
        let recognized = try availableSyntax(stream: view, rules: rules)
        let forests = [originalCoordinates(recognized, indices: indices, end: stream.count,
                                          namespace: "continued:")] + fragments.map(\.originalForest)
        return .init(originalForest: .init(nodes: forests.flatMap(\.nodes).sorted { $0.id < $1.id },
            edges: forests.flatMap(\.edges).sorted(), roots: forests.flatMap(\.roots).sorted(),
            ambiguityNodes: forests.flatMap(\.ambiguityNodes).sorted()),
            recognitionBoundary: boundary, recognitionSourceMap: map, recognitionCompleted: prefix.accepted)
    }

    /// Grammar expectations in the same proven continuation view, without
    /// materializing a forest. The caller includes only complete islands that
    /// precede the query boundary; ordinary prefixes retain the fast path.
    public func expectedTerminals<S: TokenStream>(after stream: S,
        past fragments: [EarleySyntaxFragment]) throws -> Set<Terminal> {
        guard !fragments.isEmpty else { return try expectedTerminals(after: stream) }
        return try expectedTerminals(after: continuationView(stream: stream, past: fragments).view)
    }

    private func continuationView<S: TokenStream>(stream: S, past fragments: [EarleySyntaxFragment]) throws
        -> (view: SyntaxTokenView<S>, sourceMap: ParseRecoverySourceMap) {
        let entries = try stream.terminals()
        let ordered = fragments.sorted { $0.originalTokenRange.lowerBound < $1.originalTokenRange.lowerBound }
        let artifact = incrementalArtifactIdentity
        var previousEnd = 0
        var removed = 0
        var edits: [RecoveryEdit] = []
        for fragment in ordered {
            let range = fragment.originalTokenRange
            guard fragment.source.utf8.elementsEqual(stream.source.utf8), fragment.artifact == artifact,
                  !range.isEmpty, range.lowerBound >= previousEnd, range.upperBound <= entries.count
            else { throw EarleySyntaxContinuationError.invalidFragments }
            edits.append(.skip(terminals: entries[range].map(\.terminal), fromToken: range.lowerBound - removed))
            removed += range.count
            previousEnd = range.upperBound
        }
        let map = try ParseRecoverySourceMap(originalTokenRanges: entries.map {
            let range = NSRange($0.range, in: stream.source)
            return SourceRange(location: range.location, length: range.length)
        }, endOfInputOffset: stream.source.utf16.count, edits: edits)
        let indices = map.tokens.compactMap(\.originalTokenIndex)
        let view = SyntaxTokenView(base: stream, indices: indices)
        return (view, map)
    }

}

/// Portable IDs are opaque. Namespace each view to prevent collisions, while
/// mapping nonempty extents to surviving-token envelopes. Empty extents and
/// pivots use boundary anchors; a pivot cannot extend past its mapped parent.
private func originalCoordinates(_ forest: ParseForestSnapshot, indices: [Int], end: Int,
                                 namespace: String) -> ParseForestSnapshot {
    func boundary(_ index: Int) -> Int { index < indices.count ? indices[index] : end }
    return .init(nodes: forest.nodes.map { node in
        let left = boundary(node.leftExtent)
        let right = node.rightExtent > node.leftExtent ? indices[node.rightExtent - 1] + 1 : left
        return .init(id: namespace + node.id, kind: node.kind, label: node.label,
            productionID: node.productionID, position: node.position, leftExtent: left, rightExtent: right,
            pivot: node.pivot.map { min(right, max(left, boundary($0))) })
    }, edges: forest.edges.map { .init(parent: namespace + $0.parent, child: namespace + $0.child) },
       roots: forest.roots.map { namespace + $0 }, ambiguityNodes: forest.ambiguityNodes.map { namespace + $0 })
}
