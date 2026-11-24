# Phase 2: PostgreSQL (relational part)

**Guiding question: Which sectors and regions are most at risk of water stress?**

| File | Purpose |
| --- | --- |
| `schema.sql` | Creates schema `water`: 13 tables in 3NF with PK/FK, `NOT NULL`, `CHECK` and `UNIQUE` constraints. Idempotent, since it drops and recreates the schema. |
| `load.sql` | Loads `data/clean/` and the UN/WB code lists into the tables in one transaction, with row-count and mapping checks. |
| `queries.sql` | 12 commented analytical queries, including the Power BI views. |
| `er_diagram.md` | ER diagram (Mermaid, rendered by GitHub) and the 3NF justification. |
| `outputs/` | Saved output of `load.sql` and `queries.sql` from a clean run. |

## Reproduce

Requires PostgreSQL 15+ and `psql`. Run from the **repository root**, because the `\copy` paths are relative to it. Phase 1 outputs must already exist in `data/clean/`.

```bash
createdb water
psql -d water -v ON_ERROR_STOP=1 -f sql/schema.sql
psql -d water -v ON_ERROR_STOP=1 -f sql/load.sql      # ~2 s, prints row counts
psql -d water -v ON_ERROR_STOP=1 -f sql/queries.sql   # runs Q1–Q12, creates the views
```

Add `-h`, `-U` and `-p` if your server is not the local default. On Windows, run the same commands in a terminal where `psql` is on the `PATH`. In pgAdmin or DBeaver, open each file and execute it as a script, but note that `\copy` and `\echo` are `psql` commands. `load.sql` uses client-side `\copy`, so no superuser rights or server file access is needed.

Expected row counts after loading: `country` 219, `un_area` 211, `indicator` 8, `wb_observation` 114,576, `un_stress_observation` 17,232. The load rolls back if any count differs from the CSVs, or if a region or income name fails to map.

## What goes where

| Clean file | Table(s) | Notes |
| --- | --- | --- |
| `countries.csv` | `region`, `income_level`, `country` | Region and income names are stored once and referenced by key. |
| `country_crosswalk.csv` | `un_area` | UN area code to WB country code, one-to-one for countries. Aggregates have a `NULL` country. |
| `world_bank_observations.csv` | `wb_observation`, `indicator` | Unit and source file depend on the indicator only, so they live in `indicator`. Missing cells are kept with status `missing`, so coverage gaps stay queryable. |
| `un_water_stress.csv` | `un_stress_observation`, `activity`, `sector` | Only the scalar `Nature` / `Observation Status` codes are kept. The nested attributes, dimensions and footnotes go to MongoDB (Phase 3). |
| `data/raw/sdg_642_codelists.json` | `activity`, `reporting_type`, `nature`, `observation_status` | Parsed with `jsonb` inside `load.sql`. |
| `country_year.csv` | *(not stored)* | Rebuilt by the view `vw_powerbi_country_year`. A test showed it identical to the CSV (14,321 rows). |
| `un_aggregates.csv` | *(not loaded)* | UN group totals are an audit export, not country facts. |

Project-defined lookups (in `load.sql`):

- **`sector`**: All sectors, Agriculture, Industry, Services & municipal. This lines up UN activities with WB withdrawal-share indicators for display. The two sources have different denominators and are never added together.
- **`stress_level`**: FAO SDG 6.4.2 severity classes. Up to 25% is no stress, 25–50 low, 50–75 medium, 75–100 high, and above 100 critical.

The shared key with MongoDB (Phase 4) is **`country_code`**, the 3-character World Bank economy code. For UN records, it is reached through `un_area`.

## Queries

Each query in `queries.sql` has a header comment listing its SQL features. The sentence below says what it shows. The figures come from `outputs/queries_output.txt`: the latest UN year is 2023, and the latest year with both UN and WB data is 2022 (2023 for population).

| # | Shows | Features | Result in this snapshot |
| --- | --- | --- | --- |
| Q1 | The 15 countries with the highest total water stress in the latest year, with region, income and FAO severity class. | CTE, 5-table JOIN, range join | All 15 are *critical* (>100%). 12 are in the Middle East & North Africa region, led by Kuwait (3,850%). |
| Q2 | For each region with ≥5 reporting countries, how many countries are at high/critical stress and the median stress. | JOIN, GROUP BY + HAVING, median, FILTER | MENA: 16 of 23 countries (69.6%) at high/critical, median 113%. No other region exceeds 17%. |
| Q3 | Among countries above 25% stress, the average share of each country's stress caused by agriculture, industry and services. | CTEs, 5-table JOIN, window SUM | Agriculture leads in every region: 56% (Europe & Central Asia) to 89% (South Asia). |
| Q4 | The three most stressed countries inside each region. | Window RANK, subquery | Gives regional hotspots such as Korea Rep. (85%), Sri Lanka (91%), Sudan (119%) and Barbados (88%). |
| Q5 | The 10 countries whose total stress rose most since their first reported year, with a 3-year moving average. | FIRST/LAST_VALUE, moving AVG, window frame | Kuwait +1,922 pp, then Qatar, Libya, Saudi Arabia and Yemen. Outside the Gulf: Algeria, Cabo Verde, North Macedonia, South Africa and Mali. |
| Q6 | For countries above 50% stress, which sector is the single largest source of stress, by region. | CTEs, ROW_NUMBER, ROLLUP, FILTER | Agriculture dominates in 27 of 34 countries, services in 5 and industry in 2. |
| Q7 | Countries with "double risk": stress above 75% and renewable water below 1,000 m³ per person. | CTEs, scalar subquery, pivot, cross-source JOIN | 18 countries. The most populous are Pakistan (244 M), Egypt, Sudan and Algeria. |
| Q8 | Population living under high/critical stress per region, and each region's share of everyone exposed. | CTE, cross-source JOIN, GROUP BY + HAVING, window SUM OVER () | 661 M people in MENA (83% of the region's population, 80% of all exposed people). |
| Q9 | How many of the latest values are reported country data versus FAO estimates or imputations, by region. | JOINs to code lists, GROUP BY + HAVING | At most 48% of values are country-reported (Europe & Central Asia). Sub-Saharan Africa is at 13%, and South Asia and North America at 0% (all estimated or imputed). |
| Q10 | How closely the World Bank stress indicator agrees with the UN figure, and the biggest disagreements. | CTE, corr(), subquery | r = 0.846 over 3,953 country-years, and 83.8% are within 1 pp. Large gaps include Yemen, Mali, Morocco and Egypt, so the two sources are not interchangeable. |
| Q11 | Population-weighted share of freshwater withdrawals going to agriculture, industry and domestic use, by region. | CTE pivot, DISTINCT ON, JOINs | Agriculture takes 90% of withdrawals in South Asia and 85% in MENA. In Europe & Central Asia and North America, industry is as large or larger. |
| Q12 | Creates the three views Power BI imports, plus a check query. | CREATE VIEW | `vw_powerbi_country` (dimension), `vw_powerbi_stress` (UN fact, 16,487 rows), `vw_powerbi_country_year` (WB fact, 14,321 rows). |

### Power BI model

```
vw_powerbi_country (1) ──< vw_powerbi_stress        [country_code]
                   (1) ──< vw_powerbi_country_year  [country_code]
water.sector       (1) ──< vw_powerbi_stress        [sector_id]
water.stress_level (1) ──< vw_powerbi_stress        [stress_level_id]
```

In `vw_powerbi_stress`, rows where `is_total = true` (All sectors) overlap the three sector rows. Filter on `is_total` in DAX measures instead of summing every row.

## Interpretation notes

- Stress above 100% is real: withdrawals exceed renewable supply, through desalination, fossil groundwater or upstream inflow. These values are retained, not capped.
- Averages are distorted by a few extreme values, so the queries use the median, class counts or per-country shares.
- Q9 shows most recent values are FAO estimates or imputations, and several countries repeat the same value across years (Q5 moving averages equal the latest value). Trends should be read as indicative.
