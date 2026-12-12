"""Error-model table test (scenario 12): every KAGGLE_* code maps to a failed
state message and the OpenAI-style error envelope with a sane HTTP status."""
import unittest

from kaggle_adapter.errors import ERROR_CODES, KaggleError, error_envelope


class TestErrorModel(unittest.TestCase):
    def test_every_code_has_envelope_and_status(self):
        for code, (status, message) in ERROR_CODES.items():
            env = error_envelope(code)
            self.assertEqual(env["error"]["type"], code)
            self.assertEqual(env["error"]["code"], code)
            self.assertTrue(env["error"]["message"])
            self.assertEqual(message, env["error"]["message"])
            self.assertIn(status, (400, 401, 403, 404, 410, 429, 499, 500, 503, 504))

    def test_required_codes_present(self):
        required = ["KAGGLE_NOT_INSTALLED", "AUTH_REQUIRED", "AUTH_EXPIRED",
                    "GPU_UNAVAILABLE", "QUOTA_EXHAUSTED", "SESSION_EXPIRED",
                    "CONNECTION_FAILED", "MODEL_UNSUPPORTED", "INSUFFICIENT_MEMORY",
                    "MODEL_LOAD_FAILED", "CONTEXT_EXCEEDED", "GENERATION_TIMEOUT",
                    "REQUEST_CANCELLED", "FEATURE_UNSUPPORTED", "USAGE_NOT_AUTHORIZED"]
        for code in required:
            self.assertIn(code, ERROR_CODES)

    def test_unknown_code_falls_back(self):
        e = KaggleError("NOT_A_REAL_CODE", "x")
        self.assertEqual(e.code, "INTERNAL_ERROR")

    def test_detail_carried(self):
        env = error_envelope("INSUFFICIENT_MEMORY", "need more", {"free_gb": 2})
        self.assertEqual(env["error"]["detail"]["free_gb"], 2)


if __name__ == "__main__":
    unittest.main()
