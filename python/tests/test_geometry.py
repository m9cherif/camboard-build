import unittest

import numpy as np

from camboard.geometry import (
    KalmanFilter,
    apply_homography,
    clamp,
    homography_from_quads,
    invert_homography,
    order_quad,
    point_in_quad,
    quad_area,
    quad_quality,
)


class GeometryTests(unittest.TestCase):
    def test_homography_maps_quad(self):
        src = [[12, 20], [300, 10], [280, 190], [20, 210]]
        dst = [[0, 0], [1, 0], [1, 1], [0, 1]]
        h = homography_from_quads(src, dst)
        for (x, y), (u, v) in zip(src, dst):
            mx, my = apply_homography(h, x, y)
            self.assertAlmostEqual(mx, u, places=6)
            self.assertAlmostEqual(my, v, places=6)

    def test_inverse_round_trip(self):
        src = [[0, 0], [640, 0], [640, 480], [0, 480]]
        dst = [[0.1, 0.1], [0.9, 0.05], [0.95, 0.9], [0.05, 0.8]]
        h = homography_from_quads(src, dst)
        inv = invert_homography(h)
        u, v = apply_homography(h, 320, 240)
        x, y = apply_homography(inv, u, v)
        self.assertAlmostEqual(x, 320, places=6)
        self.assertAlmostEqual(y, 240, places=6)

    def test_order_and_quality(self):
        shuffled = [[280, 190], [12, 20], [20, 210], [300, 10]]
        self.assertEqual(order_quad(shuffled), [[12, 20], [300, 10], [280, 190], [20, 210]])
        rect = quad_quality([[0, 0], [160, 0], [160, 100], [0, 100]])
        skew = quad_quality([[0, 0], [160, 60], [120, 100], [0, 100]])
        self.assertGreater(rect["score"], skew["score"])

    def test_area_and_inside(self):
        quad = [[0, 0], [10, 0], [10, 10], [0, 10]]
        self.assertAlmostEqual(quad_area(quad), 100)
        self.assertTrue(point_in_quad(quad, 5, 5))
        self.assertFalse(point_in_quad(quad, 15, 5))

    def test_kalman_converges(self):
        kf = KalmanFilter(process_noise=0.02, measurement_noise=0.4)
        estimate = None
        for i in range(80):
            noise = 0.02 * np.sin(i)
            estimate = kf.update([0.5 + noise, 0.25 - noise])
        self.assertLess(abs(estimate[0] - 0.5), 0.02)
        self.assertLess(abs(estimate[1] - 0.25), 0.02)

    def test_clamp(self):
        self.assertEqual(clamp(5, 0, 1), 1)
        self.assertEqual(clamp(-3, 0, 1), 0)


if __name__ == "__main__":
    unittest.main()
