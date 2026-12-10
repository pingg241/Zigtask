"""Summarize one process-cost CSV; never pool unrelated runs."""
import argparse
import csv
import json
import math
import statistics

FIELDS = ("machine_cpu_pct", "working_set_bytes", "private_bytes", "handles", "interval_ms")


def summarize(rows):
    samples = {k: [] for k in FIELDS}
    previous = None
    for row in rows:
        stamp = float(row["elapsed_ms"])
        if not math.isfinite(stamp) or stamp < 0 or (previous is not None and stamp <= previous):
            raise ValueError("expected increasing finite elapsed_ms")
        span = float(row["interval_ms"])
        if previous is not None and not math.isclose(stamp - previous, span, rel_tol=0, abs_tol=0.01):
            raise ValueError("interval_ms disagrees with successive elapsed_ms")
        previous = stamp
        for key, values in samples.items():
            value = float(row[key])
            if not math.isfinite(value) or value < 0 or (key == "interval_ms" and value == 0):
                raise ValueError(f"invalid {key}")
            values.append(value)
    count = len(samples[FIELDS[0]])
    if count < 2:
        raise ValueError("need at least two samples")
    return {
        "samples": count,
        "last_elapsed_ms": previous,
        "metrics": {
            key: {
                "median": statistics.median(values),
                "p95": sorted(values)[math.ceil(count * 0.95) - 1],
                "max": max(values),
            }
            for key, values in samples.items()
        },
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", help="path emitted by Measure-ProcessCost.ps1")
    args = parser.parse_args()
    with open(args.csv, encoding="utf-8-sig", newline="") as stream:
        print(json.dumps(summarize(csv.DictReader(stream)), indent=2))


if __name__ == "__main__":
    main()
