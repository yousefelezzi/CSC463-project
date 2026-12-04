# Phase 4: Integration and comparison

**Guiding question: Which sectors and regions are most at risk of water stress?**

| File | Purpose |
| --- | --- |
| `combine.py` | Takes one result from PostgreSQL and one from MongoDB, joins them on `country_code`, prints the combined answer and writes CSVs for Power BI. |
| `comparison.md` | The 1-page SQL vs MongoDB comparison. |
| `requirements.txt` | Python drivers (`psycopg`, `pymongo`). |
| `outputs/` | `country_risk.csv`, `region_risk.csv` and the saved console output of a run. |

## Reproduce

Run from the **repository root** after Phase 2 (`sql/schema.sql`, `load.sql` and `queries.sql`, which creates the views) and Phase 3 (`mongodb/import.py`):

```bash
python -m pip install -r integration/requirements.txt
python integration/combine.py > integration/outputs/combine_output.txt
```

The script connects to PostgreSQL with `dbname=water` and to MongoDB at `mongodb://localhost:27017`. Use `--pg "host=... user=... dbname=water"` (or `PG_DSN`) and `--mongo <uri>` (or `MONGODB_URI`) for other servers.

## How the two stores are linked

The shared key is **`country_code`**, the 3-character World Bank economy code: `water.country.country_code` in PostgreSQL, `stress.country_code` and `countries._id` in MongoDB.

| Store | Result taken | Why from this store |
| --- | --- | --- |
| PostgreSQL | The latest year with both UN stress and WB renewable water (**2022**, same rule as Q7). Then, per country: population, renewable freshwater per person, region and income, from the views `vw_powerbi_country_year` and `vw_powerbi_country`. | World Bank data is stored only in PostgreSQL. |
| MongoDB | For that year, per country: total stress, FAO class, the dominant sector and its share of total stress (`$unwind` over `sectors`, `$sort`, `$group`), the observation status of the total and the footnote count. | The nested attributes and footnotes are stored in full only in MongoDB. |

Python joins the two on `country_code`. There is no cross-database join, so the combination happens in application code. 178 countries match. Réunion (`REU`) has UN stress but no World Bank data, so it appears only in MongoDB.

## Result in this snapshot (2022)

- **23 countries and 815 M people** live under high or critical water stress (above 75%).
- **18 of them are also water-scarce**, with under 1,000 m³ of renewable water per person: the same list as SQL Q7.
- **Middle East & North Africa** holds 16 of the 23 countries, 648 M exposed people, 82.8% of the region's population and 79.5% of everyone exposed.
- **Agriculture is the dominant sector in 20 of the 23 countries**. Services & municipal use dominates in UAE, Qatar and Bahrain.
- **Data quality:** only 8 of the 23 high-stress figures are country-reported. The other 15 are FAO estimates or imputations.

SQL Q8 reports 661 M exposed people in MENA because it uses 2023, the latest year with population. This analysis needs renewable water too, which ends in 2022. The shares agree (82.8% of the region).

## Output files (for Power BI)

**`country_risk.csv`** has one row per country:
- Identity: code, name, region, income, year
- Stress: total stress %, FAO class, dominant sector and its share
- Context: population, renewable water per person
- Flags: high/critical stress, water-scarce, double risk
- `people_at_high_stress`, data quality and footnote count

**`region_risk.csv`** has one row per region:
- Number of countries, how many are at high/critical stress, and how many are at double risk
- People exposed, as a % of the region's population and as a % of everyone exposed
- The main driving sector
- The % of figures that are country-reported
