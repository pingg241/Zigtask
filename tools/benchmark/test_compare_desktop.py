import csv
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

    def test_compares_trial_medians_and_spread_not_pooled_samples(self):
        report = compare(self.manifest, self.root)
        self.assertEqual(report["matched_trials"], 5)
        result = report["comparison"]["argus"]["handles"]["median"]
        self.assertEqual(result["median_paired_delta"], -2)
        self.assertEqual(result["paired_delta_range"], [-2, -2])
        self.assertEqual(result["lower_tie_higher"], [5, 0, 0])

    def test_refuses_reused_run(self):
        self.manifest["trials"][4]["runs"] = self.manifest["trials"][0]["runs"]
        with self.assertRaisesRegex(ValueError, "unique CSV"):
            compare(self.manifest, self.root)

    def test_refuses_different_host_settings(self):
        path = self.root / "argus-4.meta.json"
        metadata = json.loads(path.read_text(encoding="utf-8"))
        path.write_text(json.dumps(dict(metadata, logical_processors=16)), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "settings differ"):
            compare(self.manifest, self.root)

    def test_refuses_missing_sha_and_unrotated_order(self):
        for trial in self.manifest["trials"]:
            trial["order"] = APPS
        with self.assertRaisesRegex(ValueError, "rotate"):
            compare(self.manifest, self.root)
        path = self.root / "argus-4.meta.json"
        metadata = json.loads(path.read_text(encoding="utf-8"))
        path.write_text(json.dumps(dict(metadata, image_sha256=None)), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            compare(self.manifest, self.root)
