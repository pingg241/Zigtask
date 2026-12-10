import unittest
from summarize import FIELDS, summarize


class StatisticsTest(unittest.TestCase):
    def test_nearest_rank_and_median(self):
        rows = [{"elapsed_ms": str(i), **{key: str(i) for key in FIELDS}, "interval_ms": "1"} for i in range(1, 21)]
        metric = summarize(rows)["metrics"]["private_bytes"]
        self.assertEqual(metric, {"median": 10.5, "p95": 19.0, "max": 20.0})

    def test_rejects_inconsistent_monotonic_window(self):
        sample = {"elapsed_ms": "1", **dict.fromkeys(FIELDS, "1")}
        with self.assertRaisesRegex(ValueError, "interval_ms disagrees"):
            summarize([sample, dict(sample, elapsed_ms="3")])

    def test_invalid_time_and_nonfinite_data(self):
        sample = {"elapsed_ms": "1", **dict.fromkeys(FIELDS, "1")}
        with self.assertRaises(ValueError):
            summarize([sample, sample])
        with self.assertRaises(ValueError):
            summarize([sample, dict(sample, elapsed_ms="2", machine_cpu_pct="nan")])


if __name__ == "__main__":
    unittest.main()
