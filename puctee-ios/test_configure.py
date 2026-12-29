"""Simulator configuration must never route a callback to another client."""
import unittest

import configure


def build(index):
    return {
        "google_ios_client_id": f"1000{index}-ios.apps.googleusercontent.com",
        "google_server_client_id": f"1000{index}-server.apps.googleusercontent.com",
    }


class ClientSettingsTests(unittest.TestCase):
    def test_reject_missing_mixed_or_malformed_clients(self):
        for invalid in ("", "puctee", "10001-ios.apps.googleusercontent.com\nOTHER = secret",
                        build(1)["google_server_client_id"]):
            with self.assertRaises(ValueError):
                configure.generate({"staging": {**build(1), "google_ios_client_id": invalid}})
        for key in ("google_ios_client_id", "google_server_client_id"):
            with self.assertRaises(ValueError):
                configure.generate({"staging": build(1), "production": {**build(2), key: build(1)[key]}})

    def test_uses_only_the_api_and_public_google_clients(self):
        staging = build(1)
        source = configure.generate({"staging": staging})
        self.assertIn("https://puctee-mono-staging-1.up.railway.app/api/", source)
        # Older configuration files may still contain unused storage settings.
        legacy = dict(staging, project="abcdefghijklmnopqrst", key="sb_publishable_" + "x" * 24)
        self.assertEqual(configure.generate({"staging": legacy}), source)
        self.assertNotIn("supabase", source.lower())
        self.assertNotIn(legacy["key"], source)

    def test_configurations_and_single_build(self):
        source = configure.generate({"staging": build(1)})
        self.assertIn("Missing production settings", source)
        for index in (1, 2):
            config = configure.google_settings(build(index))
            self.assertIn(f"GOOGLE_IOS_CLIENT_ID = 1000{index}-ios.apps.googleusercontent.com\n", config)
            self.assertIn(f"GOOGLE_SERVER_CLIENT_ID = 1000{index}-server.apps.googleusercontent.com\n", config)
            self.assertIn(f"GOOGLE_CALLBACK = com.googleusercontent.apps.1000{index}-ios\n", config)
            self.assertNotIn("sb_publishable", config)
