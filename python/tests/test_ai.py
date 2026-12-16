import unittest

from camboard.ai import parse_quad_json


class ParseQuadTests(unittest.TestCase):
    def test_normalized(self):
        parsed = parse_quad_json('{"corners":[[0.1,0.1],[0.9,0.12],[0.88,0.9],[0.12,0.88]],"confidence":0.8}', 1000, 800)
        self.assertIsNotNone(parsed)
        quad, confidence = parsed
        self.assertAlmostEqual(quad[0][0], 0.1, places=6)
        self.assertAlmostEqual(confidence, 0.8)

    def test_pixels(self):
        parsed = parse_quad_json("[[100,80],[900,90],[880,700],[120,690]]", 1000, 800)
        self.assertIsNotNone(parsed)
        quad, _ = parsed
        self.assertAlmostEqual(quad[0][1], 0.1, places=3)

    def test_code_fence(self):
        parsed = parse_quad_json('```json\n{"points":[[0.2,0.2],[0.8,0.2],[0.8,0.8],[0.2,0.8]]}\n```', 100, 100)
        self.assertIsNotNone(parsed)

    def test_rejects_degenerate(self):
        self.assertIsNone(parse_quad_json('{"corners":[],"confidence":0}', 100, 100))
        self.assertIsNone(parse_quad_json("nothing here", 100, 100))


if __name__ == "__main__":
    unittest.main()
