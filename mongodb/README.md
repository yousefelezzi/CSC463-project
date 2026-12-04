# Phase 3: MongoDB (document part)

**Guiding question: Which sectors and regions are most at risk of water stress?**

| File | Purpose |
| --- | --- |
| `schema.md` | Document schema, a sample document from each collection, embed vs reference reasoning, validation rules and indexes. |
| `import.py` | Loads `data/clean/un_water_stress.json` and `data/clean/countries.csv` into the `water` database with pymongo. Creates the collections with `$jsonSchema` validators and checks the counts. |
| `queries.js` | 9 commented queries (M1–M9) for `mongosh`. |
| `indexes.js` | Creates the index `{ year: 1, total_stress_pct: -1 }` and shows its effect with `explain("executionStats")` before and after. |
| `requirements.txt` | Python driver (`pymongo`). |
| `outputs/` | Saved output of the three scripts from a clean run. |

## Reproduce

Requires MongoDB 6.0 or newer (local Community Server or a free Atlas cluster), `mongosh`, and Python 3.10+. Run from the **repository root**, after Phase 1, so that `data/clean/` exists.

```bash
python -m pip install -r mongodb/requirements.txt
python mongodb/import.py                     # ~5 s, prints counts and "Import OK"

mongosh "mongodb://localhost:27017" --quiet mongodb/queries.js
mongosh "mongodb://localhost:27017" --quiet mongodb/indexes.js
```

Save the outputs for the submission:

```bash
python mongodb/import.py > mongodb/outputs/import_output.txt
mongosh "mongodb://localhost:27017" --quiet mongodb/queries.js > mongodb/outputs/queries_output.txt
mongosh "mongodb://localhost:27017" --quiet mongodb/indexes.js > mongodb/outputs/indexes_output.txt
```

**MongoDB Atlas:** pass your connection string instead of the local one. Use `python mongodb/import.py --uri "mongodb+srv://<user>:<password>@<cluster>/"` and the same string in place of `mongodb://localhost:27017` for `mongosh`. Do not commit the password. You can also set it once with the `MONGODB_URI` environment variable. The database name is `water` (`--db` to change it in `import.py`; the `.js` files switch to `water` themselves).

The import is idempotent: it drops and recreates both collections every time. It stops with `Import FAILED` if the counts differ from the clean files: `countries` 219, `stress` 4,368 documents, 17,232 embedded sector readings, and 0 stress documents without a matching country.

**Import method:** Python/pymongo rather than `mongoimport`. The clean file has one flat record per country, year and activity. `import.py` groups the four activity records of a country-year into one document with an embedded `sectors` array. `mongoimport` can only load records one-to-one, so it would produce flat documents that copy the table shape.

## What goes where

| Clean file | MongoDB | PostgreSQL (Phase 2) |
| --- | --- | --- |
| `un_water_stress.json` | `stress`: the full nested UN record (attributes, dimensions, footnotes) embedded per country-year | `un_stress_observation`: scalar values and codes only |
| `countries.csv` | `countries`: reference documents with a GeoJSON capital | `country`, `region`, `income_level` |
| `world_bank_observations.csv`, `country_year.csv` | *(not stored)* | `wb_observation`, `indicator` |

The shared key with PostgreSQL is **`country_code`**: `stress.country_code` = `countries._id` = `water.country.country_code`. Phase 4 combines results through it.

## Queries

Each query in `queries.js` has a header comment listing its MongoDB features. The figures below come from the clean data (latest year 2023) and should match `outputs/queries_output.txt`.

| # | Shows | Features | Result in this snapshot |
| --- | --- | --- | --- |
| M1 | Countries at high/critical stress in 2023 where agriculture alone stays below 75%, so other sectors also push them into risk. | `$and`, `$or`, `$not`, `$elemMatch`, `$gte`, projection, sort | 8 countries: Bahrain (152.5%), Israel, Jordan, Tunisia, Barbados, Korea Rep., Iran and Eswatini. |
| M2 | The 10 most water-stressed countries in 2023 with only their sector values. | projection of embedded array fields, two-key sort, limit | Kuwait 3,850.5%, UAE 1,437.3%, Saudi Arabia 974.2%, Libya 817.1%, Qatar, Yemen, Bahrain, Algeria, Turkmenistan, Syria. |
| M3 | How much of the latest data is estimated or imputed, and how many records carry the UN `NaN` footnote. | `$in`, `$exists` on an array position, `$elemMatch`, `countDocuments`, `$unwind` + `$count` | In 2023, 136 of 182 country totals are estimated or imputed. 248 country-years carry a footnote, and there are 745 invalid readings. |
| M4 | Countries per FAO stress class in 2000, 2010 and 2023. | aggregation `$match`, `$group`, `$sort`, `$round` | Critical: 15 → 15 → 16 countries. Medium: 6 → 9 → 11. |
| M5 | For countries above 25% stress in 2023, each sector's average share of total stress and its worst case. | **`$unwind`** on `sectors`, `$addFields`, `$divide`, `$sort` + `$group` `$first` | Across 59 countries, agriculture causes 65.4% of stress on average, services 21.9% and industry 11.3%. |
| M6 | Share of countries at high/critical stress (>75%) per region in 2023 (regions with ≥5 countries). | **`$lookup`** to `countries`, `$group` + `$cond`, HAVING-style `$match` | MENA: 16 of 23 (69.6%). Then South Asia 16.7% and East Asia & Pacific 5.0%. No other region exceeds 5%. |
| M7 | Countries whose capital is within 1,500 km of Beirut, with their 2023 stress. | **geo query** `$geoNear` on the `2dsphere` index, `$lookup` with `let`/`pipeline` | 17 countries. Lebanon is medium (58.8%), but its nearest neighbours Syria (124.4%), Jordan (105.2%), Israel (119.6%) and Egypt (112.9%) are all critical. |
| M8 | The 10 largest increases in total stress from 2000 to 2023. | `$group` with conditional `$max` (pivot), `$subtract`, `$sort`, `$limit` | Kuwait +1,921.9 pp, then Qatar, Libya, Saudi Arabia, Yemen, Algeria, North Macedonia, South Africa, Mali and Tunisia. |
| M9 | For each country above 50% stress in 2023, the sector with the highest stress, then how many countries each sector dominates. | `$unwind`, `$sort`, two-stage `$group`, `$push` | Agriculture in 27 of 34 countries, services in 5 (incl. UAE, Qatar, Bahrain) and industry in 2 (Belgium, Lebanon). The same result as SQL Q6. |

## Index and explain()

`indexes.js` runs the query `find({ year: 2023, total_stress_pct: { $gt: 75 } }).sort({ total_stress_pct: -1 })` twice, without and then with the compound index `{ year: 1, total_stress_pct: -1 }`. Expected `explain("executionStats")` result (23 documents returned):

| | Plan | Docs examined | Keys examined |
| --- | --- | --- | --- |
| Before | `COLLSCAN` + in-memory `SORT` | 4,368 (every document) | 0 |
| After | `IXSCAN` on `year_1_total_stress_pct_-1`, no `SORT` stage | 23 | 23 |

The index matches the equality field first (`year`), then the range and sort field (`total_stress_pct`). One index therefore filters and returns rows already in sorted order. The time in milliseconds depends on the machine; the drop in documents examined is the point.

## Interpretation notes

- Stress above 100% is real: withdrawals exceed renewable supply, met by desalination, fossil groundwater or upstream inflow. These values are kept, not capped.
- Averages are pulled up by a few extreme values (Kuwait, UAE), so the queries rely on class counts, shares and per-country results.
- Most recent values are FAO estimates or imputations (M3), and several countries repeat the same value across years. Trends should be read as indicative.
