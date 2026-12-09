# Water use and scarcity

**Guiding question: Which sectors and regions are most at risk of water stress?**

This repository is the full project: Phase 1 (raw data, profiles, a reproducible Python cleaning script, a cleaning log, before/after evidence, and clean CSV/JSON files), Phase 2 (PostgreSQL schema, load script, queries and Power BI views in `sql/`), Phase 3 (MongoDB schema, pymongo import, queries and an index demo in `mongodb/`), Phase 4 (`integration/`, which links the two stores on `country_code` and compares them) and Phase 5 (the Power BI dashboard in `powerbi/`). The written report is `report.pdf`, the presentation is `slides.pdf`, and who did what is in `contributions.md`.

**Key result:** the Middle East, North Africa, Afghanistan & Pakistan region is the most at risk (16 of 23 countries at high or critical stress in 2023), and agriculture is the sector that drives stress in 27 of the 34 countries above 50%.

**Team:** Hamza El Hallak, Youssef El Ezzi, Adam Al Dayekh, Ara Dishjekian. Course: CSC463 Introduction to Data Science (Dr. Seifeddine Kadry).

## Reproduce Phase 1

Use Python 3.10 or newer. From the repository root:

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe cleaning/clean.py
.\.venv\Scripts\python.exe -m unittest discover -s tests -v
```

On macOS/Linux, use `.venv/bin/python` instead. No database, credentials, network access or Jupyter installation is needed to clean the bundled snapshot. Validation used Python 3.12 and pandas 3.0.1.

The script regenerates `data/clean/` and `cleaning/reports/` without modifying `data/raw/`. Optional `--raw-dir`, `--output-dir`, and `--reports-dir` arguments accept other paths. Conflicting observation keys stop the run for investigation.

## Reproduce Phase 2 (PostgreSQL)

Requires PostgreSQL 15+ with `psql`. Run from the repository root after Phase 1:

```bash
createdb water
psql -d water -v ON_ERROR_STOP=1 -f sql/schema.sql
psql -d water -v ON_ERROR_STOP=1 -f sql/load.sql
psql -d water -v ON_ERROR_STOP=1 -f sql/queries.sql
```

See [`sql/README.md`](sql/README.md) for the table mapping, the 12 queries and what each one shows, and the Power BI views. The ER diagram is in [`sql/er_diagram.md`](sql/er_diagram.md).

## Reproduce Phase 3 (MongoDB)

Requires MongoDB 6.0+ (local Community Server or a free Atlas cluster) and `mongosh`. Run from the repository root after Phase 1:

```bash
python -m pip install -r mongodb/requirements.txt
python mongodb/import.py
mongosh "mongodb://localhost:27017" --quiet mongodb/queries.js
mongosh "mongodb://localhost:27017" --quiet mongodb/indexes.js
```

See [`mongodb/README.md`](mongodb/README.md) for the 9 queries, the index and `explain()` results, and Atlas connection options. The document schema and embed vs reference reasoning are in [`mongodb/schema.md`](mongodb/schema.md).

## Reproduce Phase 4 (integration)

Run after Phases 2 and 3, with both databases running:

```bash
python -m pip install -r integration/requirements.txt
python integration/combine.py
```

It joins one PostgreSQL result (World Bank population and renewable water) with one MongoDB result (UN stress, dominant sector and data quality) on `country_code`, and writes `integration/outputs/country_risk.csv` and `region_risk.csv` for Power BI. See [`integration/README.md`](integration/README.md). The 1-page SQL vs MongoDB comparison is [`integration/comparison.md`](integration/comparison.md).

## Open Phase 5 (Power BI)

Requires Power BI Desktop (Windows). Open `powerbi/water_stress_dashboard.pbix`. The report has three pages: Overview, Sectors, and Trends and data trust. The data model uses the three PostgreSQL views (`vw_powerbi_country`, `vw_powerbi_stress`, `vw_powerbi_country_year`) and the two integration CSVs (`integration/outputs/country_risk.csv`, `region_risk.csv`) that carry the MongoDB results. To refresh from PostgreSQL, run Phases 1 to 4 first, then change the data source to your own server in Power BI (Transform data > Data source settings). PDF exports of the dashboard are in `powerbi/` (`water_stress_dashboard.pdf` and one file per page). The Azure map visual does not render in PDF export.

## Sources and acquisition

The raw files were supplied in the local `water-project.zip` archive and copied without changing their contents. macOS `.DS_Store` and `__MACOSX` files are excluded. The original download time was not recorded. World Bank CSV headers give an update date of **2026-11-11**, which is not a claimed acquisition date. `cleaning/reports/raw_manifest.json` records source file SHA-256 hashes and sizes.

| Source | Content | Reference |
| --- | --- | --- |
| UN Statistics SDG API | 20,016 water stress observations, 2000–2023, with nested dimensions, attributes and footnotes | [Series endpoint](https://unstats.un.org/SDGAPI/v1/sdg/Series/Data?seriesCode=ER_H2O_STRESS&page=1&pageSize=1000) |
| UN SDG code lists | Activity, reporting type, unit and observation code descriptions | `data/raw/sdg_642_codelists.json`, saved with the source response |
| World Bank WDI | Eight country-by-year CSV exports, plus country/indicator metadata | [World Development Indicators](https://databank.worldbank.org/source/world-development-indicators) |
| World Bank country API | Country names, regions, incomes and capital coordinates | [Country endpoint](https://api.worldbank.org/v2/country?format=json&per_page=400) |

`cleaning/original_acquisition.py` preserves the supplied UN/country download script as provenance. It requires `requests`, uses paths relative to the current directory, and overwrites matching JSON files. Do not rerun it against the bundled snapshot. It does not download the eight WDI exports. To refresh those, download each indicator's CSV export from World Bank into a **new** raw directory following the existing folder structure, then use `--raw-dir`. A refreshed source release may change results.

The **20,016 actual UN records alone** exceed the 10,000-record requirement. Wide WDI rows and reshaped year cells are counted separately; missing year cells are not claimed as observations. These are two distribution sources, but water indicators may share FAO/AQUASTAT origins and are not independent measurements.

## Deliverables

| Location | Contents |
| --- | --- |
| `data/raw/` | Original UN JSON, World Bank CSVs and source metadata |
| `cleaning/clean.py` | Reproducible cleaning script |
| `cleaning/reports/report.md` | Generated results and before/after summary tables |
| `cleaning/reports/data_profile.csv` | Raw/clean row counts, column types, missing percentages, duplicates, numeric ranges, means and medians |
| `cleaning/reports/cleaning_log.csv` | Issue, action, rows affected and justification, including checks with zero affected rows |
| `cleaning/reports/before_after.csv` | Evidence for aggregate separation, country names, year types, missing/invalid values, duplicates and outlier flags |
| `cleaning/reports/summary.json` | Dataset totals and coverage |
| `tests/test_cleaning.py` | Edge cases, source preservation, reproducibility and output integrity checks |
| `sql/` | Phase 2: `schema.sql`, `load.sql`, `queries.sql`, ER diagram, saved query outputs |
| `mongodb/` | Phase 3: `schema.md`, `import.py`, `queries.js`, `indexes.js`, saved outputs |
| `integration/` | Phase 4: `combine.py`, `comparison.md`, combined CSVs for Power BI |
| `powerbi/` | Phase 5: `water_stress_dashboard.pbix` and PDF exports of the dashboard and each page |
| `report.pdf` | Written report |
| `slides.pdf` | Presentation slides |
| `contributions.md` | Who did what, to be signed by all members |

## Cleaning decisions

1. Read WDI files after their four metadata lines, remove trailing empty columns, and reshape year columns into integer-year records. Keep the full 1960–2025 coverage and match years exactly.
2. Exclude WDI aggregates using the country API's `region.id == "NA"` flag. **`"NA"` is a metadata code here, not a null.** Separate UN group totals using reviewed geographic codes. UN reporting type `G` also occurs on country records and must not be used to filter aggregates.
3. Map country names through exact matches and explicit aliases. Preserve source names and export the crosswalk. French Guiana (`GUF`) and Réunion (`REU`) have no WB metadata in this snapshot; retain them with unavailable region/income/coordinate fields. No fuzzy country matching is used.
4. Keep missing measurements null with `missing` status. Do not interpolate, forward-fill or substitute zero. There are 49,585 missing WDI country-year cells in this snapshot.
5. Mark negative, nonfinite and unparseable measurements invalid. Sector **withdrawal shares** must lie between 0 and 100. The 31 out-of-range shares become null in the analytic value column, with `raw_value` preserved and status `invalid`. Water stress is a withdrawal/resources ratio; stress values above 100 are retained.
6. Remove exact duplicate rows. Fail on duplicate observation keys with conflicting content rather than averaging or picking a winner.
7. Flag statistical extremes outside 1.5 IQR within each WDI indicator or UN activity/reporting type, retaining valid values. This flags review candidates across global distributions, not proven errors or official risk categories.
8. Preserve UN dimensions, attributes, source attribution and footnotes in nested JSON. Decode activities using the supplied code list. Percentages remain percentage points (`25` means 25%, not `0.25`). Source units are preserved.

## Clean data dictionary

| File in `data/clean/` | Grain / key | Main fields |
| --- | --- | --- |
| `countries.csv` | One country/economy/territory; `country_code` | Canonical name, ISO2, region, income, capital coordinates and metadata source. Country keys follow WB economy codes, including any WB-specific codes. Coordinates locate capitals, not national centroids. |
| `world_bank_observations.csv` | `country_code, year, indicator_code` | Source/canonical names, `raw_value`, numeric `value`, `value_status` (`observed`, `missing`, `invalid`), unit, IQR flag and source file |
| `country_year.csv` | `country_code, year` | Eight indicator values, canonical name, region and income. Use long observations for quality status and provenance. |
| `un_water_stress.csv` | `un_area_code, year, activity_code, reporting_type` | Country key, integer year, activity label, stress value, raw value, quality status, IQR flag and encoded nested fields |
| `un_water_stress.json` | Same UN observation grain | Actual nested `attributes`, `dimensions`, `footnotes` for MongoDB; unavailable values use JSON null |
| `un_aggregates.csv` | Aggregate area/year/activity/reporting type | Separated source aggregate observations. `raw_value` remains source text; this is an audit export rather than a country fact table. |
| `country_crosswalk.csv` | UN geographic area code | UN name, country code/name where applicable, area type and mapping method |

UN `TOTAL` overlaps sector activities. Never sum it alongside its components. UN sector stress and WDI sector withdrawal shares have different denominators and remain distinct measures. Source values are not rescaled to force sectors to sum to 100. Do not combine WB and UN stress records as independent measurements.

| WDI indicator | Panel column | Unit |
| --- | --- | --- |
| `AG.LND.PRCP.MM` | `precipitation_mm_per_year` | mm/year |
| `ER.H2O.FWAG.ZS` | `agriculture_withdrawal_pct` | percent of withdrawals |
| `ER.H2O.FWDM.ZS` | `domestic_withdrawal_pct` | percent of withdrawals |
| `ER.H2O.FWIN.ZS` | `industry_withdrawal_pct` | percent of withdrawals |
| `ER.H2O.FWST.ZS` | `water_stress_pct` | percent of available freshwater |
| `ER.H2O.FWTL.K3` | `withdrawal_billion_m3` | billion m³/year |
| `ER.H2O.INTR.PC` | `renewable_water_m3_per_capita` | m³/person/year |
| `SP.POP.TOTL` | `population` | people |

## Analysis scope and limitations

The outputs support country and sector comparisons in matched years and regional analysis. Sparse coverage, modeled/estimated observations, changing definitions and repeated annual values limit trend interpretation. Preserve UN attributes when interpreting results. Country metadata describes the supplied snapshot, not historical region/income membership. Precipitation coverage needs review before interpreting annual changes. Cleaning alone does not establish causal sustainability recommendations.

Questions for later phases:

- Which countries have the highest total water stress in the same reporting year?
- Which sectors contribute most to stress in those countries?
- How do stress patterns vary by region and renewable water availability?
- Where do missing years or invalid shares limit comparison?
