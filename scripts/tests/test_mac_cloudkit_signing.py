import datetime
import importlib.util
import plistlib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("mac_cloudkit_signing", ROOT / "scripts/mac-cloudkit-signing.py")
SIGNING = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SIGNING)

CONTAINER = "iCloud.com.justspeaktoit.alpha"
BUNDLE = "com.justspeaktoit.mac.alpha"
NOW = datetime.datetime(2026, 12, 14, tzinfo=datetime.timezone.utc)


def profile(containers=(CONTAINER,), services=("CloudKit", "CloudDocuments"), environments=("Production",),
            years=18):
    return {
        "ExpirationDate": NOW + datetime.timedelta(days=365 * years),
        "Entitlements": {
            SIGNING.APP_ID: f"TEAM123.{BUNDLE}", SIGNING.TEAM_ID: "TEAM123",
            SIGNING.CONTAINERS: list(containers), SIGNING.SERVICES: list(services),
            SIGNING.ENVIRONMENT: list(environments),
        },
    }


class MacCloudKitSigningTests(unittest.TestCase):
    def test_entitlements_add_production_cloudkit_for_the_container_only(self):
        base = {"com.apple.security.device.audio-input": True}
        result = SIGNING.cloudkit_entitlements(base, profile(containers=(CONTAINER, "iCloud.other")), CONTAINER)
        self.assertTrue(result["com.apple.security.device.audio-input"])
        self.assertEqual([CONTAINER], result[SIGNING.CONTAINERS])
        self.assertEqual(["CloudKit"], result[SIGNING.SERVICES])
        self.assertEqual("Production", result[SIGNING.ENVIRONMENT])
        self.assertEqual(f"TEAM123.{BUNDLE}", result[SIGNING.APP_ID])

    def test_profile_without_the_container_is_refused(self):
        with self.assertRaisesRegex(SIGNING.SigningError, "lacks iCloud.com.justspeaktoit.alpha"):
            SIGNING.cloudkit_entitlements({}, profile(containers=("iCloud.com.justspeaktoit",)), CONTAINER)

    def test_profile_parsed_out_of_signed_bytes(self):
        data = b"\x30\x82signed" + plistlib.dumps(profile()) + b"\x00trailer"
        self.assertEqual([CONTAINER], SIGNING.profile_plist(data)["Entitlements"][SIGNING.CONTAINERS])

    def test_signed_app_passes_with_matching_profile(self):
        signed = SIGNING.cloudkit_entitlements({}, profile(), CONTAINER)
        self.assertEqual([], SIGNING.check_signed(signed, profile(), BUNDLE, CONTAINER, NOW))

    def test_app_without_cloudkit_entitlement_fails(self):
        problems = SIGNING.check_signed({SIGNING.APP_ID: f"TEAM123.{BUNDLE}"}, None, BUNDLE, CONTAINER, NOW)
        self.assertTrue(any("History sync would be disabled" in problem for problem in problems))
        self.assertTrue(any("embedded.provisionprofile" in problem for problem in problems))

    def test_development_environment_and_short_lived_profile_fail(self):
        signed = SIGNING.cloudkit_entitlements({}, profile(), CONTAINER)
        signed[SIGNING.ENVIRONMENT] = "Development"
        problems = SIGNING.check_signed(signed, profile(years=0), BUNDLE, CONTAINER, NOW)
        self.assertTrue(any("not 'Production'" in problem for problem in problems))
        self.assertTrue(any("regenerate it" in problem for problem in problems))

    def test_stable_container_does_not_satisfy_alpha(self):
        signed = SIGNING.cloudkit_entitlements({}, profile(containers=("iCloud.com.justspeaktoit",)),
                                               "iCloud.com.justspeaktoit")
        problems = SIGNING.check_signed(signed, profile(), BUNDLE, CONTAINER, NOW)
        self.assertTrue(any("lacks iCloud.com.justspeaktoit.alpha" in problem for problem in problems))


if __name__ == "__main__":
    unittest.main()
