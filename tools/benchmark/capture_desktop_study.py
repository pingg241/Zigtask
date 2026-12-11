"""Plan/resume a manually prepared, read-only three-app desktop benchmark."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import tempfile

from compare_desktop import APPS, SHA, compare, json_file

SCHEMA = 1
ARGUS_080_X64 = "cb58ed8061b9457cd30c8088fac00eba2efef4f2d23942c8344169c26aae993b"
COLLECTOR = Path(__file__).resolve().with_name("Measure-ProcessCost.ps1")


def exclusive_json(path, data):
    with path.open("x", encoding="utf-8") as stream:
        json.dump(data, stream, indent=2)
        stream.write("\n")


def load_plan(root):
    plan = json_file(root / "study.json")
    hashes = plan["sha256"]
    if (plan["schema"] != SCHEMA or set(hashes) != set(APPS)
            or not all(isinstance(value, str) and SHA.fullmatch(value) for value in hashes.values())
            or len(set(value.lower() for value in hashes.values())) != len(APPS)
            or not isinstance(plan["scenario"], str) or not plan["scenario"].strip()):
        raise ValueError("The study file is not a valid three-app plan.")
    return plan


def initialize(root, scenario, hashes):
    scenario = scenario.strip()
    if not scenario:
        raise ValueError("Describe the matching desktop, page, power and refresh settings.")
    if not all(SHA.fullmatch(value) for value in hashes.values()) or len(set(v.lower() for v in hashes.values())) != len(APPS):
        raise ValueError("Use a distinct SHA-256 for each of the three executables.")
    root.mkdir(parents=True, exist_ok=True)
    exclusive_json(root / "study.json", {"schema": SCHEMA, "scenario": scenario,
                                        "sha256": {k: v.lower() for k, v in hashes.items()}})


def order_for(trial):
    if not 1 <= trial <= 100:
        raise ValueError("Trial must be 1 through 100.")
    shift = (trial - 1) % len(APPS)
    return APPS[shift:] + APPS[:shift]


def slot(root, trial, app):
    return root / f"trial-{trial:02d}-{app}"


def capture(root, trial, app, pid, *, runner=subprocess.run, platform=os.name):
    order_for(trial)
    if app not in APPS or not 1 <= pid <= 2147483647:
        raise ValueError("Choose one of the three apps and its live PID.")
    if platform != "nt":
        raise ValueError("Captures require a native, interactive Windows desktop.")
    plan = load_plan(root)
    final = slot(root, trial, app)
    if final.exists():
        raise ValueError("This capture already exists. Use another trial rather than overwriting it.")
    prefix = "capture"
    with tempfile.TemporaryDirectory(prefix=".capture-", dir=root) as pending:
        output = Path(pending) / prefix
        code = runner([
            "pwsh.exe", "-NoLogo", "-NoProfile", "-File", str(COLLECTOR),
            "-TargetPid", str(pid), "-OutputPrefix", str(output), "-Label", f"Trial {trial}: {app}",
            "-WarmupSeconds", "60", "-DurationSeconds", "300", "-IntervalMs", "1000",
            "-RecordImageSha", "-ExpectedImageSha", plan["sha256"][app],
            "-RequireForeground", "-RequireSameElevation",
        ], check=False).returncode
        if code:
            raise ValueError("Capture failed or was interrupted. The slot remains available for a retry.")
        metadata = json_file(output.with_suffix(".meta.json"))
        evidence = metadata.get("window_evidence")
        image = metadata.get("image_sha256")
        if (not isinstance(image, str) or image.lower() != plan["sha256"][app].lower()
                or type(metadata.get("token_elevated")) is not bool or not isinstance(evidence, dict)
                or evidence.get("mode") != "foreground-at-samples" or not output.with_suffix(".csv").is_file()):
            raise ValueError("Capture did not include the required verified evidence.")
        # Claim the final slot exclusively; incomplete attempts never replace successful captures.
        final.mkdir()
        moved = []
        try:
            for entry in sorted(Path(pending).iterdir()):
                dest = final / entry.name
                entry.rename(dest)
                moved.append(dest)
        except OSError:
            for entry in moved:
                entry.unlink()
            final.rmdir()
            raise


def assemble(root, *, confirmed):
    if not confirmed:
        raise ValueError("Confirm the same desktop, privilege, view, power and refresh settings before reporting.")
    plan = load_plan(root)
    trials = []
    for trial in range(1, 101):
        order = order_for(trial)
        runs = {app: slot(root, trial, app) / "capture.csv" for app in order}
        if not all(path.is_file() for path in runs.values()):
            continue
        for app, path in runs.items():
            meta = json_file(path.with_suffix(".meta.json"))
            image = meta.get("image_sha256")
            if (not isinstance(image, str) or image.lower() != plan["sha256"][app].lower()
                    or type(meta.get("token_elevated")) is not bool
                    or not isinstance(meta.get("window_evidence"), dict)):
                raise ValueError(f"Required capture evidence is missing for trial {trial}, {app}.")
        trials.append({"order": list(order), "runs": {
            app: path.relative_to(root).as_posix() for app, path in runs.items()
        }})
    manifest = {"scenario": plan["scenario"], "same_desktop_and_settings": True, "trials": trials}
    return manifest, compare(manifest, root)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    commands = parser.add_subparsers(dest="operation", required=True)
    init = commands.add_parser("init")
    init.add_argument("--scenario", required=True)
    init.add_argument("--zigtask-sha", required=True)
    init.add_argument("--taskmgr-sha", required=True)
    init.add_argument("--argus-sha", default=ARGUS_080_X64)
    status = commands.add_parser("status")
    status.add_argument("--trials", type=int, default=5)
    record = commands.add_parser("capture")
    record.add_argument("trial", type=int)
    record.add_argument("app", choices=APPS)
    record.add_argument("pid", type=int)
    finish = commands.add_parser("report")
    finish.add_argument("--confirm-settings", action="store_true")
    args = parser.parse_args()
    root = args.directory.resolve()
    try:
        if args.operation == "init":
            initialize(root, args.scenario, {"zigtask": args.zigtask_sha, "taskmgr": args.taskmgr_sha, "argus": args.argus_sha})
            print("Study saved. See status for launch order.")
        elif args.operation == "status":
            load_plan(root)
            order_for(args.trials)
            for trial in range(1, args.trials + 1):
                print(f"{trial:02d}: " + " → ".join(
                    f"{app} [{'ready' if (slot(root, trial, app) / 'capture.csv').is_file() else 'missing'}]"
                    for app in order_for(trial)
                ))
        elif args.operation == "capture":
            capture(root, args.trial, args.app, args.pid)
            print("Verified capture saved.")
        else:
            manifest, report = assemble(root, confirmed=args.confirm_settings)
            exclusive_json(root / "comparison.json", {"manifest": manifest, "report": report})
            print(json.dumps(report, indent=2))
    except (OSError, TypeError, ValueError, KeyError) as exc:
        parser.error(str(exc))


if __name__ == "__main__":
    main()
