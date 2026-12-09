# Contributions

**Project:** Water use and scarcity (Sustainability Data Project, CSC463, Dr. Seifeddine Kadry)
**Guiding question:** Which sectors and regions are most at risk of water stress?


## Team and roles

| Member | Phase / role | Presentation role |
| --- | --- | --- |
| Adam Al Dayekh | Phase 1: data acquisition and cleaning | Data profile and cleaning (slides 5–6); limitations and team slide, and closing (slides 16–17) |
| Youssef El Ezzi | Phase 2: PostgreSQL; co-author of Phase 4 | PostgreSQL design and findings (slides 7–8); integration (slide 12) |
| Hamza El Hallak | Phase 3: MongoDB; co-author of Phase 4 | Opens the talk (slides 1–2); MongoDB design, findings and index (slides 9–11) |
| Ara Dishjekian | Phase 5: Power BI dashboard | Data sources and pipeline (slides 3–4); dashboard and key insights (slides 13–15) |

## What each member did

### Adam Al Dayekh: Phase 1, data cleaning
- Raw snapshot and `raw_manifest.json`, `cleaning/clean.py`, data profile, 40-step cleaning log, before/after evidence, `tests/test_cleaning.py`, and the files in `data/clean/`.
- Git evidence: commits `9e2a84f` and `9a88e32` (author `adamdayekh945`).

### Youssef El Ezzi: Phase 2 (PostgreSQL) and Phase 4
- `sql/schema.sql` (13 tables, 3NF), ER diagram, `sql/load.sql`, 12 commented queries and the 3 Power BI views.
- Phase 4 with Hamza.
- Git evidence: commit `292dd03` (Phase 2). He also committed the Phase 3 and Phase 4 files (`febd746`, `e0c39bf`), created the repository, updated the README, and merged the branches. See "Points to confirm".

### Hamza El Hallak: Phase 3 (MongoDB) and Phase 4
- Document schema, `mongodb/import.py` with validator, 9 queries, and the index and `explain()` demo.
- Phase 4 with Youssef: `integration/combine.py` and the SQL vs MongoDB comparison.
- Git evidence: commit `1f1d7c9` (re-ran the MongoDB scripts on a clean database and refreshed their outputs).

### Ara Dishjekian: Phase 5 (Power BI)
- Data model, DAX measures, the three report pages (Overview, Sectors, Trends and data trust) and the PDF exports.
- Git evidence: commit `3ae71a8` (`.pbix` and PDFs).


## Signatures

By signing, each member confirms that the description of their contribution above is accurate and that they can explain their part of the project.

| Member | Signature | Date |
| :--- | :--- | :--- |
| Adam Al Dayekh | &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;    &nbsp;ADAM&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; |       09/12/2026&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; |
| Youssef El Ezzi | &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; YOUSSEF&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; | &nbsp;09/12/2026&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; |
| Hamza El Hallak | &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;   HAMZA&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; |  09/12/2026&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; |
| Ara Dishjekian | &nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;    &nbsp;ARA | &nbsp;09/12/2026&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp;&nbsp; |
