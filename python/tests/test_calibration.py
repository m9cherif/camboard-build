import json
import tempfile
import unittest
from pathlib import Path

from camboard.calibration import Calibration


class CalibrationTests(unittest.TestCase):
    def test_project_corners_to_unit_square(self):
        corners = [[0.1, 0.11], [0.9, 0.1], [0.88, 0.88], [0.12, 0.9]]
        calibration = Calibration(corners, "test", 0.9)
        expected = [(0, 0), (1, 0), (1, 1), (0, 1)]
        for (x, y), (u, v) in zip(corners, expected):
            px, py = calibration.project(x, y)
            self.assertAlmostEqual(px, u, places=5)
            self.assertAlmostEqual(py, v, places=5)
        self.assertTrue(calibration.validate()["ok"])

    def test_save_and_load(self):
        corners = [[0.05, 0.06], [0.95, 0.05], [0.94, 0.92], [0.04, 0.9]]
        calibration = Calibration(corners, "persist")
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "cal.json"
            calibration.save(path)
            restored = Calibration.load(path)
        px, py = restored.project(0.95, 0.05)
        self.assertAlmostEqual(px, 1.0, places=5)
        self.assertAlmostEqual(py, 0.0, places=5)

    def test_inside_board(self):
        calibration = Calibration([[0.25, 0.25], [0.75, 0.25], [0.75, 0.75], [0.25, 0.75]], "inside")
        self.assertTrue(calibration.is_inside_board(0.5, 0.5))
        self.assertFalse(calibration.is_inside_board(0.05, 0.5))

    def test_import_json(self):
        calibration = Calibration([[0.05, 0.06], [0.95, 0.05], [0.94, 0.92], [0.04, 0.9]], "exp")
        other = Calibration()
        result = other.import_json(calibration.to_json())
        self.assertTrue(result["ok"])


if __name__ == "__main__":
    unittest.main()
