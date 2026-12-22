import unittest
from validate_entitlements import (
    validate, permitted, validate_group_consistency,
    APP_ID, TEAM, GROUPS, KEYCHAINS,
)

BUNDLE = "com.example.host"
GROUP = "group.com.example.shared"
TEAM_ID = "83K37AS24C"


def fixture():
    signed = {
        APP_ID: TEAM_ID + "." + BUNDLE,
        TEAM: TEAM_ID,
        GROUPS: [GROUP],
        KEYCHAINS: [TEAM_ID + ".com.example.shared", TEAM_ID + ".com.example.shared.1"],
        "get-task-allow": True,
    }
    profile = {
        "TeamIdentifier": [TEAM_ID],
        "Entitlements": {
            APP_ID: TEAM_ID + ".*",
            TEAM: TEAM_ID,
            GROUPS: [GROUP],
            KEYCHAINS: [TEAM_ID + ".com.example.shared*"],
            "get-task-allow": True,
        },
    }
    return signed, profile


class ValidatorTests(unittest.TestCase):
    def test_valid_profile_and_signed_entitlements(self):
        signed, profile = fixture()
        self.assertEqual(validate(signed, profile, BUNDLE, [GROUP]), [])

    def test_team_mismatch_fails(self):
        signed, profile = fixture()
        signed[TEAM] = "WRONG"
        self.assertTrue(validate(signed, profile, BUNDLE))

    def test_wrong_bundle_identifier_fails(self):
        signed, profile = fixture()
        self.assertTrue(validate(signed, profile, "com.wrong.app"))

    def test_app_group_exact_mismatch_fails(self):
        signed, profile = fixture()
        signed[GROUPS] = ["group.com.other"]
        self.assertTrue(validate(signed, profile, BUNDLE, [GROUP]))

    def test_profile_does_not_authorize_group(self):
        signed, profile = fixture()
        profile["Entitlements"][GROUPS] = ["group.com.other"]
        self.assertTrue(validate(signed, profile, BUNDLE))

    def test_missing_profile_fails_closed(self):
        signed, _ = fixture()
        self.assertTrue(validate(signed, None, BUNDLE))

    def test_extension_bundle_id_wildcard(self):
        signed, profile = fixture()
        extension_id = BUNDLE + ".LiveWidget"
        signed[APP_ID] = TEAM_ID + "." + extension_id
        profile["Entitlements"][APP_ID] = TEAM_ID + "." + BUNDLE + ".*"
        self.assertEqual(validate(signed, profile, extension_id, [GROUP]), [])

    def test_each_keychain_group_must_be_authorized(self):
        signed, profile = fixture()
        signed[KEYCHAINS].append(TEAM_ID + ".unauthorized")
        self.assertTrue(validate(signed, profile, BUNDLE))

    def test_malformed_keychain_list_fails(self):
        signed, profile = fixture()
        signed[KEYCHAINS] = "not-a-list"
        self.assertTrue(validate(signed, profile, BUNDLE))

    def test_unknown_signed_entitlement_fails(self):
        signed, profile = fixture()
        signed["com.apple.private.unknown"] = True
        self.assertTrue(validate(signed, profile, BUNDLE))

    def test_missing_signed_app_identifier_fails(self):
        signed, profile = fixture()
        del signed[APP_ID]
        self.assertTrue(validate(signed, profile, BUNDLE))

    def test_missing_signed_team_fails(self):
        signed, profile = fixture()
        del signed[TEAM]
        self.assertTrue(validate(signed, profile, BUNDLE))

    def test_profile_app_id_mismatch_fails(self):
        signed, profile = fixture()
        profile["Entitlements"][APP_ID] = "OTHERTEAM.*"
        self.assertTrue(validate(signed, profile, BUNDLE))

    def test_wildcard_only_at_end(self):
        self.assertTrue(permitted("abc.def", "abc.*"))
        self.assertFalse(permitted("abc.def", "abc.*.def"))

    def test_expected_groups_are_exact(self):
        signed, profile = fixture()
        self.assertTrue(validate(signed, profile, BUNDLE, [GROUP, "group.extra"]))

    def test_host_extension_groups_match(self):
        host, _ = fixture()
        extension, _ = fixture()
        self.assertEqual(validate_group_consistency(host, extension, [GROUP]), [])

    def test_host_extension_group_mismatch_fails(self):
        host, _ = fixture()
        extension, _ = fixture()
        extension[GROUPS] = ["group.com.other"]
        self.assertTrue(validate_group_consistency(host, extension, [GROUP]))

    def test_missing_extension_group_fails(self):
        host, _ = fixture()
        extension, _ = fixture()
        del extension[GROUPS]
        self.assertTrue(validate_group_consistency(host, extension, [GROUP]))


if __name__ == "__main__":
    unittest.main(verbosity=2)
