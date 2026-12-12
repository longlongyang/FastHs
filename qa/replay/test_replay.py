import unittest
import run


class Replay(unittest.TestCase):
    def test_exact_boundaries(self):
        run.validate(self.measure(), 1025, 1, 10**9)

    def measure(self):
        return dict(events=1025, kinds=[200, 400, 25, 400], samples=2, elapsed_ns=10**9,
                    allocations=0, region_peak_bytes=0, region_depth=0)

    def test_reject_incomplete_or_allocating(self):
        for delta in (dict(events=1024), dict(samples=1), dict(kinds=[1]), dict(elapsed_ns=10**9-1),
                      dict(elapsed_ns=10**9+1), dict(allocations=1), dict(region_depth=1)):
            with self.subTest(delta=delta), self.assertRaises(ValueError):
                run.validate(dict(self.measure(), **delta), 1025, 1, 10**9)
