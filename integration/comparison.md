# SQL vs MongoDB: what we learned

**Guiding question: Which sectors and regions are most at risk of water stress?**

## Why each part of the data went where it did

**PostgreSQL holds the World Bank country-year panel and every lookup.** Eight indicators × 219 countries × 66 years form a fixed, rectangular grid. Every question needs it joined to the same dimensions: country, region, income, indicator and stress class. That is what a normalized schema does best. Region and income names are stored once (3NF), and the constraints carry the cleaning rules into the database: sector shares `CHECK` between 0 and 100, and a value cannot be `observed` and null at the same time. `load.sql` rolls back if any row count differs from the clean CSVs.

**MongoDB holds the UN SDG 6.4.2 records in their original nested shape.** Each reading has nested `attributes`, `dimensions` and a variable-length `footnotes` array. In PostgreSQL these would have needed extra child tables, so Phase 2 kept only the scalar codes and dropped the footnotes. In MongoDB, one document per country-year embeds its 1–4 sector readings with all nested fields intact. The array is bounded (the UN code list has 4 activities) and always read together, so embedding was the clear choice. Country metadata is referenced, not embedded: one country is shared by 24 year documents.

The UN stress values themselves are in both stores on purpose. PostgreSQL needs them to join with World Bank population and renewable water (Q7, Q8). MongoDB keeps the full record with its quality flags.

## What was easier in SQL

- **Joins across sources.** Q1 joins the stress table to four lookup tables, one line per join. Combining UN stress with WB population (Q8) is one more `JOIN`. In MongoDB the region lookup alone needed a `$lookup` stage (M6).
- **Window functions.** `RANK() OVER (PARTITION BY region)` (Q4) and a 3-year moving average with a window frame (Q5) were short and readable. The MongoDB version of "change since 2000" (M8) needed a `$group` with conditional `$max` to pivot two years into columns first.
- **Loading.** `\copy` loaded each clean CSV directly. MongoDB needed a Python script, because `mongoimport` loads one record per document and could not group four UN rows into one country-year document.
- **Trusting the data.** Constraints rejected bad rows at load time. MongoDB's `$jsonSchema` validator checks types and required fields, but not relationships between collections.

## What was easier in MongoDB

- **Keeping the nested record.** No extra tables and nothing dropped. Data-quality questions (M3: 136 of 182 country totals in 2023 are estimated or imputed) read the nested `attributes` directly.
- **Per-country sector questions.** All sectors of a country-year are in one document. `$unwind` then `$group` (M5, M9) found the dominant sector without any join.
- **Geography.** `$geoNear` on a `2dsphere` index (M7: neighbours within 1,500 km of Beirut) worked out of the box. PostgreSQL would need the PostGIS extension or a hand-written distance formula.
- **Seeing index effects.** `explain("executionStats")` showed documents examined dropping from 4,368 to 23 with one compound index.

## What we noticed when using both

- **Same answers.** Both stores give the same results: Q6 and M9 both find agriculture to be the dominant sector in 27 of 34 high-stress countries, and Q2 and M6 both put 69.6% of MENA countries at high or critical stress. This was a useful check on both implementations.
- **No cross-database join.** Integration (`combine.py`) had to run in application code. SQL picks the common year (2022), passes it to MongoDB, and Python joins the two results on `country_code`. One territory (Réunion) is in MongoDB but has no World Bank data in PostgreSQL, so a shared key does not guarantee matching coverage.
- **Denormalization has a cost.** To index and sort by total stress, we copied the "All sectors" value to a top-level `total_stress_pct` field. It is fast, but the import has to keep the two copies in sync, which SQL would not allow.
- **Reporting.** Power BI connects to PostgreSQL directly. MongoDB results reach it as the CSV written by `combine.py`.

**Rule of thumb from this project:** use PostgreSQL for fixed-shape facts that must be joined and constrained, and MongoDB for records whose shape varies and that are read as a whole.
