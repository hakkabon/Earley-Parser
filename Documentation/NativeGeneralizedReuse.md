# Phase 11: Native generalized reuse

Earley chart facts are retained by stable fact identity. Scanner facts name the
stable tokens that justify them, while predictor and completer facts name the
chart facts they depend on. Changing a token removes its direct users and the
complete reverse-dependency closure. Independent facts retain their stored
values and, when those values are reference types, their object identity.

Every chart is bound to `EarleyParser.incrementalArtifactIdentity`, a stable
fingerprint of the start symbol and production multiset. Rebinding to another
grammar clears all native facts and reports `incompatibleArtifact`; no chart
state crosses grammar boundaries.

After rebuilding the invalidated closure,
`EarleyChartInvalidation.executionEvidence(rebuiltFactCount:)` reports native
chart-fact reuse through the shared Phase 9 evidence schema. Differential tests
compare the resulting fact graph and payloads with a clean reconstruction.

Stable token identity remains owned by the lexer or language kit. Earley-Parser
accepts those identities directly. Convenience parsing without supplied
identities conservatively aligns equal prefix and suffix terminals and assigns
new identities to the changed middle.

## Phase 25: live chart execution

`EarleyIncrementalSession` records the real Earley items produced by scanner,
predictor, and completer closure. Each completed chart column retains its BSR
contribution. A token edit invalidates the actual suffix facts through the
dependency index, retains columns through the last unchanged prefix token, and
continues the normal construction loop from there. SPPF extraction consumes the
combined retained and rebuilt BSR set; differential tests compare both BSR and
the portable forest with a clean parse.

The current safe reuse frontier is a contiguous prefix. Facts beyond the first
changed token are invalidated even when later token identities converge,
because Earley item origins and forest extents are positional. Reusing shifted
suffix graphs requires an explicit extent-relocation proof and is not claimed.

## Forest inspection

`EarleyForestInspection` projects an existing native `ParseResult<NodeLabel>` or
`EarleyIncrementalParseResult` for display. It exports the SPPF once and retains
only the portable `ParseForestSnapshot` and immutable, Sendable values. A snapshot
initializer also accepts an already-exported forest. No initializer parses input,
changes a session, or constructs a second graph or cache.

Rows preserve forest-node order and extents. Their familiar `predict`, `scan` and
`complete` action names classify symbol, token and intermediate/packed nodes;
they are **not chronological predictor/scanner/completer events**. An acceptance
row follows a present forest and uses the caller's active start symbol. A nil
forest has no node or acceptance rows, including when acceptance was supplied
independently. An empty but present accepted forest still gets an acceptance row.

Incremental inspection prepends a display-only `reuse` marker with ID `-1` and
cursor `reusedChartColumnCount - 1`. The initial column is included in this count.
Node-row IDs remain their array indices; the marker changes neither the forest
nor native BSR entries. Native incremental evidence remains on the execution
result and is not reconstructed from display rows.

`bsrEntryCount`, `forestNodeCount` and `displayEventCount` have distinct units.
`acceptedTokenCount` is the supplied whole-input token count on acceptance and
zero on rejection, not a consumed-prefix measurement. Token extents remain token
coordinates; source mapping is the consumer's separate responsibility.

Release tests cover fixed display rows and label fallbacks, native rejection,
nullable and ambiguous forests, a non-PL/0 start symbol, nil versus empty forests,
retained chart columns and reset. All **93 release tests** pass. This extraction
leaves parsing, recovery and cache invalidation behavior unchanged.
