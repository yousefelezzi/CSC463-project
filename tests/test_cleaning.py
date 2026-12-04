"""Behavioral checks for transformations and the bundled Phase 1 snapshot."""
import hashlib
import json
import tempfile
import unittest
from pathlib import Path

import pandas as pd

from cleaning.clean import ROOT, SHARES, deduplicate, flag_outliers, parse_value, run


def hashes(directory):
    return {p.relative_to(directory).as_posix(): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in directory.rglob("*") if p.is_file() and p.name != ".DS_Store"}


class TransformTests(unittest.TestCase):
    def test_missing_zero_invalid_and_stress_above_100(self):
        data = pd.Series(["", None, "..", "0", "-1", "abc", "inf", "101", "100"])
        stress, status = parse_value(data)
        self.assertEqual(status.tolist(), ["missing", "missing", "missing", "observed", "invalid", "invalid", "invalid", "observed", "observed"])
        self.assertEqual(stress.iloc[3], 0)
        self.assertEqual(stress.iloc[7], 101)
        shares, status = parse_value(data, 100)
        self.assertTrue(pd.isna(shares.iloc[7]))
        self.assertEqual(status.iloc[7], "invalid")
        self.assertEqual(shares.iloc[8], 100)

    def test_duplicate_conflicts_are_not_silently_averaged(self):
        frame = pd.DataFrame({"key": ["A", "A"], "value": [1, 1]})
        self.assertEqual(len(deduplicate(frame, ["key"])), 1)
        frame.loc[1, "value"] = 2
        with self.assertRaises(ValueError):
            deduplicate(frame, ["key"])

    def test_outliers_are_compared_within_indicator(self):
        frame = pd.DataFrame({"indicator": ["a"] * 5 + ["b"] * 5,
                              "value": [1, 1, 2, 2, 100, 1000, 1000, 2000, 2000, 3000]})
        flags = flag_outliers(frame, ["indicator"])
        self.assertTrue(flags.iloc[4])
        self.assertFalse(flags.iloc[5:].any())
        self.assertEqual(frame.value.iloc[4], 100)


class PipelineTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory()
        cls.output = Path(cls.temp.name) / "clean"
        cls.reports = Path(cls.temp.name) / "reports"
        cls.raw_hashes = hashes(ROOT / "data/raw")
        cls.summary = run(ROOT / "data/raw", cls.output, cls.reports)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def test_raw_inputs_unchanged_and_manifest_matches(self):
        self.assertEqual(self.raw_hashes, hashes(ROOT / "data/raw"))
        manifest = json.loads((self.reports / "raw_manifest.json").read_text())
        self.assertEqual(self.raw_hashes, {r["path"]: r["sha256"] for r in manifest})

    def test_reproduces_checked_in_outputs(self):
        self.assertEqual(hashes(self.output), hashes(ROOT / "data/clean"))
        self.assertEqual(hashes(self.reports), hashes(ROOT / "cleaning/reports"))

    def test_country_keys_and_quality_status(self):
        countries = pd.read_csv(self.output / "countries.csv")
        wb = pd.read_csv(self.output / "world_bank_observations.csv")
        self.assertFalse(countries.country_code.duplicated().any())
        self.assertFalse(wb.duplicated(["country_code", "year", "indicator_code"]).any())
        self.assertTrue(set(wb.country_code) <= set(countries.country_code))
        self.assertEqual(int(wb.value.notna().sum()), self.summary["observed_wb_values"])
        self.assertTrue(wb.loc[wb.value_status.ne("observed"), "value"].isna().all())
        shares = wb[wb.indicator_code.isin(SHARES)].value.dropna()
        self.assertTrue(shares.between(0, 100).all())
        self.assertGreater((wb.loc[wb.indicator_code.eq("ER.H2O.FWST.ZS"), "value"] > 100).sum(), 0)
        self.assertTrue(wb.loc[wb.value_status.eq("invalid"), "raw_value"].notna().all())

    def test_un_grain_nested_fields_and_row_accounting(self):
        docs = json.loads((self.output / "un_water_stress.json").read_text(encoding="utf-8"))
        keys = [(d["un_area_code"], d["year"], d["activity_code"], d["reporting_type"]) for d in docs]
        self.assertEqual(len(keys), len(set(keys)))
        self.assertEqual(len(docs) + self.summary["un_aggregate_observations"], self.summary["raw_un_records"])
        self.assertGreaterEqual(self.summary["raw_un_records"], 10000)
        for d in docs:
            self.assertIsInstance(d["attributes"], dict)
            self.assertIsInstance(d["dimensions"], dict)
            self.assertIsInstance(d["footnotes"], list)
            self.assertIsInstance(d["year"], int)
            self.assertTrue(d["country_code"])


if __name__ == "__main__":
    unittest.main()
