import unittest

import cv2

from camboard.app import run_selftest, synthetic_frame
from camboard.calibration import Calibration
from camboard.detect import BoardDetector
from camboard.tracker import MarkerTracker, pick_preset


class PipelineTests(unittest.TestCase):
    def test_selftest(self):
        self.assertEqual(run_selftest(), 0)

    def test_detection_and_tracking(self):
        frame, quad, marker = synthetic_frame()
        detection = BoardDetector().detect(frame)
        self.assertTrue(detection.found)
        self.assertIsNotNone(detection.quad)
        self.assertGreater(detection.score, 0.3)
        tracker = MarkerTracker(target=pick_preset("red"))
        result = tracker.detect(cv2.cvtColor(frame, cv2.COLOR_BGR2RGB))
        self.assertIsNotNone(result)
        height, width = frame.shape[:2]
        normalized = [[x / width, y / height] for x, y in detection.quad]
        calibration = Calibration(normalized, detection.source, detection.score)
        mapped = calibration.project(result["x"] / width, result["y"] / height)
        self.assertTrue(0 <= mapped[0] <= 1)
        self.assertTrue(0 <= mapped[1] <= 1)

    def test_control_dry_run(self):
        from camboard.control import DeviceController
        controller = DeviceController(enabled=True, dry_run=True)
        self.assertTrue(controller.move(0.5, 0.5))
        self.assertTrue(controller.click())
        self.assertTrue(controller.scroll(120))
        self.assertIn("move 960,540", controller.log[0])
        self.assertEqual(controller.screen_info()["dry_run"], True)


if __name__ == "__main__":
    unittest.main()
