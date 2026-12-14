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
    /// Native chart columns reused across candidates in this recovery call.
    /// This is search-local reuse, not reuse across document revisions.
    public let reusedRecognitionColumns: Int

    public init(
        status: ParseStatus,
        parseResult: ParseResult<NodeLabel>?,
        diagnostics: [ParseDiagnostic],
        recoveryEdits: [RecoveryEdit],
        exploredStates: Int,
        reachedSearchLimit: Bool,
        quality: GeneralizedRepairQuality? = nil,
        sourceMap: ParseRecoverySourceMap? = nil,
        reusedRecognitionColumns: Int = 0
    ) {
        self.reusedRecognitionColumns = reusedRecognitionColumns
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
        let prefix = try prefixRecognition(after: stream)
        let productions = Dictionary(grouping: grammar.productions, by: \.goal)
        var reusedColumns = 0
        let recognize: ([Terminal]) -> Bool = { terminals in
            // Reuse only the original chart's exactly matching valid prefix.
            // Every candidate gets its own suffix; no repaired state leaks into
            // the next candidate. These are the same native scanner/closure
            // operations as ordinary parsing, without forest extraction.
            let common = zip(original, terminals).prefix { $0 == $1 }.count
            let reusable = min(common, prefix.consumed)
            var states = Array(prefix.states.prefix(reusable + 1))
            reusedColumns += states.count
            for index in reusable..<terminals.count {
                let (scanned, _) = scan(state: states.last!, token: terminals[index], currentIndex: index)
                guard !scanned.isEmpty else { return false }
                let (state, _) = processState(productions: productions, allStates: states,
                    knownItems: scanned, newItems: scanned, currentIndex: index + 1)
                states.append(state)
            }
            return states.last!.contains {
                $0.production.goal == grammar.start && $0.isCompleted && $0.startTokenIndex == 0
            }
        }
        let repair = searchSession.map {
            $0.recover(original, insertionCandidates: candidates,
                       policy: policy, recognizes: recognize)
        } ?? GeneralizedRecoverySearch<Terminal>().recover(
            original, insertionCandidates: candidates, policy: policy,
            recognizes: recognize)

        guard let repairedInput = repair.repairedInput else {
            let failure = prefix.consumed
            let atEnd = failure == entries.count
            let failureRange = atEnd ? stream.source.endIndex..<stream.source.endIndex : entries[failure].range
            let diagnostic = ParseDiagnostic(
                reason: atEnd ? .prematureEndOfInput : .unexpectedToken,
                message: (atEnd ? "Unexpected end of input." : "Unexpected token.") + (repair.reachedSearchLimit
                    ? " Recovery reached its search limit; no safe repair is available."
                    : " No repair was found within the configured edit cost."),
                range: failureRange, expected: Array(prefix.expected),
                found: atEnd ? nil : original[failure], tokenIndex: failure,
                source: stream.source
            )
            return .init(
                status: .rejected, parseResult: nil, diagnostics: [diagnostic],
                recoveryEdits: [], exploredStates: repair.exploredStates,
                reachedSearchLimit: repair.reachedSearchLimit,
                reusedRecognitionColumns: reusedColumns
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
            reachedSearchLimit: false, quality: repair.quality, sourceMap: sourceMap,
            reusedRecognitionColumns: reusedColumns
        )
    }
}
