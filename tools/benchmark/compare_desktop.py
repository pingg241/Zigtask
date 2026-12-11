"""Compare matched desktop process-cost runs without pooling raw samples."""
import argparse
import csv
from datetime import datetime, timedelta
import json
from pathlib import Path
import re
import statistics

from summarize import summarize

APPS = ("zigtask", "taskmgr", "argus")
SETUP = ("os_build", "os_version", "logical_processors", "warmup_s", "duration_s", "interval_ms")
METRICS = ("machine_cpu_pct", "working_set_bytes", "private_bytes", "handles")
TIMESTAMPS = ("warmup_started_utc", "sample_started_utc", "sample_ended_utc")
SHA = re.compile(r"[0-9a-f]{64}\Z", re.IGNORECASE)


def json_file(path):
    return json.loads(path.read_text(encoding="utf-8-sig"))


def recorded_settings(metadata):
    required_positive = ("logical_processors", "duration_s", "interval_ms")
    if any(type(metadata[key]) is not int or metadata[key] <= 0 for key in required_positive):
        raise ValueError("invalid recorded measurement settings")
    warmup = metadata["warmup_s"]
    if type(warmup) is not int or warmup < 0:
        raise ValueError("invalid recorded warm-up")
    return tuple(metadata[field] for field in SETUP)


def measured_window(metadata, elapsed_ms, *, diagnostic):
    if diagnostic and not any(key in metadata for key in TIMESTAMPS):
        return None
    if not all(key in metadata for key in TIMESTAMPS):
        raise ValueError("all three recorded UTC run timestamps are required")
    try:
        warmup, sample, end = (
            datetime.fromisoformat(metadata[key].replace("Z", "+00:00"))
            for key in TIMESTAMPS
        )
    except (AttributeError, ValueError):
        raise ValueError("invalid recorded UTC run timestamps") from None
    if any(stamp.utcoffset() != timedelta(0) for stamp in (warmup, sample, end)):
        raise ValueError("recorded run timestamps must specify UTC")
    wall_warmup = (sample - warmup).total_seconds()
    wall_sample_ms = (end - sample).total_seconds() * 1000
    if not warmup <= sample < end or wall_warmup < max(0, metadata["warmup_s"] - 1):
        raise ValueError("recorded wall-clock warm-up or run order is inconsistent")
    if abs(wall_sample_ms - elapsed_ms) > max(1000, 2 * metadata["interval_ms"]):
        raise ValueError("recorded UTC sampling window disagrees with elapsed samples")
    return warmup, end


def compare(manifest, root, *, diagnostic=False):
    scenario = manifest.get("scenario")
    if not isinstance(scenario, str) or not scenario.strip():
        raise ValueError("record the matching desktop view and settings in scenario")
    trials = manifest.get("trials")
    if not isinstance(trials, list) or len(trials) < 5:
        raise ValueError("need at least five matched trials with one run of each app")
    if manifest.get("same_desktop_and_settings") is not True:
        raise ValueError("must confirm same desktop, privilege, power, size, DPI and refresh settings")
    scope = manifest.get("metric_scope", "root")
    if scope not in ("root", "explicit-process-set"):
        raise ValueError("unsupported metric_scope")
    root = root.resolve()
    timing = None
    helpers_by_app = {}
    versions = {}
    seen = set()
    positions = {name: set() for name in APPS}
    summaries = []
    previous_end = None
    first_window = None
    window_probe_used = None
    elevation_checked = None
    elevation = None
    have_window = None
    for trial in trials:
        order = trial["order"]
        runs = trial["runs"]
        if sorted(order) != sorted(APPS) or set(runs) != set(APPS):
            raise ValueError("every trial must record each app and its actual launch order")
        sample = {}
        host_process_counts = []
        for pos, name in enumerate(order):
            positions[name].add(pos)
            path = (root / runs[name]).resolve()
            if not path.is_relative_to(root) or path.suffix != ".csv" or path in seen:
                raise ValueError("each run must have a unique CSV below the manifest directory")
            seen.add(path)
            metadata_path = path.with_suffix(".meta.json").resolve()
            if not metadata_path.is_relative_to(root):
                raise ValueError("run metadata must be below the manifest directory")
            md = json_file(metadata_path)
            if md.get("metric_scope", "root") != scope:
                raise ValueError("all runs must use the declared metric_scope")
            if scope == "explicit-process-set" and not {"helper_count", "helper_image_sha256"} <= md.keys():
                raise ValueError(f"{name}: missing selected helper identities")
            helpers = md.get("helper_image_sha256", [])
            count = md.get("helper_count", 0)
            if (type(count) is not int or not 0 <= count <= 15 or not isinstance(helpers, list)
                    or len(helpers) != count or any(not isinstance(h, str) or not SHA.fullmatch(h) for h in helpers)
                    or (scope == "root" and count != 0)):
                raise ValueError(f"{name}: invalid selected helper identities")
            fingerprints = tuple(sorted(h.lower() for h in helpers))
            if helpers_by_app.setdefault(name, fingerprints) != fingerprints:
                raise ValueError(f"{name}: selected helper executable set changed")
            elevated = md.get("token_elevated")
            if elevation_checked is None:
                elevation_checked = elevated is not None
                elevation = elevated
            if elevation_checked != (elevated is not None):
                raise ValueError("cannot mix verified and unverified token elevation")
            if elevated is not None and (type(elevated) is not bool or elevated != elevation):
                raise ValueError("verified token elevation differs")
            evidence = md.get("window_evidence")
            if window_probe_used is None:
                window_probe_used = evidence is not None
            if window_probe_used != (evidence is not None):
                raise ValueError("cannot mix foreground-verified and unverified captures")
            if evidence is not None:
                if not isinstance(evidence, dict) or evidence.get("mode") != "foreground-at-samples":
                    raise ValueError("invalid foreground capture evidence")
                fields = ("client_width", "client_height", "dpi")
                if any(type(evidence.get(field)) is not int or evidence[field] <= 0 for field in fields):
                    raise ValueError("invalid client size or reported DPI")
                frame = tuple(evidence[field] for field in fields)
                if first_window is None:
                    first_window = frame
                elif first_window != frame:
                    raise ValueError("recorded client size or reported DPI differs")
            key = recorded_settings(md)
            if timing is None:
                timing = key
            if key != timing:
                raise ValueError("OS, CPU or sampling settings differ")
            if not diagnostic and (md["warmup_s"] < 60 or md["duration_s"] < 300 or md["interval_ms"] != 1000):
                raise ValueError("matched desktop runs need at least 60 s warm-up, 300 s sampling and a 1 s interval")
            for field in ("total_processes_before", "total_processes_after"):
                count = md[field]
                if type(count) is not int or count <= 0:
                    raise ValueError("invalid host process count")
                host_process_counts.append(count)
            digest = md.get("image_sha256")
            if not isinstance(digest, str) or not SHA.fullmatch(digest):
                raise ValueError(f"{name}: missing measured executable SHA-256")
            if versions.setdefault(name, digest.lower()) != digest.lower():
                raise ValueError(f"{name}: measured binary changed")
            with path.open(encoding="utf-8-sig", newline="") as stream:
                data = summarize(csv.DictReader(stream))
            if data["samples"] != md.get("samples"):
                raise ValueError(f"{name}: CSV and metadata sample count differ")
            expected = md["duration_s"] * 1000 // md["interval_ms"]
            if data["samples"] * 10 < expected * 9 or data["samples"] > expected:
                raise ValueError(f"{name}: incomplete or excessive sample count")
            declared_end = md["duration_s"] * 1000
            if not declared_end * 0.9 <= data["last_elapsed_ms"] <= declared_end + 2 * md["interval_ms"]:
                raise ValueError(f"{name}: observed samples do not span the declared measurement window")
            window = measured_window(md, data["last_elapsed_ms"], diagnostic=diagnostic)
            if have_window is None:
                have_window = window is not None
            if have_window != (window is not None):
                raise ValueError("cannot mix timestamped and legacy runs")
            if window is not None:
                start, end = window
                if previous_end is not None and start < previous_end:
                    raise ValueError("run windows overlap or measured launch order differs from the manifest")
                previous_end = end
            sample[name] = data["metrics"]
        floor = min(host_process_counts)
        if max(host_process_counts) - floor > max(5, floor // 10):
            raise ValueError("trial host process counts differ by more than 10% or five processes")
        summaries.append(sample)
    if any(len(p) < len(APPS) for p in positions.values()):
        raise ValueError("rotate all apps through each launch position")
    if len(set(versions.values())) != len(APPS):
        raise ValueError("expected three distinct measured executables")
    report = {}
    for target in APPS[1:]:
        report[target] = {}
        for metric in METRICS:
            row = {}
            for stat in ("median", "p95"):
                a = [trial["zigtask"][metric][stat] for trial in summaries]
                b = [trial[target][metric][stat] for trial in summaries]
                delta = [x - y for x, y in zip(a, b)]
                lower = sum(d < 0 for d in delta)
                higher = sum(d > 0 for d in delta)
                row[stat] = {
                    "zigtask": statistics.median(a),
                    "other": statistics.median(b),
                    "median_paired_delta": statistics.median(delta),
                    "paired_delta_range": [min(delta), max(delta)],
                    "lower_tie_higher": [lower, len(delta) - lower - higher, higher],
                }
            report[target][metric] = row
    return {
        "scenario": scenario,
        "diagnostic_only": diagnostic,
        "run_chronology_verified": have_window,
        "token_elevated": elevation,
        "window_evidence": (
            dict(mode="foreground-at-samples", client_width=first_window[0],
                 client_height=first_window[1], dpi=first_window[2])
            if first_window else None
        ),
        "scope": (
            "one PID per tool; working sets may share memory; excludes helpers and UI latency"
            if scope == "root"
            else "explicit stable process sets; may omit unselected or dynamic helpers and excludes UI latency"
        ),
        "metric_scope": scope,
        "selected_helper_counts": {name: len(items) for name, items in helpers_by_app.items()},
        "settings": dict(zip(SETUP, timing)),
        "matched_trials": len(summaries),
        "image_sha256": versions,
        "comparison": report,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path)
    parser.add_argument("--diagnostic", action="store_true", help="allow a shorter non-comparative tooling check")
    args = parser.parse_args()
    try:
        result = compare(json_file(args.manifest), args.manifest.parent, diagnostic=args.diagnostic)
    except (OSError, TypeError, ValueError, KeyError) as exc:
        parser.error(str(exc))
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
