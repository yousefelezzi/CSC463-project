"""Reproducible Phase 1 pipeline. Raw inputs are never modified."""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

import pandas as pd

ROOT = Path(__file__).resolve().parents[1]
INDICATORS = {
    "AG.LND.PRCP.MM": ("precipitation_mm_per_year", "mm/year"),
    "ER.H2O.FWAG.ZS": ("agriculture_withdrawal_pct", "percent"),
    "ER.H2O.FWDM.ZS": ("domestic_withdrawal_pct", "percent"),
    "ER.H2O.FWIN.ZS": ("industry_withdrawal_pct", "percent"),
    "ER.H2O.FWST.ZS": ("water_stress_pct", "percent"),
    "ER.H2O.FWTL.K3": ("withdrawal_billion_m3", "billion m3/year"),
    "ER.H2O.INTR.PC": ("renewable_water_m3_per_capita", "m3/person/year"),
    "SP.POP.TOTL": ("population", "people"),
}
SHARES = {"ER.H2O.FWAG.ZS", "ER.H2O.FWDM.ZS", "ER.H2O.FWIN.ZS"}
# Explicit source-name aliases; no fuzzy matching of politically distinct areas.
ALIASES = {
    "Congo": "COG", "Democratic Republic of the Congo": "COD",
    "Gambia": "GMB", "State of Palestine": "PSE",
    "Iran (Islamic Republic of)": "IRN", "Côte d'Ivoire": "CIV",
    "Democratic People's Republic of Korea": "PRK", "Republic of Korea": "KOR",
    "Kyrgyzstan": "KGZ", "Lao People's Democratic Republic": "LAO",
    "Republic of Moldova": "MDA", "Netherlands (Kingdom of the)": "NLD",
    "Puerto Rico": "PRI", "Saint Kitts and Nevis": "KNA",
    "Saint Lucia": "LCA", "Saint Vincent and the Grenadines": "VCT",
    "Bolivia (Plurinational State of)": "BOL", "Slovakia": "SVK",
    "Somalia": "SOM", "Türkiye": "TUR", "Egypt": "EGY",
    "United Kingdom of Great Britain and Northern Ireland": "GBR",
    "United Republic of Tanzania": "TZA", "United States of America": "USA",
    "Venezuela (Bolivarian Republic of)": "VEN", "Yemen": "YEM",
}
AGGREGATE_CODES = set("1 13 143 145 15 150 151 154 155 199 202 21 29 30 34 35 39 419 432 5 513 53 54 543 62 722 747 753 9".split())
UN_ONLY = {"254": "GUF", "638": "REU"}


def write_json(path, value):
    path.write_text(json.dumps(value, ensure_ascii=False, indent=2, allow_nan=False) + "\n", encoding="utf-8", newline="\n")


def profile(frame, name, stage):
    """Column-level profile, with numeric statistics separate from text ranges."""
    result = []
    for col in frame:
        s = frame[col]
        missing = s.isna() | s.astype("string").str.strip().eq("").fillna(False)
        nonempty = s[~missing]
        numeric = pd.to_numeric(nonempty, errors="coerce")
        is_numeric = len(nonempty) > 0 and numeric.notna().all()
        result.append({
            "dataset": name, "stage": stage, "column": col, "rows": len(frame),
            "dtype": str(s.dtype), "missing_count": int(missing.sum()),
            "missing_pct": round(float(missing.mean() * 100), 4) if len(s) else 0,
            "unique_nonmissing": int(nonempty.nunique()),
            "duplicate_rows": int(frame.duplicated().sum()),
            "min": numeric.min() if is_numeric else None,
            "max": numeric.max() if is_numeric else None,
            "mean": numeric.mean() if is_numeric else None,
            "median": numeric.median() if is_numeric else None,
        })
    return result


def parse_value(values, upper_bound=None):
    """Return numeric values and explicit missing/invalid status without zero fill."""
    text = values.astype("string").str.strip()
    missing = text.isna() | text.isin(["", "..", "...", "NA", "N/A", "null"])
    number = pd.to_numeric(text.mask(missing), errors="coerce")
    invalid = ~missing & (number.isna() | ~number.between(0, float("inf"), inclusive="left"))
    if upper_bound is not None:
        invalid |= number.gt(upper_bound).fillna(False)
    status = pd.Series("observed", index=values.index, dtype="string")
    status[missing] = "missing"
    status[invalid] = "invalid"
    return number.mask(invalid).astype("Float64"), status


def deduplicate(frame, keys):
    """Remove exact repeats; reject conflicting records rather than pick a winner."""
    frame = frame.drop_duplicates().copy()
    if frame.duplicated(keys).any():
        raise ValueError(f"Conflicting observations for key {keys}")
    return frame


def flag_outliers(frame, groups):
    """Tukey 1.5 IQR review flags within like units; values are retained."""
    grouped = frame.groupby(groups, dropna=False)["value"]
    q1 = grouped.transform(lambda s: s.quantile(.25))
    q3 = grouped.transform(lambda s: s.quantile(.75))
    spread = q3 - q1
    return ((frame.value < q1 - 1.5 * spread) | (frame.value > q3 + 1.5 * spread)).fillna(False)


def run(raw, output, reports):
    output.mkdir(parents=True, exist_ok=True)
    reports.mkdir(parents=True, exist_ok=True)
    profiles, log, evidence = [], [], []

    def record(step, issue, action, affected, reason, before, after, metric):
        log.append(dict(step=step, issue=issue, action=action, rows_affected=int(affected), justification=reason))
        evidence.append(dict(step=step, metric=metric, before=before, after=after))

    manifest = [{"path": p.relative_to(raw).as_posix(), "bytes": p.stat().st_size,
                 "sha256": hashlib.sha256(p.read_bytes()).hexdigest()}
                for p in sorted(raw.rglob("*")) if p.is_file() and p.name != ".DS_Store"]
    wb = json.loads((raw / "wb_countries.json").read_text(encoding="utf-8"))
    country_rows = []
    for c in wb:
        if c["region"]["id"] == "NA":
            continue
        country_rows.append({
            "country_code": c["id"], "country_name": c["name"].strip(),
            "iso2_code": c["iso2Code"], "region": c["region"]["value"].strip(),
            "income_level": c["incomeLevel"]["value"].strip(),
            "capital_city": c["capitalCity"].strip(),
            "longitude": c["longitude"] or None, "latitude": c["latitude"] or None,
            "metadata_source": "World Bank",
        })
    # These UN territories are absent from this WB country metadata snapshot.
    for code, iso in UN_ONLY.items():
        country_rows.append(dict(country_code=iso, country_name={"254": "French Guiana", "638": "Réunion"}[code],
                                 iso2_code=None, region=None, income_level=None, capital_city=None,
                                 longitude=None, latitude=None, metadata_source="UN SDG; WB metadata unavailable"))
    countries = pd.DataFrame(country_rows)
    for col, bound in [("longitude", 180), ("latitude", 90)]:
        countries[col] = pd.to_numeric(countries[col], errors="coerce")
        if not (countries[col].dropna().abs() <= bound).all():
            raise ValueError(f"Invalid {col}")
    countries = deduplicate(countries, ["country_code"])
    names = {c["name"].strip(): c["id"] for c in wb if c["region"]["id"] != "NA"}
    canonical = countries.set_index("country_code").country_name.to_dict()
    wb_codes = set(names.values())
    aggregate_wb_codes = {c["id"] for c in wb if c["region"]["id"] == "NA"}
    raw_countries = pd.json_normalize(wb).astype("string")
    profiles += profile(raw_countries, "country_metadata", "raw")
    profiles += profile(countries, "countries", "clean")
    record("country_metadata", "Country metadata includes aggregate economies", "Exclude aggregates; trim labels; type coordinates; add two UN-only territories",
           len(wb) - len(wb_codes), "Do not count regions as countries; retain UN territories without inventing WB metadata",
           len(wb), len(countries), "metadata rows (after includes 2 UN-only territories)")

    observations, wb_wide_rows = [], 0
    for indicator, (label, unit) in INDICATORS.items():
        files = list((raw / "datasets" / indicator).glob("API_*.csv"))
        if len(files) != 1:
            raise ValueError(f"Expected one WB CSV for {indicator}, got {len(files)}")
        frame = pd.read_csv(files[0], skiprows=4, dtype="string", keep_default_na=False)
        frame = frame.loc[:, ~frame.columns.str.startswith("Unnamed:")]
        if not frame["Indicator Code"].eq(indicator).all():
            raise ValueError(f"Unexpected indicator in {files[0]}")
        profiles += profile(frame, indicator, "raw_wide")
        wb_wide_rows += len(frame)
        years = [c for c in frame if c.isdigit()]
        long = frame.melt(id_vars=["Country Name", "Country Code", "Indicator Code"], value_vars=years,
                          var_name="year", value_name="raw_value")
        long = long.rename(columns={"Country Name": "source_country_name", "Country Code": "country_code", "Indicator Code": "indicator_code"})
        long["country_code"] = long.country_code.str.strip().str.upper()
        unknown = set(long.country_code) - wb_codes - aggregate_wb_codes
        if unknown:
            raise ValueError(f"WB codes missing from country metadata: {unknown}")
        before = len(long)
        long = long[long.country_code.isin(wb_codes)].copy()
        record(f"{indicator}:aggregates", "World/regional/economic totals mixed with countries", "Exclude aggregate observations",
               before-len(long), "Avoid double counting in later country and regional analysis", before, len(long), "country-year cells")
        long["year"] = long.year.astype(int)
        long["value"], long["value_status"] = parse_value(long.raw_value, 100 if indicator in SHARES else None)
        missing = int(long.value_status.eq("missing").sum())
        invalid = int(long.value_status.eq("invalid").sum())
        record(f"{indicator}:missing", "Sparse annual series", "Retain null values with missing status; no interpolation or zero fill", missing,
               "Different reporting years do not justify inventing observations", missing, int(long.value.isna().sum()), "missing cells before; null cells after including invalid values")
        record(f"{indicator}:invalid", "Negative, nonfinite, unparseable values or sector shares above 100", "Set cleaned value to null, retain raw_value and invalid status", invalid,
               "Sector shares are bounded percentages; stress percentages have no 100 percent cap", invalid, 0, "invalid values in analytic value column")
        long["unit"] = unit
        long["country_name"] = long.country_code.map(canonical)
        long["source_file"] = files[0].relative_to(raw).as_posix()
        long["source"] = "World Bank WDI"
        n = len(long)
        long = deduplicate(long, ["country_code", "year", "indicator_code"])
        record(f"{indicator}:duplicates", "Possible duplicate observations", "Remove exact duplicates; fail on conflicting keys", n-len(long),
               "Never average or arbitrarily choose conflicting observations", n, len(long), "rows")
        observations.append(long)
    water = pd.concat(observations, ignore_index=True)
    water["outlier_iqr"] = flag_outliers(water, ["indicator_code"])
    record("wb_outliers", "Extreme values within an indicator", "Flag outside 1.5 IQR; retain valid values", water.outlier_iqr.sum(),
           "Global country distributions are skewed; extremes are not proof of an error", 0, int(water.outlier_iqr.sum()), "outliers explicitly flagged")

    un_raw = json.loads((raw / "sdg_642_water_stress.json").read_text(encoding="utf-8"))
    codes = json.loads((raw / "sdg_642_codelists.json").read_text(encoding="utf-8"))
    activities = {c["code"]: c["description"] for d in codes["dimensions"] if d["id"] == "Activity" for c in d["codes"]}
    normalized_raw = pd.json_normalize(un_raw)
    # Encode arrays for profiling and exact-duplicate comparison, preserving raw JSON separately.
    for col in normalized_raw:
        normalized_raw[col] = normalized_raw[col].map(lambda v: json.dumps(v, sort_keys=True) if isinstance(v, (dict, list)) else v)
    profiles += profile(normalized_raw, "un_water_stress", "raw")
    area_rows, un_rows, aggregate_rows = {}, [], []
    for r in un_raw:
        area = str(int(r["geoAreaCode"]))
        aggregate = area in AGGREGATE_CODES
        iso = None if aggregate else UN_ONLY.get(area) or ALIASES.get(r["geoAreaName"]) or names.get(r["geoAreaName"])
        if not aggregate and iso not in canonical:
            raise ValueError(f"Unmapped UN country: {area} {r['geoAreaName']}")
        year = float(r["timePeriodStart"])
        if not year.is_integer() or not 1900 <= year <= 2100:
            raise ValueError(f"Invalid UN reporting year: {year}")
        if r["attributes"]["Units"] != "PERCENT" or r["series"] != "ER_H2O_STRESS":
            raise ValueError("Unexpected UN unit or series")
        activity = r["dimensions"]["Activity"]
        if activity not in activities:
            raise ValueError(f"Unknown activity: {activity}")
        area_rows[area] = dict(un_area_code=area, un_area_name=r["geoAreaName"], country_code=iso,
                               area_type="aggregate" if aggregate else "country_or_territory",
                               country_name=canonical.get(iso),
                               mapping_method="aggregate excluded" if aggregate else "UN-only territory" if area in UN_ONLY else "explicit alias" if r["geoAreaName"] in ALIASES else "exact name")
        row = dict(country_code=iso, un_area_code=area, country_name=canonical.get(iso, r["geoAreaName"]),
                   source_country_name=r["geoAreaName"], year=int(year), activity_code=activity,
                   activity_name=activities[activity], reporting_type=r["dimensions"]["Reporting Type"],
                   raw_value=r["value"], unit="percent", source=r["source"],
                   attributes_json=json.dumps(r["attributes"], ensure_ascii=False, sort_keys=True),
                   dimensions_json=json.dumps(r["dimensions"], ensure_ascii=False, sort_keys=True),
                   footnotes_json=json.dumps(r.get("footnotes", []), ensure_ascii=False))
        (aggregate_rows if aggregate else un_rows).append(row)
    un = pd.DataFrame(un_rows)
    un["value"], un["value_status"] = parse_value(un.raw_value)
    n = len(un)
    un = deduplicate(un, ["un_area_code", "year", "activity_code", "reporting_type"])
    un["outlier_iqr"] = flag_outliers(un, ["activity_code", "reporting_type"])
    record("un_aggregates", "UN country and regional observations mixed", "Separate aggregates into un_aggregates.csv", len(aggregate_rows),
           "Aggregate membership overlaps; do not mix with individual countries", len(un_raw), len(un_rows), "country/territory observations")
    record("un_country_names", "UN and World Bank country naming differs", "Join through reviewed country crosswalk; preserve source labels", int(un.source_country_name.ne(un.country_name).sum()),
           "Stable country codes permit later SQL/MongoDB joins", int(un.source_country_name.ne(un.country_name).sum()), 0, "country names inconsistent with canonical dimension")
    record("un_year_type", "UN years stored as floating point", "Validate integral years and convert to integer", len(un),
           "Exact annual keys prevent mismatches", len(un), 0, "floating-point years")
    record("un_values", "Values stored as text; possible missing or impossible observations", "Parse percentages; retain null statuses; flag outliers", len(un),
           "Do not cap stress at 100 or confuse sector stress with sector withdrawal shares", int(un.value_status.ne("observed").sum()), int(un.value.isna().sum()), "missing/invalid measurements")
    record("un_duplicates", "Possible duplicate UN observations", "Remove exact repeats; fail on conflicting keys", n-len(un),
           "Activity and reporting type are part of the observation key", n, len(un), "rows")
    record("un_outliers", "Extreme stress ratios", "Flag within activity using 1.5 IQR; retain values", un.outlier_iqr.sum(),
           "High stress is central to the guiding question", 0, int(un.outlier_iqr.sum()), "outliers explicitly flagged")

    countries.sort_values("country_code").to_csv(output / "countries.csv", index=False, lineterminator="\n")
    water = water.sort_values(["country_code", "year", "indicator_code"])
    water.to_csv(output / "world_bank_observations.csv", index=False, lineterminator="\n")
    un = un.sort_values(["country_code", "year", "activity_code", "reporting_type"])
    un.to_csv(output / "un_water_stress.csv", index=False, lineterminator="\n")
    pd.DataFrame(aggregate_rows).to_csv(output / "un_aggregates.csv", index=False, lineterminator="\n")
    pd.DataFrame(area_rows.values()).sort_values("un_area_code").to_csv(output / "country_crosswalk.csv", index=False, lineterminator="\n")
    panel = water.pivot(index=["country_code", "year"], columns="indicator_code", values="value").rename(columns={k: v[0] for k, v in INDICATORS.items()}).reset_index()
    panel = panel.merge(countries[["country_code", "country_name", "region", "income_level"]], on="country_code", validate="many_to_one")
    panel.to_csv(output / "country_year.csv", index=False, lineterminator="\n")
    # Nested source dimensions, attributes and footnotes remain available for MongoDB.
    docs = []
    for row in un.to_dict("records"):
        for key in ["attributes", "dimensions", "footnotes"]:
            row[key] = json.loads(row.pop(key + "_json"))
        row["value"] = None if pd.isna(row["value"]) else float(row["value"])
        docs.append(row)
    write_json(output / "un_water_stress.json", docs)
    for frame, name in [(water, "world_bank_observations"), (un, "un_water_stress"), (panel, "country_year")]:
        profiles += profile(frame, name, "clean")
    pd.DataFrame(profiles).to_csv(reports / "data_profile.csv", index=False, lineterminator="\n")
    pd.DataFrame(log).to_csv(reports / "cleaning_log.csv", index=False, lineterminator="\n")
    pd.DataFrame(evidence).to_csv(reports / "before_after.csv", index=False, lineterminator="\n")
    write_json(reports / "raw_manifest.json", manifest)
    summary = dict(raw_un_records=len(un_raw), raw_wb_country_indicator_rows=wb_wide_rows,
                   raw_wb_year_cells=wb_wide_rows * len(years), clean_countries=len(countries),
                   clean_wb_observations=len(water), observed_wb_values=int(water.value.notna().sum()),
                   missing_wb_values=int(water.value_status.eq("missing").sum()),
                   invalid_wb_values=int(water.value_status.eq("invalid").sum()),
                   clean_un_observations=len(un), un_aggregate_observations=len(aggregate_rows),
                   clean_country_year_rows=len(panel), un_year_min=int(un.year.min()), un_year_max=int(un.year.max()),
                   wb_outlier_flags=int(water.outlier_iqr.sum()), un_outlier_flags=int(un.outlier_iqr.sum()))
    write_json(reports / "summary.json", summary)
    text = ["# Phase 1 cleaning results", "", "Generated by `python cleaning/clean.py` from the bundled raw snapshot.", "",
            "## Dataset counts", "", "| Measure | Count |", "| --- | ---: |"]
    text += [f"| {k} | {v:,} |" for k, v in summary.items()]
    text += ["", "## Before and after evidence", "", "Counts refer to the population stated in each metric. Missing data is retained; invalid analytic values become null.", "",
             "| Step | Metric | Before | After |", "| --- | --- | ---: | ---: |"]
    text += [f"| {r['step']} | {r['metric']} | {r['before']} | {r['after']} |" for r in evidence]
    text += ["", "## Interpretation", "", "The UN and World Bank are two distribution sources, but water indicators may share FAO/AQUASTAT origins. They are not independent measurements. Do not concatenate their stress values and count both as distinct evidence.",
             "", "The country-year panel uses exact years only. Empty fields remain unavailable. Sector withdrawal shares and sector contributions to water stress have different denominators. UN aggregate rows are exported separately and must not be summed with country observations.",
             "", "IQR flags identify review candidates across global distributions, not measurement errors. Country-level change analysis should use matched reporting years. Precipitation coverage and repeated values require care before interpreting annual changes.", ""]
    (reports / "report.md").write_text("\n".join(text), encoding="utf-8", newline="\n")
    print(json.dumps(summary, indent=2))
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--raw-dir", type=Path, default=ROOT / "data/raw")
    parser.add_argument("--output-dir", type=Path, default=ROOT / "data/clean")
    parser.add_argument("--reports-dir", type=Path, default=ROOT / "cleaning/reports")
    args = parser.parse_args()
    # Prevent accidental writes over source data, including custom CLI paths.
    raw_path = args.raw_dir.resolve()
    for path in [args.output_dir.resolve(), args.reports_dir.resolve()]:
        if path == raw_path or raw_path in path.parents or path in raw_path.parents:
            parser.error("Output/report directories must be separate from raw inputs")
    run(args.raw_dir, args.output_dir, args.reports_dir)
