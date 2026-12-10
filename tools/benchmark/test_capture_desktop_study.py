import json
from pathlib import Path
from types import SimpleNamespace
import tempfile
import unittest
from unittest.mock import patch

from capture_desktop_study import assemble, capture, initialize, load_plan, order_for, slot


class DesktopStudyTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.sha = {"zigtask": "1" * 64, "taskmgr": "2" * 64, "argus": "3" * 64}
        initialize(self.root, "Same Processes page and power plan", self.sha)

    def fake(self, args, **kwargs):
        self.assertEqual(args[:3], ["pwsh.exe", "-NoLogo", "-NoProfile"])
        self.assertIn("-RequireForeground", args)
        self.assertIn("-RequireSameElevation", args)
        output = Path(args[args.index("-OutputPrefix") + 1])
        output.with_suffix(".csv").write_text("test fixture", encoding="utf-8")
        metadata = {"image_sha256": args[args.index("-ExpectedImageSha") + 1],
                    "token_elevated": False,
                    "window_evidence": {"mode": "foreground-at-samples"}}
        output.with_suffix(".meta.json").write_text(json.dumps(metadata), encoding="utf-8")
        return SimpleNamespace(returncode=0)

    def test_wrong_platform_starts_nothing(self):
        with self.assertRaisesRegex(ValueError, "native"):
            capture(self.root, 1, "argus", 389, runner=self.fake, platform="posix")

    def test_failure_leaves_slot_available_without_blocking_later_tools(self):
        with self.assertRaisesRegex(ValueError, "slot remains"):
            capture(self.root, 1, "zigtask", 791,
                    runner=lambda *_a, **_k: SimpleNamespace(returncode=1), platform="nt")
        self.assertFalse(slot(self.root, 1, "zigtask").exists())
        capture(self.root, 1, "taskmgr", 792, runner=self.fake, platform="nt")
        self.assertTrue((slot(self.root, 1, "taskmgr") / "capture.csv").is_file())
        with self.assertRaisesRegex(ValueError, "already exists"):
            capture(self.root, 1, "taskmgr", 793, runner=self.fake, platform="nt")

    def test_report_only_uses_complete_rounds_and_requires_manual_attestation(self):
        self.assertEqual(load_plan(self.root)["sha256"], self.sha)
        self.assertEqual(order_for(2), ("taskmgr", "argus", "zigtask"))
        for app in order_for(2):
            capture(self.root, 2, app, 567, runner=self.fake, platform="nt")
        capture(self.root, 1, "zigtask", 568, runner=self.fake, platform="nt")
        with self.assertRaisesRegex(ValueError, "Confirm"):
            assemble(self.root, confirmed=False)
        with patch("capture_desktop_study.compare", return_value={"actual": True}) as mock:
            manifest, report = assemble(self.root, confirmed=True)
        self.assertEqual(report, {"actual": True})
        self.assertEqual(len(manifest["trials"]), 1)
        self.assertEqual(manifest["trials"][0]["runs"]["argus"], "trial-02-argus/capture.csv")
        mock.assert_called_once_with(manifest, self.root)

    def test_mismatched_image_cannot_be_registered(self):
        def wrong(args, **kwargs):
            result = self.fake(args, **kwargs)
            target = Path(args[args.index("-OutputPrefix") + 1]).with_suffix(".meta.json")
            meta = json.loads(target.read_text(encoding="utf-8"))
            meta["image_sha256"] = "f" * 64
            target.write_text(json.dumps(meta), encoding="utf-8")
            return result

        with self.assertRaisesRegex(ValueError, "verified evidence"):
            capture(self.root, 3, "argus", 992, runner=wrong, platform="nt")
        self.assertFalse(slot(self.root, 3, "argus").exists())


if __name__ == "__main__":
    unittest.main()
