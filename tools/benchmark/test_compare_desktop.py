import csv
from datetime import datetime, timedelta, timezone
import json
import tempfile
import unittest
from pathlib import Path

from compare_desktop import APPS, compare
from summarize import FIELDS


class CompareTest(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.manifest = {
            "scenario": "fixed Processes view",
            "same_desktop_and_settings": True,
            "trials": [],
        }
        for i in range(5):
            order = APPS[i % 3 :] + APPS[: i % 3]
            runs = {name: f"{name}-{i}.csv" for name in APPS}
            self.manifest["trials"].append({"order": order, "runs": runs})
            for j, name in enumerate(APPS):
                path = self.root / runs[name]
                with path.open("w", encoding="utf-8", newline="") as stream:
                    writer = csv.DictWriter(stream, fieldnames=("elapsed_ms", *FIELDS))
                    writer.writeheader()
                    for t in range(1, 3):
                        writer.writerow({"elapsed_ms": 1000 * t, **dict.fromkeys(FIELDS, 3 + j + i), "interval_ms": 1000})
                path.with_suffix(".meta.json").write_text(
                    json.dumps(dict(os_build="26100", os_version="10.0", logical_processors=8,
                        warmup_s=60, duration_s=2, interval_ms=1000, samples=2,
                        total_processes_before=201, total_processes_after=203, image_sha256=str(j) * 64)),
                    encoding="utf-8",
                )

    def record_timestamps(self):
        start = datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
        for trial in self.manifest["trials"]:
            for name in trial["order"]:
                path = (self.root / trial["runs"][name]).with_suffix(".meta.json")
                meta = json.loads(path.read_text(encoding="utf-8"))
                sample = start + timedelta(seconds=meta["warmup_s"])
                end = sample + timedelta(seconds=meta["duration_s"])
                meta.update(warmup_started_utc=start.isoformat(), sample_started_utc=sample.isoformat(),
                            sample_ended_utc=end.isoformat())
                path.write_text(json.dumps(meta), encoding="utf-8")
                start = end + timedelta(seconds=2)

    def test_overlapping_or_misordered_windows_fail(self):
        self.record_timestamps()
        self.assertTrue(compare(self.manifest, self.root, diagnostic=True)["run_chronology_verified"])
        trial = self.manifest["trials"][0]
        trial["order"] = list(reversed(trial["order"]))
        with self.assertRaisesRegex(ValueError, "overlap or measured launch order"):
            compare(self.manifest, self.root, diagnostic=True)

    def test_window_wall_clock_must_match_elapsed_sample_time(self):
        self.record_timestamps()
        path = self.root / "argus-4.meta.json"
        meta = json.loads(path.read_text(encoding="utf-8"))
        meta["sample_ended_utc"] = (datetime.fromisoformat(meta["sample_ended_utc"]) + timedelta(seconds=10)).isoformat()
        path.write_text(json.dumps(meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "disagrees with elapsed samples"):
            compare(self.manifest, self.root, diagnostic=True)

    def test_requires_explicit_utc_and_refuses_mixed_capture_versions(self):
        self.record_timestamps()
        path = self.root / "argus-4.meta.json"
        meta = json.loads(path.read_text(encoding="utf-8"))
        meta["sample_ended_utc"] = meta["sample_ended_utc"].removesuffix("+00:00")
        path.write_text(json.dumps(meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "must specify UTC"):
            compare(self.manifest, self.root, diagnostic=True)
        for field in ("warmup_started_utc", "sample_started_utc", "sample_ended_utc"):
            del meta[field]
        path.write_text(json.dumps(meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "cannot mix"):
            compare(self.manifest, self.root, diagnostic=True)

    def test_compares_trial_medians_and_spread_not_pooled_samples(self):
        report = compare(self.manifest, self.root, diagnostic=True)
        self.assertEqual(report["matched_trials"], 5)
        self.assertFalse(report["run_chronology_verified"])
        result = report["comparison"]["argus"]["handles"]["median"]
        self.assertEqual(result["median_paired_delta"], -2)
        self.assertEqual(result["paired_delta_range"], [-2, -2])
        self.assertEqual(result["lower_tie_higher"], [5, 0, 0])

    def test_short_series_is_diagnostic_only(self):
        with self.assertRaisesRegex(ValueError, "need at least 60 s"):
            compare(self.manifest, self.root)
        report = compare(self.manifest, self.root, diagnostic=True)
        self.assertIs(report["diagnostic_only"], True)

    def test_formal_run_accepts_actual_five_minute_samples(self):
        for path in self.root.glob("*.csv"):
            with path.open("w", encoding="utf-8", newline="") as stream:
                writer = csv.DictWriter(stream, fieldnames=("elapsed_ms", *FIELDS))
                writer.writeheader()
                for i in range(1, 301):
                    writer.writerow({"elapsed_ms": i * 1000, **dict.fromkeys(FIELDS, 1), "interval_ms": 1000})
            meta_path = path.with_suffix(".meta.json")
            meta = json.loads(meta_path.read_text(encoding="utf-8"))
            meta.update(duration_s=300, samples=300)
            meta_path.write_text(json.dumps(meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "three recorded UTC"):
            compare(self.manifest, self.root)
        self.record_timestamps()
        report = compare(self.manifest, self.root)
        self.assertIs(report["diagnostic_only"], False)
        self.assertIs(report["run_chronology_verified"], True)
        self.assertEqual(report["matched_trials"], 5)

    def test_rejects_metadata_window_that_does_not_match_samples(self):
        path = self.root / "argus-4.csv"
        lines = path.read_text(encoding="utf-8").splitlines()
        for i in (1, 2):
            lines[i] = str(10 + (i - 1) * 1000) + "," + lines[i].split(",", 1)[1]
        path.write_text("\n".join(lines) + "\n", encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "declared measurement window"):
            compare(self.manifest, self.root, diagnostic=True)

    def test_explicit_process_set_requires_consistent_scopes_and_helper_fingerprints(self):
        self.manifest["metric_scope"] = "explicit-process-set"
        with self.assertRaisesRegex(ValueError, "declared metric_scope"):
            compare(self.manifest, self.root, diagnostic=True)
        for path in self.root.glob("*.meta.json"):
            meta = json.loads(path.read_text(encoding="utf-8"))
            helpers = ["a" * 64, "a" * 64] if path.name.startswith("argus") else []
            meta.update(metric_scope="explicit-process-set", helper_count=len(helpers), helper_image_sha256=helpers)
            path.write_text(json.dumps(meta), encoding="utf-8")
        report = compare(self.manifest, self.root, diagnostic=True)
        self.assertEqual(report["selected_helper_counts"], {"argus": 2, "taskmgr": 0, "zigtask": 0})
        path = self.root / "argus-4.meta.json"
        meta = json.loads(path.read_text(encoding="utf-8"))
        meta["helper_image_sha256"][0] = "b" * 64
        path.write_text(json.dumps(meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "helper executable set changed"):
            compare(self.manifest, self.root, diagnostic=True)

    def test_foreground_evidence_is_all_or_none_and_geometry_matches(self):
        for path in self.root.glob("*.meta.json"):
            meta = json.loads(path.read_text(encoding="utf-8"))
            meta["window_evidence"] = dict(mode="foreground-at-samples",
                                           client_width=900, client_height=600, dpi=96)
            path.write_text(json.dumps(meta), encoding="utf-8")
        report = compare(self.manifest, self.root, diagnostic=True)
        self.assertEqual(report["window_evidence"]["client_width"], 900)
        path = self.root / "argus-4.meta.json"
        meta = json.loads(path.read_text(encoding="utf-8"))
        meta["window_evidence"]["dpi"] = 144
        path.write_text(json.dumps(meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "reported DPI differs"):
            compare(self.manifest, self.root, diagnostic=True)
        del meta["window_evidence"]
        path.write_text(json.dumps(meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "cannot mix foreground-verified"):
            compare(self.manifest, self.root, diagnostic=True)
        meta["window_evidence"] = dict(mode="foreground-at-samples", client_width=900, client_height=600, dpi=True)
        path.write_text(json.dumps(meta), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "invalid client size"):
            compare(self.manifest, self.root, diagnostic=True)

    def test_token_elevation_evidence_is_typed_consistent_and_never_assumed(self):
        for path in self.root.glob("*.meta.json"):
            value = json.loads(path.read_text(encoding="utf-8"))
            value["token_elevated"] = False
            path.write_text(json.dumps(value), encoding="utf-8")
        self.assertIs(compare(self.manifest, self.root, diagnostic=True)["token_elevated"], False)
        path = self.root / "argus-4.meta.json"
        value = json.loads(path.read_text(encoding="utf-8"))
        for flag, message in [(True, "elevation differs"), (0, "elevation differs"), (None, "cannot mix")]:
            value["token_elevated"] = flag
            path.write_text(json.dumps(value), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, message):
                compare(self.manifest, self.root, diagnostic=True)

    def test_refuses_reused_run(self):
        self.manifest["trials"][4]["runs"] = self.manifest["trials"][0]["runs"]
        with self.assertRaisesRegex(ValueError, "unique CSV"):
            compare(self.manifest, self.root, diagnostic=True)

    def test_refuses_different_host_settings(self):
        path = self.root / "argus-4.meta.json"
        metadata = json.loads(path.read_text(encoding="utf-8"))
        path.write_text(json.dumps(dict(metadata, logical_processors=16)), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "settings differ"):
            compare(self.manifest, self.root, diagnostic=True)

    def test_refuses_missing_sha_and_unrotated_order(self):
        for trial in self.manifest["trials"]:
            trial["order"] = APPS
        with self.assertRaisesRegex(ValueError, "rotate"):
            compare(self.manifest, self.root, diagnostic=True)
        path = self.root / "argus-4.meta.json"
        metadata = json.loads(path.read_text(encoding="utf-8"))
        path.write_text(json.dumps(dict(metadata, image_sha256=None)), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            compare(self.manifest, self.root, diagnostic=True)
