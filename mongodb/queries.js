// =============================================================================
// CSC463 Water use and scarcity: Phase 3, MongoDB queries (mongosh)
// Guiding question: Which sectors and regions are most at risk of water stress?
//
// Run from the repository root after `python mongodb/import.py`:
//     mongosh "mongodb://localhost:27017" --quiet mongodb/queries.js
// Save the output for the submission:
//     mongosh "mongodb://localhost:27017" --quiet mongodb/queries.js > mongodb/outputs/queries_output.txt
// For MongoDB Atlas, replace the URI with your connection string.
//
// Collections (see mongodb/schema.md):
//   stress     one document per country and year, sector readings embedded in "sectors"
//   countries  one document per country, _id = country_code, capital as GeoJSON Point
// Shared key: stress.country_code = countries._id (= PostgreSQL water.country.country_code)
//
// "Latest year" is 2023, the last year in the UN SDG 6.4.2 data.
// Stress is withdrawal / renewable freshwater in percent. FAO classes:
// <=25 no stress, 25-50 low, 50-75 medium, 75-100 high, >100 critical.
// =============================================================================

db = db.getSiblingDB("water");
const LATEST_YEAR = 2023;

function show(title, whatItShows, result) {
  print("\n" + "=".repeat(78));
  print(title);
  print(whatItShows);
  print("-".repeat(78));
  printjson(result);
}


// -----------------------------------------------------------------------------
// M1  Filter with comparison and logical operators
//     Features: $and, $or, $not, $elemMatch, $gte on an embedded array field
//     Shows: countries at high or critical stress in 2023 where agriculture ALONE
//     stays below the 75% "high" line, so other sectors also push them into risk.
// -----------------------------------------------------------------------------
const m1 = db.stress.find(
  {
    $and: [
      { year: LATEST_YEAR },
      { $or: [{ "stress_level.name": "High" }, { "stress_level.name": "Critical" }] },
      { sectors: { $not: { $elemMatch: { sector: "Agriculture", value: { $gte: 75 } } } } },
    ],
  },
  { _id: 0, country_code: 1, country_name: 1, total_stress_pct: 1, "stress_level.name": 1 }
).sort({ total_stress_pct: -1 }).toArray();

show(
  "M1  High/critical stress in 2023 that agriculture alone does not explain",
  `Matches: ${m1.length} countries. These need action beyond irrigation (municipal and industrial demand).`,
  m1
);


// -----------------------------------------------------------------------------
// M2  Projection and sorting
//     Features: inclusion projection of fields inside the embedded array,
//     sort on two keys, limit
//     Shows: the 10 most water-stressed countries in 2023 with their per-sector
//     stress, using only the fields needed (no attributes or footnotes).
// -----------------------------------------------------------------------------
const m2 = db.stress.find(
  { year: LATEST_YEAR, total_stress_pct: { $ne: null } },
  {
    _id: 0,
    country_name: 1,
    total_stress_pct: 1,
    "stress_level.name": 1,
    "sectors.sector": 1,
    "sectors.value": 1,
  }
).sort({ total_stress_pct: -1, country_code: 1 }).limit(10).toArray();

show(
  "M2  Top 10 most water-stressed countries in 2023, with sector breakdown",
  "Sorted by total stress, highest first. Values are percent of renewable freshwater withdrawn.",
  m2
);


// -----------------------------------------------------------------------------
// M3  Data quality counts on the nested attributes and footnotes
//     Features: $in, $exists on an array position, $elemMatch, countDocuments
//     Shows: how much of the evidence is estimated/imputed rather than reported,
//     and how many records carry the UN "NaN" footnote (kept, not deleted).
// -----------------------------------------------------------------------------
const m3 = {
  countries_2023: db.stress.countDocuments({ year: LATEST_YEAR }),
  countries_2023_total_is_estimated_or_imputed: db.stress.countDocuments({
    year: LATEST_YEAR,
    sectors: {
      $elemMatch: { sector: "All sectors", "attributes.observation_status": { $in: ["E", "I"] } },
    },
  }),
  country_years_with_a_footnote: db.stress.countDocuments({ "sectors.footnotes.0": { $exists: true } }),
  invalid_readings: db.stress.aggregate([
    { $unwind: "$sectors" },
    { $match: { "sectors.value_status": "invalid" } },
    { $count: "n" },
  ]).toArray()[0].n,
};

show(
  "M3  How reliable is the latest data?",
  "E = estimated value, I = imputed value (UN SDG observation status). Invalid readings are UN 'NaN' figures.",
  m3
);


// -----------------------------------------------------------------------------
// M4  Aggregation pipeline: $match, $group, $sort
//     Shows: how many countries fall in each FAO stress class in 2000, 2010 and
//     2023, i.e. whether water stress is spreading over time.
// -----------------------------------------------------------------------------
const m4 = db.stress.aggregate([
  { $match: { year: { $in: [2000, 2010, LATEST_YEAR] }, stress_level: { $ne: null } } },
  {
    $group: {
      _id: { year: "$year", level: "$stress_level.id", class: "$stress_level.name" },
      countries: { $sum: 1 },
      avg_stress_pct: { $avg: "$total_stress_pct" },
    },
  },
  { $sort: { "_id.year": 1, "_id.level": 1 } },
  {
    $project: {
      _id: 0,
      year: "$_id.year",
      stress_class: "$_id.class",
      countries: 1,
      avg_stress_pct: { $round: ["$avg_stress_pct", 1] },
    },
  },
]).toArray();

show(
  "M4  Countries per FAO stress class in 2000, 2010 and 2023",
  "One row per year and class, in class order.",
  m4
);


// -----------------------------------------------------------------------------
// M5  $unwind on the embedded sectors array
//     Features: $unwind, $match on unwound elements, $addFields, $divide,
//     $sort + $group with $first, $round
//     Shows: for countries above 25% stress in 2023, which sector causes the
//     largest share of their stress on average, and the worst single case.
// -----------------------------------------------------------------------------
const m5 = db.stress.aggregate([
  { $match: { year: LATEST_YEAR, total_stress_pct: { $gt: 25 } } },
  { $unwind: "$sectors" },
  { $match: { "sectors.sector": { $ne: "All sectors" }, "sectors.value": { $ne: null } } },
  { $addFields: { share_of_total: { $divide: ["$sectors.value", "$total_stress_pct"] } } },
  { $sort: { "sectors.value": -1 } },
  {
    $group: {
      _id: "$sectors.sector",
      countries: { $sum: 1 },
      avg_share_of_stress: { $avg: "$share_of_total" },
      avg_sector_stress_pct: { $avg: "$sectors.value" },
      max_sector_stress_pct: { $first: "$sectors.value" },
      most_stressed_country: { $first: "$country_name" },
    },
  },
  { $sort: { avg_share_of_stress: -1 } },
  {
    $project: {
      _id: 0,
      sector: "$_id",
      countries: 1,
      avg_share_of_stress_pct: { $round: [{ $multiply: ["$avg_share_of_stress", 100] }, 1] },
      avg_sector_stress_pct: { $round: ["$avg_sector_stress_pct", 1] },
      max_sector_stress_pct: 1,
      most_stressed_country: 1,
    },
  },
]).toArray();

show(
  "M5  Which sector drives stress? (countries above 25% total stress, 2023)",
  "avg_share_of_stress_pct = average of (sector stress / total stress) across those countries.",
  m5
);


// -----------------------------------------------------------------------------
// M6  $lookup: join the country reference documents to get the region
//     Features: $lookup, $unwind, $group with $cond, HAVING-style $match,
//     computed percentage
//     Shows: which regions have the largest share of countries at high or
//     critical stress (>75%) in 2023 (regions with at least 5 countries).
// -----------------------------------------------------------------------------
const m6 = db.stress.aggregate([
  { $match: { year: LATEST_YEAR, total_stress_pct: { $ne: null } } },
  { $lookup: { from: "countries", localField: "country_code", foreignField: "_id", as: "country" } },
  { $unwind: "$country" },
  {
    $group: {
      _id: "$country.region",
      countries: { $sum: 1 },
      high_or_critical: { $sum: { $cond: [{ $gt: ["$total_stress_pct", 75] }, 1, 0] } },
      avg_stress_pct: { $avg: "$total_stress_pct" },
      max_stress_pct: { $max: "$total_stress_pct" },
    },
  },
  { $match: { countries: { $gte: 5 } } },
  {
    $project: {
      _id: 0,
      region: "$_id",
      countries: 1,
      high_or_critical: 1,
      pct_high_or_critical: { $round: [{ $multiply: [{ $divide: ["$high_or_critical", "$countries"] }, 100] }, 1] },
      avg_stress_pct: { $round: ["$avg_stress_pct", 1] },
      max_stress_pct: 1,
    },
  },
  { $sort: { pct_high_or_critical: -1, region: 1 } },
]).toArray();

show(
  "M6  Regions most at risk in 2023 (join stress -> countries)",
  "Averages are pulled up by a few extreme values (e.g. Kuwait), so read the class counts first.",
  m6
);


// -----------------------------------------------------------------------------
// M7  Geospatial query ($geoNear on the 2dsphere index) + $lookup with a pipeline
//     Shows: the countries whose capital is within 1,500 km of Beirut and their
//     2023 water stress, i.e. Lebanon's regional water-stress neighbourhood.
// -----------------------------------------------------------------------------
const BEIRUT = { type: "Point", coordinates: [35.5134, 33.8872] }; // [longitude, latitude]

const m7 = db.countries.aggregate([
  {
    $geoNear: {
      near: BEIRUT,
      key: "capital.location",
      distanceField: "distance_m",
      maxDistance: 1500 * 1000, // metres
      spherical: true,
    },
  },
  {
    $lookup: {
      from: "stress",
      let: { cc: "$_id" },
      pipeline: [
        { $match: { $expr: { $and: [{ $eq: ["$country_code", "$$cc"] }, { $eq: ["$year", LATEST_YEAR] }] } } },
        { $project: { _id: 0, total_stress_pct: 1, stress_class: "$stress_level.name" } },
      ],
      as: "stress_2023",
    },
  },
  { $unwind: { path: "$stress_2023", preserveNullAndEmptyArrays: true } },
  {
    $project: {
      _id: 0,
      country_code: "$_id",
      country: "$name",
      capital: "$capital.city",
      distance_km: { $round: [{ $divide: ["$distance_m", 1000] }, 0] },
      total_stress_pct: "$stress_2023.total_stress_pct",
      stress_class: "$stress_2023.stress_class",
    },
  },
]).toArray();

show(
  "M7  Water stress within 1,500 km of Beirut (2023)",
  `Matches: ${m7.length} countries, nearest first. Distance is capital to capital.`,
  m7
);


// -----------------------------------------------------------------------------
// M8  Trend: change in total stress from 2000 to 2023
//     Features: $group with conditional $max to pivot two years, $match,
//     $subtract, $sort, $limit
//     Shows: the 10 countries whose water stress increased most since 2000.
// -----------------------------------------------------------------------------
const m8 = db.stress.aggregate([
  { $match: { year: { $in: [2000, LATEST_YEAR] }, total_stress_pct: { $ne: null } } },
  {
    $group: {
      _id: "$country_code",
      country: { $first: "$country_name" },
      stress_2000: { $max: { $cond: [{ $eq: ["$year", 2000] }, "$total_stress_pct", null] } },
      stress_2023: { $max: { $cond: [{ $eq: ["$year", LATEST_YEAR] }, "$total_stress_pct", null] } },
    },
  },
  { $match: { stress_2000: { $ne: null }, stress_2023: { $ne: null } } },
  { $addFields: { change_pp: { $round: [{ $subtract: ["$stress_2023", "$stress_2000"] }, 2] } } },
  { $sort: { change_pp: -1, _id: 1 } },
  { $limit: 10 },
  { $project: { _id: 0, country_code: "$_id", country: 1, stress_2000: 1, stress_2023: 1, change_pp: 1 } },
]).toArray();

show(
  "M8  Largest increases in total water stress, 2000 -> 2023",
  "change_pp = percentage-point change in total stress.",
  m8
);


// -----------------------------------------------------------------------------
// M9  Dominant sector per at-risk country ($unwind, two-stage $group)
//     Shows: for each country above 50% stress in 2023, the single sector with
//     the highest stress, then how many countries each sector dominates.
// -----------------------------------------------------------------------------
const m9 = db.stress.aggregate([
  { $match: { year: LATEST_YEAR, total_stress_pct: { $gt: 50 } } },
  { $unwind: "$sectors" },
  { $match: { "sectors.sector": { $ne: "All sectors" }, "sectors.value": { $ne: null } } },
  { $sort: { country_code: 1, "sectors.value": -1 } },
  { $group: { _id: "$country_code", dominant_sector: { $first: "$sectors.sector" } } },
  { $sort: { _id: 1 } },
  { $group: { _id: "$dominant_sector", countries: { $sum: 1 }, country_codes: { $push: "$_id" } } },
  { $sort: { countries: -1 } },
  { $project: { _id: 0, dominant_sector: "$_id", countries: 1, country_codes: 1 } },
]).toArray();

show(
  "M9  Dominant sector among countries above 50% stress (2023)",
  "Same question as SQL Q6, answered on the document model.",
  m9
);

print("\nDone: 9 queries (M1-M9). Index and explain() demo: mongodb/indexes.js");
