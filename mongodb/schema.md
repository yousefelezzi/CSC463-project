# Phase 3: MongoDB document schema

**Guiding question: Which sectors and regions are most at risk of water stress?**

The UN SDG 6.4.2 water-stress data (`data/clean/un_water_stress.json`) is semi-structured. Every reading has nested `attributes` (nature, observation status, units), nested `dimensions` (activity, reporting type) and a `footnotes` array of varying length. PostgreSQL keeps only the scalar codes it needs for filtering. MongoDB stores the full nested record.

Database: `water`. Two collections, linked by `country_code`.

```
countries (219)                          stress (4,368)
┌──────────────────────────────┐          ┌──────────────────────────────────────────┐
│ _id: "LBN"  (country_code)   │ 1 ──── * │ _id: "LBN_2023"                          │
│ name, iso2, region,          │          │ country_code: "LBN"   ← reference        │
│ income_level                 │          │ year, total_stress_pct, stress_level     │
│ capital { city,              │          │ sectors: [  ← embedded array (1–4)       │
│   location: GeoJSON Point }  │          │   { sector, activity{…}, value,          │
└──────────────────────────────┘          │     attributes{…}, footnotes[…], … } ]   │
                                          └──────────────────────────────────────────┘
```

## `stress`: one document per country and year

The grain is country × year: 182 countries × 24 years (2000–2023) = 4,368 documents. That year's readings for each sector are embedded, 17,232 readings in total.

```json
{
  "_id": "LBN_2023",
  "country_code": "LBN",
  "un_area_code": 422,
  "country_name": "Lebanon",
  "source_country_name": "Lebanon",
  "year": 2023,
  "total_stress_pct": 58.79,
  "stress_level": { "id": 3, "name": "Medium" },
  "sector_count": 4,
  "sectors": [
    {
      "sector": "All sectors",
      "activity": { "code": "TOTAL", "name": "No breakdown", "sdmx": "_T" },
      "reporting_type": "G",
      "value": 58.79,
      "raw_value": "58.79",
      "unit": "percent",
      "value_status": "observed",
      "outlier_iqr": false,
      "attributes": { "nature": "E", "observation_status": "I", "units": "PERCENT" },
      "footnotes": [],
      "source": "Food and Agriculture Organisation of United Nations (FAO)"
    },
    { "sector": "Agriculture",          "value": 22.37, "...": "same fields" },
    { "sector": "Industry",             "value": 28.76, "...": "same fields" },
    { "sector": "Services & municipal", "value": 7.67,  "...": "same fields" }
  ]
}
```

| Field | Meaning |
| --- | --- |
| `country_code` | World Bank 3-letter code. The shared key with `countries` and with PostgreSQL. |
| `un_area_code` | UN M49 area code from the source, kept for traceability. |
| `total_stress_pct` | Copy of the "All sectors" value, or `null` if the UN figure is `NaN`. Duplicated at the top level so it can be indexed and sorted without unwinding. |
| `stress_level` | FAO class from the same thresholds as PostgreSQL `stress_level`: ≤25 no stress, 25–50 low, 50–75 medium, 75–100 high, >100 critical. |
| `sectors[]` | One element per UN activity reported that year. Most countries have 4. Andorra, Bosnia and Herzegovina and French Guiana have only the total (1), and Brunei has 3. |
| `sectors[].value` | Analytic value in percent, or `null` when `value_status` is `invalid` (the 745 UN `NaN` figures). `raw_value` keeps the source text. |
| `sectors[].attributes` | Nested UN attributes. `observation_status` E = estimated, I = imputed, A = normal (country reported), O = missing. |
| `sectors[].footnotes` | Variable-length array of UN footnotes. Empty for most readings. |

## `countries`: one document per country

```json
{
  "_id": "LBN",
  "name": "Lebanon",
  "iso2": "LB",
  "region": "Middle East, North Africa, Afghanistan & Pakistan",
  "income_level": "Lower middle income",
  "metadata_source": "World Bank",
  "capital": {
    "city": "Beirut",
    "location": { "type": "Point", "coordinates": [35.5134, 33.8872] }
  }
}
```

`capital.location` is GeoJSON (`[longitude, latitude]`) with a `2dsphere` index, so geo queries work (query M7). Eight economies have no capital coordinates in the World Bank metadata, so their `location` is omitted. Two of them, French Guiana and Réunion, also have no region or income. Empty values are stored as `null` or left out, never as empty strings.

## Embed or reference, and why

**Embedded: the sector readings inside each country-year (`sectors[]`).**

- They are always read together. Every question here (which sector drives stress, how big a share it is) compares the sectors of the same country in the same year. One document read returns all of them, with no join.
- The array is small and bounded: at most 4 elements, because the UN code list has exactly 4 activities. It cannot grow without limit, so documents stay far below the 16 MB limit.
- The readings belong to that country-year. They have no meaning on their own, are never shared between documents, and are loaded once and not updated separately.
- The nested `attributes` and variable-length `footnotes` keep their natural shape. In SQL these would need extra tables or be dropped, which is what Phase 2 did.

**Referenced: the country (region, income, capital) through `country_code`.**

- One country is used by 24 year documents. Copying region and income into every one would repeat the same facts 24 times and risk inconsistency.
- Region and income come from a different source (World Bank) and change on their own schedule, since the World Bank reclassifies income groups every year. Updating one `countries` document is enough.
- `countries` has its own access paths that `stress` does not need, such as the geo index on capitals.
- The join is still cheap when needed: `$lookup` on `_id` (query M6, M7).

**Duplicated on purpose (extended reference pattern):** `country_name` and `total_stress_pct`/`stress_level` are copied onto each stress document. Names do not change, and having the total at the top level lets the compound index `{ year: 1, total_stress_pct: -1 }` serve the main "latest year, highest stress" access path without `$unwind`.

**Not stored in MongoDB:** the World Bank country-year panel (`world_bank_observations.csv`). It is flat and tabular, so it lives in PostgreSQL. MongoDB holds the nested UN records. Phase 4 joins the two through `country_code`.

## Validation and indexes

`import.py` creates both collections with a `$jsonSchema` validator (`validationAction: "error"`). Inserts are rejected if `country_code` is not 3 upper-case letters or digits, `year` is outside 2000–2100, `sectors` is empty or has more than 4 elements, a sector name is not one of the four known sectors, `value_status` is not `observed`/`invalid`, or a stress value is negative.

| Collection | Index | Purpose |
| --- | --- | --- |
| `stress` | `_id` (default) | `"LBN_2023"` style key |
| `stress` | `{ country_code: 1, year: 1 }` unique | one document per country and year, fast per-country lookups and `$lookup` from `countries` |
| `stress` | `{ year: 1, total_stress_pct: -1 }` | created in `indexes.js`; the explain() demo |
| `countries` | `_id` (default) | the shared key, target of `$lookup` |
| `countries` | `{ "capital.location": "2dsphere" }` | `$geoNear` (M7) |
| `countries` | `{ region: 1 }` | region filters |
