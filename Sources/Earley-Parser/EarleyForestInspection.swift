import Parser

/// Display conventions for portable forest nodes, not recorded execution steps.
public enum EarleyForestInspectionAction: String, Sendable {
    case predict, scan, complete, accept, reuse
}

public struct EarleyForestInspectionEvent: Sendable, Equatable, Identifiable {
    public let id: Int
    public let action: EarleyForestInspectionAction
    public let chartIndex: Int
    public let production: String
    public let dot: Int
    public let origin: Int

    public init(id: Int, action: EarleyForestInspectionAction, chartIndex: Int,
                production: String, dot: Int, origin: Int) {
        self.id = id; self.action = action; self.chartIndex = chartIndex
        self.production = production; self.dot = dot; self.origin = origin
    }
}

/// Immutable inspection of an existing native result or exported forest. This
/// performs no parsing and owns no chart, source mapping or parser cache.
/// Rows follow forest-node order; predict/scan/complete are structural labels,
/// not a chronological predictor/scanner/completer log.
public struct EarleyForestInspection: Sendable, Equatable {
    public let accepted: Bool
    /// Whole-input acceptance count, zero on rejection; not a consumed prefix.
    public let acceptedTokenCount: Int
    public let bsrEntryCount: Int
    public let forest: ParseForestSnapshot?
    public let reusedChartColumnCount: Int
    public let trace: [EarleyForestInspectionEvent]
    public var forestNodeCount: Int { forest?.nodes.count ?? 0 }
    public var displayEventCount: Int { trace.count }

    public init(_ result: Parser.ParseResult<NodeLabel>, tokenCount: Int,
                startSymbol: String) throws {
        self.init(forest: try result.sppfGraph?.portableSnapshot(), accepted: result.isSuccessful,
            tokenCount: tokenCount, bsrEntryCount: result.bsr.count, startSymbol: startSymbol)
    }

    public init(_ execution: EarleyIncrementalParseResult, tokenCount: Int,
                startSymbol: String) throws {
        self.init(forest: try execution.result.sppfGraph?.portableSnapshot(),
            accepted: execution.result.isSuccessful, tokenCount: tokenCount,
            bsrEntryCount: execution.result.bsr.count, startSymbol: startSymbol,
            reusedChartColumnCount: execution.reusedChartColumnCount)
    }

    /// Reuse an already-exported snapshot instead of exporting the graph again.
    /// Acceptance and counts remain native caller evidence, not inferred here.
    public init(forest: ParseForestSnapshot?, accepted: Bool, tokenCount: Int,
                bsrEntryCount: Int, startSymbol: String, reusedChartColumnCount: Int = 0) {
        self.accepted = accepted
        acceptedTokenCount = accepted ? tokenCount : 0
        self.bsrEntryCount = bsrEntryCount
        self.forest = forest
        self.reusedChartColumnCount = reusedChartColumnCount
        var rows: [EarleyForestInspectionEvent] = []
        if let forest {
            rows = forest.nodes.enumerated().map { index, node in
                let action: EarleyForestInspectionAction = switch node.kind {
                case .token: .scan
                case .symbol: .predict
                case .intermediate, .packed: .complete
                }
                return .init(id: index, action: action, chartIndex: node.rightExtent,
                    production: node.label ?? node.productionID?.rawValue ?? node.kind.rawValue,
                    dot: node.position ?? 0, origin: node.leftExtent)
            }
            if accepted {
                rows.append(.init(id: rows.count, action: .accept,
                    chartIndex: forest.nodes.map(\.rightExtent).max() ?? 0,
                    production: startSymbol, dot: 0, origin: 0))
            }
        }
        // The initial column counts too; the last reused cursor is count - 1.
        // This display marker does not add a forest node or a BSR entry.
        if reusedChartColumnCount > 0 {
            rows.insert(.init(id: -1, action: .reuse, chartIndex: reusedChartColumnCount - 1,
                production: "native Earley chart prefix", dot: 0, origin: 0), at: 0)
        }
        trace = rows
    }
}
