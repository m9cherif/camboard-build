import unittest

import numpy as np

from camboard.tracker import MarkerTracker, learn_target, matches_hsv, pick_preset, rgb_to_hsv


def dot_frame(width=200, height=150, cx=130, cy=70, radius=10, colour=(230, 30, 40)):
    frame = np.full((height, width, 3), (110, 120, 130), dtype=np.uint8)
    yy, xx = np.mgrid[0:height, 0:width]
    mask = (xx - cx) ** 2 + (yy - cy) ** 2 <= radius ** 2
    frame[mask] = colour
    return frame


class TrackerTests(unittest.TestCase):
    def test_rgb_to_hsv_primary_colours(self):
        red = rgb_to_hsv(np.array([[[255, 0, 0]]], dtype=np.uint8))[0, 0]
        green = rgb_to_hsv(np.array([[[0, 255, 0]]], dtype=np.uint8))[0, 0]
        self.assertAlmostEqual(red[0], 0, places=1)
        self.assertAlmostEqual(green[0], 120, places=1)

    def test_matches_hsv(self):
        target = pick_preset("red")
        red = rgb_to_hsv(np.array([[[230, 40, 45]]], dtype=np.uint8))[0, 0]
        blue = rgb_to_hsv(np.array([[[40, 60, 230]]], dtype=np.uint8))[0, 0]
        self.assertGreater(float(matches_hsv(red, target)), 0)
        self.assertEqual(float(matches_hsv(blue, target)), 0)

    def test_learn_target_recovers_hue(self):
        target = learn_target(dot_frame(colour=(40, 200, 190)), 130, 70, 6)
        self.assertIsNotNone(target)
        self.assertGreater(target["h"], 150)
        self.assertLess(target["h"], 200)

    def test_tracker_locates_marker(self):
        tracker = MarkerTracker(target=pick_preset("red"))
        result = tracker.detect(dot_frame(cx=130, cy=70))
        self.assertIsNotNone(result)
        self.assertLess(abs(result["raw"][0] - 130), 4)
        self.assertLess(abs(result["raw"][1] - 70), 4)
        self.assertGreater(result["confidence"], 0)

    def test_tracker_returns_none_without_marker(self):
        tracker = MarkerTracker(target=pick_preset("red"))
        self.assertIsNone(tracker.detect(dot_frame(colour=(110, 120, 130))))


if __name__ == "__main__":
    unittest.main()
