"""
CSC463 Water use and scarcity: Phase 4, integration of PostgreSQL and MongoDB.
Guiding question: Which sectors and regions are most at risk of water stress?

Takes one result from each store and joins them on the shared key
country_code (PostgreSQL water.country.country_code = MongoDB
stress.country_code = countries._id).

    PostgreSQL  World Bank context per country in the latest year that has
                both UN stress and WB renewable-water data: population,
                renewable freshwater per person, region and income.
                This data is stored only in PostgreSQL.
    MongoDB     UN SDG 6.4.2 stress for the same year, with the dominant
                sector found by $unwind over the embedded sectors array and
                the data-quality flags read from the nested attributes and
                footnotes. Those nested fields are stored in full only in MongoDB.

The combined table answers the guiding question at country level: how many
people live under high or critical stress, which sector drives it, whether
the country also lacks water per person, and how reliable the figure is.
It is written to integration/outputs/ as CSV for Power BI (Phase 5).

Run from the repository root after Phases 2 and 3:

    python -m pip install -r integration/requirements.txt
    python integration/combine.py

Options: --pg (libpq connection string, default "dbname=water", or the
PG_DSN environment variable), --mongo (default mongodb://localhost:27017, or
MONGODB_URI), --mongo-db (default "water"), --out (default integration/outputs).
"""
from __future__ import annotations

import argparse
import csv
import os
import sys
from collections import defaultdict
from pathlib import Path

import psycopg
from pymongo import MongoClient

ROOT = Path(__file__).resolve().parent.parent

# Falkenmark indicator: below 1,000 m3 of renewable freshwater per person per
# year is "water scarcity". FAO SDG 6.4.2: above 75% stress is high/critical.
SCARCITY_M3 = 1000
HIGH_STRESS_PCT = 75

# --- Result 1: PostgreSQL ----------------------------------------------------
# Same "latest common year" rule as queries.sql Q7, so both stores describe the
# same year. Reads the Power BI views created by queries.sql Q12.
PG_SQL = """
SET search_path TO water;
"""
PG_QUERY = """
WITH common_year AS (
    SELECT max(u.year) AS year
    FROM un_stress_observation u
    JOIN wb_observation w ON w.country_code = u.country_code AND w.year = u.year
    WHERE u.activity_code = 'TOTAL' AND u.value IS NOT NULL
      AND w.indicator_code = 'ER.H2O.INTR.PC' AND w.value IS NOT NULL
)
SELECT y.year,
       c.country_code,
       c.country_name,
       c.region_name,
       c.income_name,
       cy.population,
       cy.renewable_water_m3_per_capita
FROM common_year y
JOIN vw_powerbi_country_year cy ON cy.year = y.year
JOIN vw_powerbi_country      c  ON c.country_code = cy.country_code
ORDER BY c.country_code
"""

# --- Result 2: MongoDB -------------------------------------------------------
# One row per country for the given year: total stress, FAO class, the sector
# with the highest stress and its share of the total, the observation status
# of the total (nested attributes) and the number of footnotes (nested array).
def mongo_pipeline(year: int) -> list[dict]:
    return [
        {"$match": {"year": year, "total_stress_pct": {"$ne": None}}},
        {"$addFields": {
            "total_reading": {"$first": {"$filter": {
                "input": "$sectors", "cond": {"$eq": ["$$this.sector", "All sectors"]}}}},
            "footnote_count": {"$sum": {"$map": {
                "input": "$sectors", "in": {"$size": {"$ifNull": ["$$this.footnotes", []]}}}}},
        }},
        {"$unwind": "$sectors"},
        {"$match": {"sectors.sector": {"$ne": "All sectors"}, "sectors.value": {"$ne": None}}},
        {"$sort": {"country_code": 1, "sectors.value": -1}},
        {"$group": {
            "_id": "$country_code",
            "total_stress_pct": {"$first": "$total_stress_pct"},
            "stress_level": {"$first": "$stress_level.name"},
            "dominant_sector": {"$first": "$sectors.sector"},
            "dominant_sector_stress_pct": {"$first": "$sectors.value"},
            "observation_status": {"$first": "$total_reading.attributes.observation_status"},
            "footnote_count": {"$first": "$footnote_count"},
        }},
        {"$project": {
            "_id": 0,
            "country_code": "$_id",
            "total_stress_pct": 1,
            "stress_level": 1,
            "dominant_sector": 1,
            "dominant_sector_share_pct": {"$round": [{"$multiply": [
                {"$divide": ["$dominant_sector_stress_pct", "$total_stress_pct"]}, 100]}, 1]},
            "observation_status": 1,
            "footnote_count": 1,
        }},
    ]


STATUS = {"A": "Country reported", "E": "Estimated", "I": "Imputed", "O": "Missing"}

COLUMNS = [
    "country_code", "country_name", "region_name", "income_name", "year",
    "total_stress_pct", "stress_level", "dominant_sector", "dominant_sector_share_pct",
    "population", "renewable_water_m3_per_capita",
    "high_or_critical_stress", "water_scarce", "double_risk", "people_at_high_stress",
    "data_quality", "footnote_count",
]


def fetch_postgres(dsn: str) -> list[dict]:
    with psycopg.connect(dsn) as conn, conn.cursor(row_factory=psycopg.rows.dict_row) as cur:
        cur.execute(PG_SQL)
        cur.execute(PG_QUERY)
        return cur.fetchall()


def fetch_mongo(uri: str, db_name: str, year: int) -> list[dict]:
    client = MongoClient(uri, serverSelectionTimeoutMS=5000)
    try:
        return list(client[db_name].stress.aggregate(mongo_pipeline(year)))
    finally:
        client.close()


def combine(pg_rows: list[dict], mongo_rows: list[dict]) -> tuple[list[dict], dict]:
    mongo_by_code = {r["country_code"]: r for r in mongo_rows}
    pg_codes = {r["country_code"] for r in pg_rows}
    combined = []
    for p in pg_rows:
        m = mongo_by_code.get(p["country_code"])
        if m is None:
            continue  # no UN stress figure for this country in this year
        pop = float(p["population"]) if p["population"] is not None else None
        ren = float(p["renewable_water_m3_per_capita"]) if p["renewable_water_m3_per_capita"] is not None else None
        stress = float(m["total_stress_pct"])
        high = stress > HIGH_STRESS_PCT
        scarce = ren is not None and ren < SCARCITY_M3
        combined.append({
            "country_code": p["country_code"],
            "country_name": p["country_name"],
            "region_name": p["region_name"],
            "income_name": p["income_name"],
            "year": p["year"],
            "total_stress_pct": stress,
            "stress_level": m["stress_level"],
            "dominant_sector": m["dominant_sector"],
            "dominant_sector_share_pct": m["dominant_sector_share_pct"],
            "population": int(pop) if pop is not None else None,
            "renewable_water_m3_per_capita": round(ren, 1) if ren is not None else None,
            "high_or_critical_stress": high,
            "water_scarce": scarce,
            "double_risk": high and scarce,
            "people_at_high_stress": int(pop) if (high and pop is not None) else 0,
            "data_quality": STATUS.get(m["observation_status"], m["observation_status"]),
            "footnote_count": m["footnote_count"],
        })
    combined.sort(key=lambda r: -r["total_stress_pct"])
    match = {
        "postgres_countries": len(pg_codes),
        "mongo_countries": len(mongo_by_code),
        "matched": len(combined),
        "mongo_only": sorted(set(mongo_by_code) - pg_codes),
    }
    return combined, match


def write_csv(path: Path, rows: list[dict], columns: list[str]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=columns, lineterminator="\n")
        w.writeheader()
        for r in rows:
            w.writerow({k: ("" if r.get(k) is None else r[k]) for k in columns})


def region_summary(rows: list[dict]) -> list[dict]:
    acc = defaultdict(lambda: defaultdict(float))
    for r in rows:
        a = acc[r["region_name"]]
        a["countries"] += 1
        a["population"] += r["population"] or 0
        a["people_at_high_stress"] += r["people_at_high_stress"]
        a["high_or_critical"] += r["high_or_critical_stress"]
        a["double_risk"] += r["double_risk"]
        a["country_reported"] += r["data_quality"] == "Country reported"
        if r["high_or_critical_stress"]:
            a["dominant_" + r["dominant_sector"]] += 1
    total_exposed = sum(a["people_at_high_stress"] for a in acc.values()) or 1
    out = []
    for region, a in acc.items():
        drivers = {k[len("dominant_"):]: int(v) for k, v in a.items() if k.startswith("dominant_")}
        out.append({
            "region_name": region,
            "countries": int(a["countries"]),
            "high_or_critical_countries": int(a["high_or_critical"]),
            "double_risk_countries": int(a["double_risk"]),
            "people_at_high_stress_millions": round(a["people_at_high_stress"] / 1e6, 1),
            "pct_of_region_population": round(100 * a["people_at_high_stress"] / a["population"], 1) if a["population"] else None,
            "pct_of_all_exposed": round(100 * a["people_at_high_stress"] / total_exposed, 1),
            "main_driver_in_high_stress_countries": max(drivers, key=drivers.get) if drivers else "",
            "pct_country_reported": round(100 * a["country_reported"] / a["countries"], 1),
        })
    out.sort(key=lambda r: -r["people_at_high_stress_millions"])
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[1])
    ap.add_argument("--pg", default=os.environ.get("PG_DSN", "dbname=water"))
    ap.add_argument("--mongo", default=os.environ.get("MONGODB_URI", "mongodb://localhost:27017"))
    ap.add_argument("--mongo-db", default="water")
    ap.add_argument("--out", type=Path, default=ROOT / "integration" / "outputs")
    args = ap.parse_args()

    pg_rows = fetch_postgres(args.pg)
    if not pg_rows:
        print("PostgreSQL returned no rows: run sql/schema.sql, load.sql and queries.sql first.")
        return 1
    year = pg_rows[0]["year"]
    mongo_rows = fetch_mongo(args.mongo, args.mongo_db, year)
    if not mongo_rows:
        print(f"MongoDB returned no rows for {year}: run mongodb/import.py first.")
        return 1

    rows, match = combine(pg_rows, mongo_rows)
    regions = region_summary(rows)
    write_csv(args.out / "country_risk.csv", rows, COLUMNS)
    write_csv(args.out / "region_risk.csv", regions, list(regions[0]))

    print(f"Year (latest with both UN stress and WB renewable water): {year}")
    print(f"PostgreSQL countries: {match['postgres_countries']}   "
          f"MongoDB countries: {match['mongo_countries']}   joined on country_code: {match['matched']}")
    if match["mongo_only"]:
        print(f"In MongoDB but not PostgreSQL: {', '.join(match['mongo_only'])}")

    print(f"\nCountries at high/critical stress (>{HIGH_STRESS_PCT}%), most people first:")
    print(f"{'country':32} {'region':20} {'stress %':>9} {'driver':22} {'share':>6} "
          f"{'pop (M)':>8} {'m3/person':>10} {'double':>6}  data")
    high = sorted((r for r in rows if r["high_or_critical_stress"]), key=lambda r: -(r["population"] or 0))
    for r in high:
        print(f"{r['country_name'][:32]:32} {r['region_name'][:20]:20} {r['total_stress_pct']:9.1f} "
              f"{r['dominant_sector']:22} {r['dominant_sector_share_pct']:5.1f}% "
              f"{(r['population'] or 0) / 1e6:8.1f} "
              f"{r['renewable_water_m3_per_capita'] if r['renewable_water_m3_per_capita'] is not None else '':>10} "
              f"{'yes' if r['double_risk'] else '':>6}  {r['data_quality']}")

    print("\nBy region:")
    for g in regions:
        print(f"  {g['region_name'][:50]:50} {g['high_or_critical_countries']:3}/{g['countries']:<3} countries, "
              f"{g['people_at_high_stress_millions']:7.1f} M people "
              f"({g['pct_of_region_population']}% of region, {g['pct_of_all_exposed']}% of all exposed), "
              f"driver: {g['main_driver_in_high_stress_countries'] or '-'}, "
              f"country-reported: {g['pct_country_reported']}%")

    exposed = sum(r["people_at_high_stress"] for r in rows)
    print(f"\nTotal: {len(high)} countries and {exposed / 1e6:,.0f} M people at high/critical stress; "
          f"{sum(r['double_risk'] for r in rows)} countries also below {SCARCITY_M3:,} m3/person.")
    print(f"Wrote {args.out / 'country_risk.csv'} ({len(rows)} rows) and "
          f"{args.out / 'region_risk.csv'} ({len(regions)} rows).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
