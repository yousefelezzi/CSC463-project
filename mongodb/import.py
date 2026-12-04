"""
CSC463 Water use and scarcity: Phase 3, MongoDB import (pymongo).
Guiding question: Which sectors and regions are most at risk of water stress?

Loads the Phase 1 clean files into MongoDB as two collections:

    countries  one document per country/economy (219), _id = country_code,
               capital stored as a GeoJSON Point (2dsphere index)
    stress     one document per country and year (4,368), with that year's
               UN SDG 6.4.2 sector readings EMBEDDED in a "sectors" array
               (17,232 readings in total, 1 to 4 per document)

The two collections are linked by country_code (stress.country_code ->
countries._id), the same shared key used in PostgreSQL.

Run from the repository root after Phase 1:

    python -m pip install -r mongodb/requirements.txt
    python mongodb/import.py

Options: --uri (default mongodb://localhost:27017, or the MONGODB_URI
environment variable, e.g. a MongoDB Atlas connection string), --db (default
"water"), --data-dir (default data/clean). The script is idempotent: it drops
and recreates both collections every run, then checks the counts.
"""
from __future__ import annotations

import argparse
import csv
import json
import os
import sys
from pathlib import Path

from pymongo import ASCENDING, GEOSPHERE, MongoClient

ROOT = Path(__file__).resolve().parent.parent

# UN SDG 6.4.2 "Activity" codes -> project sector name (same names as the
# PostgreSQL "sector" table) and the SDMX code from data/raw/sdg_642_codelists.json.
ACTIVITIES = {
    "TOTAL":                 {"sector": "All sectors",          "order": 0, "sdmx": "_T"},
    "ISIC4_A01_A0210_A0322": {"sector": "Agriculture",          "order": 1, "sdmx": "ISIC4_A01_A0210_A0322"},
    "INDUSTRIES":            {"sector": "Industry",             "order": 2, "sdmx": "ISIC4_BTFXE"},
    "ISIC4_GTT":             {"sector": "Services & municipal", "order": 3, "sdmx": "ISIC4_GTT"},
}

# FAO SDG 6.4.2 severity classes, identical to the PostgreSQL stress_level table:
# a value belongs to a level when lower < value <= upper (level 1 also includes 0).
STRESS_LEVELS = [
    (1, "No stress", 0, 25),
    (2, "Low", 25, 50),
    (3, "Medium", 50, 75),
    (4, "High", 75, 100),
    (5, "Critical", 100, None),
]

EXPECTED = {"countries": 219, "stress": 4368, "readings": 17232}


def stress_level(value):
    """Return {"id", "name"} for a stress percentage, or None if unknown."""
    if value is None:
        return None
    for level_id, name, lower, upper in STRESS_LEVELS:
        if (value > lower or (level_id == 1 and value >= 0)) and (upper is None or value <= upper):
            return {"id": level_id, "name": name}
    return None


def blank_to_none(text):
    text = (text or "").strip()
    return text or None


def build_countries(path: Path) -> list[dict]:
    """countries.csv -> one document per country, keyed by country_code."""
    docs = []
    with path.open(encoding="utf-8-sig", newline="") as fh:
        for row in csv.DictReader(fh):
            doc = {
                "_id": row["country_code"],
                "name": row["country_name"],
                "iso2": blank_to_none(row["iso2_code"]),
                "region": blank_to_none(row["region"]),
                "income_level": blank_to_none(row["income_level"]),
                "metadata_source": row["metadata_source"],
            }
            capital = {}
            if blank_to_none(row["capital_city"]):
                capital["city"] = row["capital_city"].strip()
            lon, lat = blank_to_none(row["longitude"]), blank_to_none(row["latitude"])
            if lon is not None and lat is not None:
                # GeoJSON order is [longitude, latitude]
                capital["location"] = {"type": "Point", "coordinates": [float(lon), float(lat)]}
            if capital:
                doc["capital"] = capital
            docs.append(doc)
    return docs


def build_stress(path: Path) -> list[dict]:
    """un_water_stress.json (one record per country/year/activity) ->
    one document per country/year with the activities embedded."""
    with path.open(encoding="utf-8") as fh:
        records = json.load(fh)

    by_key: dict[tuple[str, int], dict] = {}
    for r in records:
        act = ACTIVITIES[r["activity_code"]]  # KeyError = unexpected activity code
        key = (r["country_code"], int(r["year"]))
        doc = by_key.get(key)
        if doc is None:
            doc = by_key[key] = {
                "_id": f"{r['country_code']}_{int(r['year'])}",
                "country_code": r["country_code"],
                "un_area_code": int(r["un_area_code"]),
                "country_name": r["country_name"],
                "source_country_name": r["source_country_name"],
                "year": int(r["year"]),
                "total_stress_pct": None,
                "stress_level": None,
                "sectors": [],
            }
        attrs = r.get("attributes") or {}
        value = r["value"]
        doc["sectors"].append({
            "sector": act["sector"],
            "activity": {"code": r["activity_code"], "name": r["activity_name"], "sdmx": act["sdmx"]},
            "reporting_type": r["reporting_type"],
            "value": float(value) if value is not None else None,
            "raw_value": r["raw_value"],
            "unit": r["unit"],
            "value_status": r["value_status"],
            "outlier_iqr": bool(r["outlier_iqr"]),
            "attributes": {
                "nature": attrs.get("Nature"),
                "observation_status": attrs.get("Observation Status"),
                "units": attrs.get("Units"),
            },
            "footnotes": list(r.get("footnotes") or []),
            "source": r["source"],
        })
        if r["activity_code"] == "TOTAL" and value is not None:
            doc["total_stress_pct"] = float(value)
            doc["stress_level"] = stress_level(float(value))

    docs = sorted(by_key.values(), key=lambda d: (d["country_code"], d["year"]))
    for doc in docs:
        doc["sectors"].sort(key=lambda s: ACTIVITIES[s["activity"]["code"]]["order"])
        doc["sector_count"] = len(doc["sectors"])
    return docs


# $jsonSchema validators: MongoDB rejects documents that break these rules.
COUNTRY_SCHEMA = {
    "$jsonSchema": {
        "bsonType": "object",
        "required": ["_id", "name", "metadata_source"],
        "properties": {
            "_id": {"bsonType": "string", "pattern": "^[A-Z0-9]{3}$"},
            "name": {"bsonType": "string"},
            "iso2": {"bsonType": ["string", "null"]},
            "region": {"bsonType": ["string", "null"]},
            "income_level": {"bsonType": ["string", "null"]},
            "capital": {
                "bsonType": "object",
                "properties": {
                    "city": {"bsonType": "string"},
                    "location": {
                        "bsonType": "object",
                        "required": ["type", "coordinates"],
                        "properties": {
                            "type": {"enum": ["Point"]},
                            "coordinates": {"bsonType": "array", "minItems": 2, "maxItems": 2},
                        },
                    },
                },
            },
        },
    }
}

STRESS_SCHEMA = {
    "$jsonSchema": {
        "bsonType": "object",
        "required": ["_id", "country_code", "un_area_code", "year", "sectors", "sector_count"],
        "properties": {
            "country_code": {"bsonType": "string", "pattern": "^[A-Z0-9]{3}$"},
            "un_area_code": {"bsonType": "int", "minimum": 1},
            "year": {"bsonType": "int", "minimum": 2000, "maximum": 2100},
            "total_stress_pct": {"bsonType": ["double", "null"], "minimum": 0},
            "sector_count": {"bsonType": "int", "minimum": 1, "maximum": 4},
            "sectors": {
                "bsonType": "array",
                "minItems": 1,
                "maxItems": 4,
                "items": {
                    "bsonType": "object",
                    "required": ["sector", "activity", "value_status", "raw_value", "attributes", "footnotes"],
                    "properties": {
                        "sector": {"enum": [a["sector"] for a in ACTIVITIES.values()]},
                        "value": {"bsonType": ["double", "null"], "minimum": 0},
                        "value_status": {"enum": ["observed", "invalid"]},
                        "outlier_iqr": {"bsonType": "bool"},
                        "footnotes": {"bsonType": "array", "items": {"bsonType": "string"}},
                    },
                },
            },
        },
    }
}


def main() -> int:
    parser = argparse.ArgumentParser(description="Load the clean water data into MongoDB.")
    parser.add_argument("--uri", default=os.environ.get("MONGODB_URI", "mongodb://localhost:27017"))
    parser.add_argument("--db", default=os.environ.get("MONGODB_DB", "water"))
    parser.add_argument("--data-dir", default=str(ROOT / "data" / "clean"))
    args = parser.parse_args()

    data_dir = Path(args.data_dir)
    countries = build_countries(data_dir / "countries.csv")
    stress = build_stress(data_dir / "un_water_stress.json")

    client = MongoClient(args.uri, serverSelectionTimeoutMS=10000)
    db = client[args.db]
    print(f"Connected to MongoDB {client.server_info()['version']}, database '{args.db}'")

    for name, schema in (("countries", COUNTRY_SCHEMA), ("stress", STRESS_SCHEMA)):
        db.drop_collection(name)
        db.create_collection(name, validator=schema, validationLevel="strict", validationAction="error")

    db.countries.insert_many(countries, ordered=True)
    db.stress.insert_many(stress, ordered=True)

    # Indexes needed by the import itself and by queries.js.
    # (The index demonstrated with explain() is created in indexes.js.)
    db.countries.create_index([("capital.location", GEOSPHERE)], name="capital_location_2dsphere")
    db.countries.create_index([("region", ASCENDING)], name="region_1")
    db.stress.create_index([("country_code", ASCENDING), ("year", ASCENDING)], unique=True,
                           name="country_code_1_year_1")

    counts = {
        "countries": db.countries.count_documents({}),
        "stress": db.stress.count_documents({}),
        "readings": next(db.stress.aggregate([{"$group": {"_id": None, "n": {"$sum": "$sector_count"}}}]))["n"],
    }
    orphans = [d["_id"] for d in db.stress.aggregate([
        {"$group": {"_id": "$country_code"}},
        {"$lookup": {"from": "countries", "localField": "_id", "foreignField": "_id", "as": "c"}},
        {"$match": {"c": {"$size": 0}}},
    ])]

    print(f"countries: {counts['countries']:>6,}  (expected {EXPECTED['countries']:,})")
    print(f"stress:    {counts['stress']:>6,}  (expected {EXPECTED['stress']:,} country-year documents)")
    print(f"readings:  {counts['readings']:>6,}  (expected {EXPECTED['readings']:,} embedded sector readings)")
    print(f"stress documents with no matching country: {len(orphans)}")

    ok = counts == EXPECTED and not orphans
    print("Import OK" if ok else "Import FAILED: counts or keys do not match the clean files")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
