import Foundation
import Grammar
import struct IncrementalParsing.SourceRange
import Lexer
import Parser

/// A generalized parse together with portable recovery evidence.
public struct EarleyRecoveryResult {
    public let status: ParseStatus
    public let parseResult: ParseResult<NodeLabel>?
    public let diagnostics: [ParseDiagnostic]
    public let recoveryEdits: [RecoveryEdit]
    public let exploredStates: Int
    public let reachedSearchLimit: Bool
    public let quality: GeneralizedRepairQuality
    /// Maps this result's forest token extents to original source. Nil for a
    /// rejection (or a manually constructed result without mapping evidence).
    public let sourceMap: ParseRecoverySourceMap?

    public init(
        status: ParseStatus,
        parseResult: ParseResult<NodeLabel>?,
        diagnostics: [ParseDiagnostic],
        recoveryEdits: [RecoveryEdit],
        exploredStates: Int,
        reachedSearchLimit: Bool,
        quality: GeneralizedRepairQuality? = nil,
        sourceMap: ParseRecoverySourceMap? = nil
    ) {
        self.sourceMap = sourceMap
        self.status = status
        self.parseResult = parseResult
        self.diagnostics = diagnostics
        self.recoveryEdits = recoveryEdits
        self.exploredStates = exploredStates
        self.reachedSearchLimit = reachedSearchLimit
        self.quality = quality ?? .init(
            editCost: recoveryEdits.count,
            insertionCount: recoveryEdits.reduce(0) {
                if case .insert = $1 { return $0 + 1 }; return $0
            },
            deletionCount: recoveryEdits.reduce(0) {
                if case .delete = $1 { return $0 + 1 }; return $0
            },
            exploredStates: exploredStates,
            reachedSearchLimit: reachedSearchLimit)
    }
}

private struct RecoveryTokenStream: TokenStream {
    let source: String
    let entries: [(terminal: Terminal, range: Range<String.Index>)]

    var count: Int { entries.count }

    func terminal(at position: Int) -> (terminal: Terminal, range: Range<String.Index>) {
        entries[position]
    }
}

public extension EarleyParser {
    /// Convenience recovery entry point using Earley's established tokenizer.
    func parseRecovering(
        _ string: String,
        insertionCandidates: [Terminal]? = nil,
        policy: GeneralizedRecoveryPolicy = .init(),
        searchSession: GeneralizedRecoverySearchSession<Terminal>? = nil
    ) throws -> EarleyRecoveryResult {
        try parseRecovering(
            stream: TokenizerStream(source: string, symbols: Set(symbols), keywords: []),
            insertionCandidates: insertionCandidates,
            policy: policy,
            searchSession: searchSession
        )
    }

    /// Parses a token stream and, on failure, performs a bounded minimum-edit
    /// search using the same Earley recognizer. The successful retry therefore
    /// retains the engine's BSR and SPPF rather than manufacturing a fallback
    /// tree outside the parser.
    func parseRecovering<S: TokenStream>(
        stream: S,
        insertionCandidates: [Terminal]? = nil,
        policy: GeneralizedRecoveryPolicy = .init(),
        searchSession: GeneralizedRecoverySearchSession<Terminal>? = nil
    ) throws -> EarleyRecoveryResult {
        let entries = try stream.terminals()
        let original = entries.map(\.terminal)
        let originalRanges = entries.map { entry in
            let range = NSRange(entry.range, in: stream.source)
            return IncrementalParsing.SourceRange(location: range.location, length: range.length)
        }

        if let accepted = try? parse(stream: stream), accepted.isSuccessful {
            return .init(
                status: .accepted, parseResult: accepted, diagnostics: [],
                recoveryEdits: [], exploredStates: 1, reachedSearchLimit: false,
                sourceMap: try .init(originalTokenRanges: originalRanges,
                                     endOfInputOffset: stream.source.utf16.count)
            )
        }

        let candidates = insertionCandidates ?? grammar.terminals
            .filter { !$0.isEmpty }
            .sorted { $0.description < $1.description }
        let recognize: ([Terminal]) -> Bool = { terminals in
            let retry = RecoveryTokenStream(
                source: stream.source,
                entries: terminals.map { ($0, stream.source.endIndex..<stream.source.endIndex) }
            )
            return (try? parse(stream: retry).isSuccessful) == true
        }
        let repair = searchSession.map {
            $0.recover(original, insertionCandidates: candidates,
                       policy: policy, recognizes: recognize)
        } ?? GeneralizedRecoverySearch<Terminal>().recover(
            original, insertionCandidates: candidates, policy: policy,
            recognizes: recognize)

        guard let repairedInput = repair.repairedInput else {
            let diagnostic = ParseDiagnostic(
                reason: .noViableAlternative,
                message: repair.reachedSearchLimit
                    ? "Generalized recovery exhausted its search budget."
                    : "No repair was found within the configured edit cost.",
                tokenIndex: original.count,
                source: stream.source
            )
            return .init(
                status: .rejected, parseResult: nil, diagnostics: [diagnostic],
                recoveryEdits: [], exploredStates: repair.exploredStates,
                reachedSearchLimit: repair.reachedSearchLimit
            )
        }

        let portableEdits = repair.edits.map(\.parserRecoveryEdit)
        let sourceMap = try ParseRecoverySourceMap(originalTokenRanges: originalRanges,
            endOfInputOffset: stream.source.utf16.count, edits: portableEdits)
        // The shared map replays evolving indices once. Use the same evidence
        // for forest token ranges and diagnostics; there is no second recovery
        // coordinate convention hidden in this engine.
        let repairedEntries = zip(repairedInput, sourceMap.tokens).map { terminal, token in
            let lower = String.Index(utf16Offset: token.range.location, in: stream.source)
            let upper = String.Index(utf16Offset: token.range.upperBound, in: stream.source)
            return (terminal: terminal, range: lower..<upper)
        }
        let diagnostics = zip(repair.edits, sourceMap.editRanges).map { edit, range in
            let lower = String.Index(utf16Offset: range.location, in: stream.source)
            let upper = String.Index(utf16Offset: range.upperBound, in: stream.source)
            switch edit {
            case .insert(let terminal, let position):
                return ParseDiagnostic(severity: .warning, reason: .missingToken,
                    message: "Inserted missing \(terminal.description).", range: lower..<upper,
                    expected: [terminal], tokenIndex: position, source: stream.source)
            case .delete(let terminal, let position):
                return ParseDiagnostic(severity: .warning, reason: .extraToken,
                    message: "Deleted unexpected \(terminal.description).", range: lower..<upper,
                    found: terminal, tokenIndex: position, source: stream.source)
            }
        }

        let recoveredStream = RecoveryTokenStream(source: stream.source, entries: repairedEntries)
        let recovered = try parse(stream: recoveredStream)
        return .init(
            status: .recovered, parseResult: recovered, diagnostics: diagnostics,
            recoveryEdits: portableEdits, exploredStates: repair.exploredStates,
            reachedSearchLimit: false, quality: repair.quality, sourceMap: sourceMap
        )
    }
}
