import unittest
from unittest import mock

from camboard.ai import AIProvider, parse_quad_json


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


class PollinationsAssistantTests(unittest.TestCase):
    def test_uses_keyless_classic_route_and_default_model(self):
        provider = AIProvider(ai_order=["pollinations"])
        with mock.patch("camboard.ai._post_json", return_value={"choices": [{"message": {"content": "Answer"}}]}) as post:
            result = provider.ask("Help me")
        self.assertEqual(result, {"text": "Answer", "provider": "pollinations"})
        url = post.call_args.args[0]
        payload = post.call_args.args[1]
        self.assertEqual(url, "https://text.pollinations.ai/openai")
        self.assertEqual(payload["model"], "openai")
        self.assertEqual(payload["messages"][-1]["content"], "Help me")
        self.assertNotIn("headers", post.call_args.kwargs)

    def test_current_gen_base_route_remains_keyless(self):
        provider = AIProvider(pollinations_base="https://gen.pollinations.ai/", ai_order=["pollinations"])
        with mock.patch("camboard.ai._post_json", return_value={"choices": [{"message": {"content": "Answer"}}]}) as post:
            result = provider.ask("Help me")
        self.assertEqual(result["provider"], "pollinations")
        self.assertEqual(post.call_args.args[0], "https://gen.pollinations.ai/v1/chat/completions")

    def test_reports_missing_text_provider(self):
        provider = AIProvider(ai_order=["puter"])
        result = provider.ask("Help")
        self.assertEqual(result["provider"], "none")
        self.assertIn("No AI helper available", result["error"])


if __name__ == "__main__":
    unittest.main()


class NvidiaAssistantTests(unittest.TestCase):
    def test_nvidia_routes_through_server_proxy_without_auth(self):
        provider = AIProvider(ai_order=["nvidia"])
        with mock.patch("camboard.ai._post_json", return_value={"choices": [{"message": {"content": "NVIDIA answer"}}]}) as post:
            result = provider.ask("Help me")
        self.assertEqual(result, {"text": "NVIDIA answer", "provider": "nvidia"})
        self.assertEqual(post.call_args.args[0], "https://camboard.chrif.net/web/api/nvidia.php")
        payload = post.call_args.args[1]
        self.assertEqual(payload["model"], "nvidia/nemotron-3.5-super-vl-120b-a12b")
        self.assertEqual(payload["messages"][-1]["content"], "Help me")
        self.assertNotIn("headers", post.call_args.kwargs)
