#!/usr/bin/env python3
"""Fail-closed validation of signed iOS entitlements against a provisioning profile."""
import argparse
import plistlib
import sys

APP_ID = "application-identifier"
TEAM = "com.apple.developer.team-identifier"
GROUPS = "com.apple.security.application-groups"
KEYCHAINS = "keychain-access-groups"


def permitted(value, rule):
    """Match exact values or a single trailing wildcard, including list values."""
    if isinstance(value, str) and isinstance(rule, str):
        if "*" in rule[:-1]:
            return False
        return value == rule or (rule.endswith("*") and value.startswith(rule[:-1]))
    if isinstance(value, list) and isinstance(rule, list):
        return all(any(permitted(item, allowed) for allowed in rule) for item in value)
    if isinstance(value, dict) and isinstance(rule, dict):
        return all(key in rule and permitted(item, rule[key]) for key, item in value.items())
    return value == rule


def validate(signed, profile, bundle_id, expected_groups=None):
    errors = []
    if not isinstance(signed, dict) or not signed:
        return ["signed entitlements are missing or malformed"]
    if not isinstance(profile, dict) or not profile:
        return ["provisioning profile is missing or malformed"]
    if not isinstance(bundle_id, str) or not bundle_id.strip():
        return ["bundle identifier is missing"]

    allowed = profile.get("Entitlements")
    if not isinstance(allowed, dict) or not allowed:
        errors.append("profile Entitlements dictionary is missing or malformed")
        allowed = {}
    teams = profile.get("TeamIdentifier")
    if not isinstance(teams, list) or not teams:
        errors.append("profile TeamIdentifier is missing or malformed")
        teams = []

    signed_team = signed.get(TEAM)
    if not isinstance(signed_team, str) or not signed_team:
        errors.append("signed team identifier is missing")
    elif signed_team not in teams:
        errors.append("signed team identifier is not authorized by profile")

    signed_app_id = signed.get(APP_ID)
    profile_app_id = allowed.get(APP_ID)
    if not isinstance(signed_app_id, str) or not signed_app_id:
        errors.append("signed application-identifier is missing")
    elif not signed_app_id.endswith("." + bundle_id):
        errors.append("signed application-identifier does not match bundle ID")
    if not isinstance(profile_app_id, str) or not profile_app_id:
        errors.append("profile application-identifier is missing")
    elif isinstance(signed_app_id, str) and not permitted(signed_app_id, profile_app_id):
        errors.append("profile does not authorize signed application-identifier")

    for key, value in signed.items():
        if key not in allowed:
            errors.append("signed entitlement %r is absent from profile" % key)
        elif not permitted(value, allowed[key]):
            errors.append("profile does not authorize signed entitlement %r" % key)

    groups = signed.get(GROUPS)
    if not isinstance(groups, list) or not groups or not all(isinstance(x, str) and x for x in groups):
        errors.append("signed App Groups entitlement is missing or malformed")
    if expected_groups is not None and groups != expected_groups:
        errors.append("signed App Groups do not exactly match expected groups")

    keychains = signed.get(KEYCHAINS)
    if keychains is not None:
        if not isinstance(keychains, list) or not all(isinstance(x, str) and x for x in keychains):
            errors.append("signed keychain-access-groups is malformed")
        elif KEYCHAINS not in allowed or not permitted(keychains, allowed[KEYCHAINS]):
            errors.append("profile does not authorize all signed keychain-access-groups")
    return errors


def validate_group_consistency(host_signed, extension_signed, expected_groups=None):
    errors = []
    host_groups = host_signed.get(GROUPS) if isinstance(host_signed, dict) else None
    extension_groups = extension_signed.get(GROUPS) if isinstance(extension_signed, dict) else None
    if not isinstance(host_groups, list) or not host_groups:
        errors.append("host signed App Groups are missing or malformed")
    if not isinstance(extension_groups, list) or not extension_groups:
        errors.append("extension signed App Groups are missing or malformed")
    if isinstance(host_groups, list) and isinstance(extension_groups, list) and host_groups != extension_groups:
        errors.append("host and extension App Groups differ")
    if expected_groups is not None and (host_groups != expected_groups or extension_groups != expected_groups):
        errors.append("host or extension App Groups differ from expected groups")
    return errors


def load_plist(path):
    with open(path, "rb") as stream:
        value = plistlib.load(stream)
    if not isinstance(value, dict):
        raise ValueError("%s: plist root must be a dictionary" % path)
    return value


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--signed", required=True)
    parser.add_argument("--profile", required=True)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--expected-group", action="append", default=[])
    parser.add_argument("--host-signed")
    args = parser.parse_args()
    try:
        signed = load_plist(args.signed)
        profile = load_plist(args.profile)
        errors = validate(signed, profile, args.bundle_id,
                          args.expected_group if args.expected_group else None)
        if args.host_signed:
            errors.extend(validate_group_consistency(
                load_plist(args.host_signed), signed,
                args.expected_group if args.expected_group else None))
    except Exception as exc:
        print("FAIL: unable to parse validator input: %s" % exc, file=sys.stderr)
        return 2
    if errors:
        for error in errors:
            print("FAIL: " + error)
        return 1
    print("PASS: signed entitlements are authorized by the embedded profile")
    if args.host_signed:
        print("PASS: Host and Extension App Groups match exactly")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
