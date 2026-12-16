import unittest

import numpy as np

from camboard.precision import (
    AdaptiveGate,
    OneEuroFilter,
    OneEuro2D,
    QuadConsensus,
    fit_homography_n,
    predict_point,
    project_homography,
    refine_centroid,
    snap_point,
)


class PrecisionTests(unittest.TestCase):
    def test_one_euro_converges_and_tracks(self):
        f = OneEuroFilter()
        for i in range(60):
            f.filter(0.5 + (0.02 if i % 2 else -0.02), i / 30)
        self.assertAlmostEqual(f.x, 0.5, delta=0.01)
        g = OneEuro2D()
        for i in range(90):
            t = i / 30
            v = g.filter(0.1 + 0.2 * t, 0.4, t)
        self.assertAlmostEqual(v[0], 0.1 + 0.2 * (89 / 30), delta=0.06)
        self.assertAlmostEqual(v[1], 0.4, delta=0.01)

    def test_refine_centroid_subpixel(self):
        def sample(x, y):
            return float(np.exp(-(((x - 10.35) ** 2 + (y - 7.7) ** 2) / 4.0)))

        result = refine_centroid(sample, 10, 8, 4)
        self.assertIsNotNone(result)
        self.assertAlmostEqual(result[0], 10.35, delta=0.25)
        self.assertAlmostEqual(result[1], 7.7, delta=0.25)
        self.assertIsNone(refine_centroid(lambda x, y: 0.0, 5, 5, 3))

    def test_adaptive_gate(self):
        gate = AdaptiveGate(base=0.1, grow=0.05, max_radius=0.4, max_miss=3)
        self.assertIsNone(gate.roi(200, 100))
        gate.hit(0.5, 0.5, 1 / 30)
        tight = gate.roi(200, 100)
        self.assertIsNotNone(tight)
        gate.miss()
        gate.miss()
        wide = gate.roi(200, 100)
        self.assertGreater(wide[2] - wide[0], tight[2] - tight[0])
        for _ in range(5):
            gate.miss()
        self.assertIsNone(gate.roi(200, 100))

    def test_quad_consensus_medians(self):
        c = QuadConsensus(3)
        c.push([[0, 0], [1, 0], [1, 1], [0, 1]])
        c.push([[0.01, 0], [1, 0], [1, 1], [0, 1]])
        result = c.push([[0.02, 0], [1, 0], [1, 1], [0, 1]])
        self.assertEqual(result["count"], 3)
        self.assertAlmostEqual(result["corners"][0][0], 0.01)
        self.assertGreater(result["spread"], 0)

    def test_fit_homography_nine_points(self):
        h = np.array([[1.2, 0.1, 0.05], [-0.08, 1.1, 0.02], [0.001, -0.002, 1.0]])
        src, dst = [], []
        for y in range(3):
            for x in range(3):
                sx, sy = x / 2, y / 2
                src.append([sx, sy])
                dst.append(list(project_homography(h, sx, sy)))
        fitted = fit_homography_n(src, dst)
        self.assertIsNotNone(fitted)
        for sx, sy in src:
            u, v = project_homography(fitted, sx, sy)
            eu, ev = project_homography(h, sx, sy)
            self.assertAlmostEqual(u, eu, places=4)
            self.assertAlmostEqual(v, ev, places=4)
        self.assertIsNone(fit_homography_n([[0, 0]], [[0, 0]]))

    def test_latency_snap(self):
        x, y = predict_point(0.2, 0.3, 1.0, 2.0, 50.0)
        self.assertAlmostEqual(x, 0.25)
        self.assertAlmostEqual(y, 0.4)
        sx, sy = snap_point(0.42, 0.61, 0.1)
        self.assertAlmostEqual(sx, 0.4)
        self.assertAlmostEqual(sy, 0.6)


if __name__ == "__main__":
    unittest.main()
