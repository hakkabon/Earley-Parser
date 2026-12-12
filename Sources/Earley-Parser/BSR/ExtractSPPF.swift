//
//  ExtractSPPF.swift
//  Earley-Parser
//
//  Created by Ulf Akerstedt-Inoue on 2025/08/23.
//  Copyright © 2025 hakkabon software. All rights reserved.
//

import Foundation
import Grammar
import OSLog
import Parser

///  Implements the SPPF extraction algorithm from:
///  E. Scott, A. Johnstone, L. van Binsbergen, "Derivation representation using binary subtree sets",
///  Science of Computer Programming 175 (2019) 63–84, §3.2.
///
/// The BSR tuple encodes a derivation step for item `X ::= α·β` spanning `(leftExtent, rightExtent)`
/// with pivot `pivot` (the boundary between α and the last symbol of α).
///
/// Rules (from Scott et al. §3.1):
///   - If β = ε  (item is complete):  add (X ::= αβ, i, k, j)   — `label.isCompleted == true`
///   - If |α| > 1 (intermediate):     add (X ::= α·β, i, k, j)  — `label.isCompleted == false`
///   - If |α| = 1 (single-symbol α):  add (X ::= αβ, i, k, j)
///   - If |α| = 0 (dot at start):     nothing to record
///
/// A single `NodeLabel(goal:symbols:position:)` now plays both the old `.pnode`
/// and `.snode` roles — `position == symbols.count` is what used to be tagged
/// `.pnode`; anything else is what used to be tagged `.snode`. See
/// `EarleyParser.bsrAdd`.

extension EarleyParser {

    /// Build an SPPF graph from the BSR set ϒ.
    ///
    /// Algorithm (Scott et al. §3.2):
    ///   1. Create root node (S, 0, n).
    ///   2. While G has an extendable leaf node w = (μ, i, j):
    ///      - If μ is a non-terminal X: expand using all (X ::= γ, i, k, j) ∈ ϒ.
    ///      - If μ is an intermediate label X ::= α·δ: expand using BSR entries for α.
    func extractSPPF(tokenCount: Int, bsr: Set<BSR<NodeLabel>>,
                     completedRules: Set<String>? = nil) -> SPPFGraph<NodeLabel> {
        let graph = SPPFGraph<NodeLabel>()
        // Ordinary parses have one complete start root. Partial tooling views
        // select completed rule islands from the same BSR, without pretending
        // an unfinished parent production completed or choosing a derivation.
        let roots = bsr.filter { entry in
            guard entry.label.isCompleted else { return false }
            if let completedRules { return completedRules.contains(entry.label.goal.name) }
            return entry.label.goal.name == grammar.start.name
                && entry.leftExtent == 0 && entry.rightExtent == tokenCount
        }
        for entry in roots {
            graph.add(.symbol(label: entry.label.goal.name,
                              leftExtent: entry.leftExtent, rightExtent: entry.rightExtent))
        }
        guard !roots.isEmpty else { return graph }

        // Iteratively expand extendable nodes until none remain.
        // An extendable node is a symbol or intermediate node with no children yet.
        var iterations = 0
        let maxIterations = bsr.count * 4 + 10  // safety bound
        var expandedNodes = Set<SPPFNode<NodeLabel>>()

        while iterations < maxIterations {
            let extendableNodes = graph.getExtendableNodes().filter { !expandedNodes.contains($0) }
            if extendableNodes.isEmpty {
                break
            }
            iterations += 1

            for node in extendableNodes {
                expandedNodes.insert(node)
                switch node {
                case .leaf:
                    break  // leaves are never extendable
                case .symbol(let label, let leftExtent, let rightExtent):
                    Logger.sppf.trace("> expanding symbol node: \(node)")
                    expandSymbolNode(label: label, leftExtent: leftExtent, rightExtent: rightExtent,
                                     node: node, in: graph, bsr: bsr)
                case .intermediate(let label, let leftExtent, let rightExtent):
                    Logger.sppf.trace("> expanding intermediate node: \(node)")
                    expandIntermediateNode(label: label, leftExtent: leftExtent, rightExtent: rightExtent,
                                          node: node, in: graph, bsr: bsr)
                case .packed:
                    break  // packed nodes are never extendable
                }
            }
        }

        if iterations >= maxIterations {
            Logger.sppf.trace("extractSPPF: reached iteration limit — possible cycle in BSR")
        }

        graph.cleanup()
        return graph
    }

    // MARK: - Expand a symbol node (μ = non-terminal X)

    /// Expand a symbol node (X, i, j) by finding all completed BSR entries for X spanning (i, j).
    ///
    /// For each (X ::= γ, i, k, j) ∈ ϒ, call mkPN(X ::= γ·, i, k, j, G).
    private func expandSymbolNode(label: String, leftExtent: Int, rightExtent: Int,
                                   node: SPPFNode<NodeLabel>, in graph: SPPFGraph<NodeLabel>,
                                   bsr: Set<BSR<NodeLabel>>) {
        // Find all completed (X ::= γ, i, k, j) ∈ ϒ — must match label AND extents.
        let relevantEntries = bsr.filter { entry in
            entry.label.isCompleted
                && entry.label.goal.name == label
                && entry.leftExtent == leftExtent
                && entry.rightExtent == rightExtent
        }

        for entry in relevantEntries {
            makePackedNode(
                label: entry.label,
                leftExtent: entry.leftExtent,   // i
                pivot: entry.pivot,             // k
                rightExtent: entry.rightExtent, // j
                parent: node,
                in: graph,
                bsr: bsr
            )
        }

        // Special case — ε productions never get a BSR record. Per Scott et al. §3.1,
        // "if |α| = 0 (dot at start), nothing to record": a completed item X ::= ε· has
        // an empty α, so bsrAdd() deliberately omits it from ϒ (see EarleyParser.bsrAdd's
        // `guard !alpha.isEmpty`). That means a Symbol(X, i, i) node reached through a
        // nullable X (e.g. the right child of A ::= a·A) finds zero relevantEntries above,
        // is left without children, and is later pruned as unproductive by graph.cleanup().
        // Synthesize the missing derivation directly from the grammar instead of relying
        // on ϒ to contain it.
        if leftExtent == rightExtent {
            // A direct epsilon production is encoded by the Grammar package as the
            // canonical empty rule `rule == []` — never as a one-element array
            // containing an explicit epsilon symbol (`Production.init` normalizes any
            // such rule away at creation; see hakkabon/Grammar's Production.swift).
            // `rule.isEmpty` is therefore the precise, reliable test here.
            let epsilonProductions = grammar.productions.filter {
                $0.goal.name == label && $0.rule.isEmpty
            }
            for production in epsilonProductions {
                makePackedNode(
                    label: NodeLabel(goal: production.goal, symbols: production.rule, position: 0),
                    leftExtent: leftExtent,
                    pivot: leftExtent,
                    rightExtent: rightExtent,
                    parent: node,
                    in: graph,
                    bsr: bsr
                )
            }
        }
    }

    // MARK: - Expand an intermediate node (μ = X ::= α·δ)

    /// Expand an intermediate node (X ::= α·δ, i, j).
    ///
    /// Per Scott et al.:
    ///   - If |α| = 1: call mkPN(X ::= α·δ, i, i, j, G)  [pivot = leftExtent]
    ///   - If |α| > 1: for each (α, i, k, j) ∈ ϒ, call mkPN(X ::= α·δ, i, k, j, G)
    private func expandIntermediateNode(label: NodeLabel, leftExtent: Int, rightExtent: Int,
                                         node: SPPFNode<NodeLabel>, in graph: SPPFGraph<NodeLabel>,
                                         bsr: Set<BSR<NodeLabel>>) {
        let alpha = Array(label.symbols.prefix(label.position))

        if alpha.count == 1 {
            // Single symbol before the dot: pivot = leftExtent (the symbol spans i..j directly).
            makePackedNode(
                label: label,
                leftExtent: leftExtent,     // i
                pivot: leftExtent,          // i  (single symbol, no split needed)
                rightExtent: rightExtent,   // j
                parent: node,
                in: graph,
                bsr: bsr
            )
        } else {
            // Multiple symbols before the dot: look up the pivot from BSR entries.
            // Find all (α, i, k, j) ∈ ϒ — the intermediate node's own `label`
            // (goal, symbols, position) uniquely identifies which entries these
            // are, so a direct equality check replaces the old symbols-only match.
            let relevantEntries = bsr.filter { entry in
                entry.label == label
                    && entry.leftExtent == leftExtent
                    && entry.rightExtent == rightExtent
            }

            for entry in relevantEntries {
                makePackedNode(
                    label: label,
                    leftExtent: entry.leftExtent,   // i
                    pivot: entry.pivot,             // k  (from BSR entry)
                    rightExtent: entry.rightExtent, // j
                    parent: node,
                    in: graph,
                    bsr: bsr
                )
            }
        }
    }

    // MARK: - Make a packed node

    /// Create a packed node for (X ::= α·δ, i, k, j) and attach it to `parent`.
    ///
    /// The packed node encodes the split: left child covers (i, k), right child covers (k, j).
    ///
    /// Structure (Scott et al. §3.2, mkPN):
    ///   - Create packed node p = (X ::= α·δ, k).
    ///   - Connect parent → p.
    ///   - Right child: the last symbol of α, spanning (k, j).
    ///   - Left child (if |α| ≥ 2):
    ///       - If |α| = 2: symbol/leaf node for α[0], spanning (i, k).
    ///       - If |α| > 2: intermediate node (X ::= β·xδ, i, k), where α = βx.
    ///   - If α = ε: epsilon leaf node.
    private func makePackedNode(label: NodeLabel, leftExtent: Int, pivot: Int, rightExtent: Int,
                                 parent: SPPFNode<NodeLabel>, in graph: SPPFGraph<NodeLabel>,
                                 bsr: Set<BSR<NodeLabel>>) {
        let packedNode = SPPFNode<NodeLabel>.packed(label: label, leftExtent: leftExtent, rightExtent: rightExtent, pivot: pivot)

        // Connect parent → packed node (idempotent — addEdge checks for duplicates).
        graph.addEdge(from: parent, to: packedNode)
        Logger.sppf.trace("    \(parent) -> \(packedNode)")

        let alpha = Array(label.symbols.prefix(label.position))

        // α = ε: epsilon production — attach a single epsilon leaf. The label is purely
        // for human-readable display; it uses whichever meta character this grammar is
        // configured with (`grammar.epsilon`, 'ε' by default, possibly 'λ' or otherwise) —
        // the underlying `Production.rule` this came from is `[]`, not a stored symbol.
        if alpha.isEmpty {
            let epsNode = SPPFNode<NodeLabel>.leaf(label: "\(grammar.epsilon)",
                                         leftExtent: leftExtent, rightExtent: rightExtent)
            graph.addEdge(from: packedNode, to: epsNode)
            Logger.sppf.trace("    \(packedNode) -> \(epsNode) [ε]")
            return
        }

        // Right child: last symbol of α, spanning (pivot, rightExtent).
        // (This is the symbol that was most recently recognised.)
        let rightChild = createNodeForSymbol(alpha.last!, leftExtent: pivot, rightExtent: rightExtent)
        graph.addEdge(from: packedNode, to: rightChild)
        Logger.sppf.trace("    \(packedNode) -> \(rightChild) [right]")

        // Left child: everything before the last symbol of α, spanning (leftExtent, pivot).
        if alpha.count == 1 {
            // Only one symbol in α — no left child needed; the right child IS the only child.
            // (Nothing to add.)
        } else if alpha.count == 2 {
            // Exactly two symbols: left child is a simple symbol/leaf node for α[0].
            let leftChild = createNodeForSymbol(alpha.first!, leftExtent: leftExtent, rightExtent: pivot)
            graph.addEdge(from: packedNode, to: leftChild)
            Logger.sppf.trace("    \(packedNode) -> \(leftChild) [left, |α|=2]")
        } else {
            // More than two symbols: left child is an intermediate node (X ::= β·xδ, i, k)
            // where α = βx (β = alpha[0..<count-1], x = alpha.last).
            let intermediateLabel = NodeLabel(
                goal: label.goal,
                symbols: label.symbols,
                position: label.position - 1   // dot moves one step left: α·δ → β·xδ
            )
            let leftChild = SPPFNode<NodeLabel>.intermediate(
                label: intermediateLabel,
                leftExtent: leftExtent,
                rightExtent: pivot
            )
            graph.addEdge(from: packedNode, to: leftChild)
            Logger.sppf.trace("    \(packedNode) -> \(leftChild) [left, intermediate]")
        }
    }

    // MARK: - Helper

    private func createNodeForSymbol(_ symbol: Symbol, leftExtent: Int, rightExtent: Int) -> SPPFNode<NodeLabel> {
        switch symbol {
        case .terminal(let t):
            return SPPFNode<NodeLabel>.leaf(label: t.description, leftExtent: leftExtent, rightExtent: rightExtent)
        case .nonTerminal(let nt):
            return SPPFNode<NodeLabel>.symbol(label: nt.name, leftExtent: leftExtent, rightExtent: rightExtent)
        case .metaSymbol(let meta):
            return SPPFNode<NodeLabel>.leaf(label: meta.description, leftExtent: leftExtent, rightExtent: rightExtent)
        }
    }
}
