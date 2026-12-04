// =============================================================================
// CSC463 Water use and scarcity: Phase 3, index + explain() demo (mongosh)
//
// Run from the repository root after `python mongodb/import.py`:
//     mongosh "mongodb://localhost:27017" --quiet mongodb/indexes.js
// Save the output for the submission:
//     mongosh "mongodb://localhost:27017" --quiet mongodb/indexes.js > mongodb/outputs/indexes_output.txt
//
// The query: "countries at high or critical water stress (>75%) in 2023,
// highest first". It runs once WITHOUT a supporting index and once WITH the
// compound index { year: 1, total_stress_pct: -1 }, and prints what
// explain("executionStats") reports each time.
//
// Expected effect (4,368 stress documents, 23 matches):
//   before: COLLSCAN + in-memory SORT, ~4,368 documents examined
//   after:  IXSCAN on year_1_total_stress_pct_-1, ~23 keys and 23 documents
//           examined, no SORT stage (the index already returns them in order)
// Exact milliseconds depend on your machine.
// =============================================================================

db = db.getSiblingDB("water");

const INDEX_NAME = "year_1_total_stress_pct_-1";
const FILTER = { year: 2023, total_stress_pct: { $gt: 75 } };
const SORT = { total_stress_pct: -1 };

// Collect every plan stage name (and index name) from a winning plan.
// Works for both the classic engine and the slot-based engine (queryPlan) output.
function planStages(node, out = []) {
  if (!node || typeof node !== "object") return out;
  if (node.stage) out.push(node.indexName ? `${node.stage}(${node.indexName})` : node.stage);
  if (node.queryPlan) planStages(node.queryPlan, out);
  if (node.inputStage) planStages(node.inputStage, out);
  if (Array.isArray(node.inputStages)) node.inputStages.forEach((s) => planStages(s, out));
  return out;
}

function summarise(label) {
  const ex = db.stress.find(FILTER).sort(SORT).explain("executionStats");
  const s = ex.executionStats;
  return {
    run: label,
    winning_plan: planStages(ex.queryPlanner.winningPlan).join(" <- "),
    nReturned: s.nReturned,
    totalKeysExamined: s.totalKeysExamined,
    totalDocsExamined: s.totalDocsExamined,
    executionTimeMillis: s.executionTimeMillis,
  };
}

// Start from a clean state so the script can be re-run.
if (db.stress.getIndexes().some((ix) => ix.name === INDEX_NAME)) {
  db.stress.dropIndex(INDEX_NAME);
}

print("Query: db.stress.find(" + JSON.stringify(FILTER) + ").sort(" + JSON.stringify(SORT) + ")\n");

const before = summarise("1) before index");

db.stress.createIndex({ year: 1, total_stress_pct: -1 }, { name: INDEX_NAME });

const after = summarise("2) after index");

printjson([before, after]);

print(
  `\nDocuments examined: ${before.totalDocsExamined} -> ${after.totalDocsExamined} ` +
  `(${(before.totalDocsExamined / Math.max(after.totalDocsExamined, 1)).toFixed(0)}x fewer).`
);

print("\nIndexes now on stress:");
printjson(db.stress.getIndexes().map((ix) => ({ name: ix.name, key: ix.key, unique: ix.unique || false })));
print("Indexes on countries:");
printjson(db.countries.getIndexes().map((ix) => ({ name: ix.name, key: ix.key })));

// The index stays in place: it also serves M1/M2-style "latest year, sorted by
// stress" queries. Remove it with: db.stress.dropIndex("year_1_total_stress_pct_-1")
