#!/usr/bin/env python3
"""Source-only entitlement audit; does not build or sign an IPA."""
import os
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REPORT = Path(os.environ.get("RUNNER_TEMP", "/tmp")) / "entitlement-source-audit.txt"
TEAM_EXPECTED = "83K37AS24C"
BUNDLE_PREFIX = "com.kdt.livecontainer"
GROUP_PREFIX = "group.com.SideStore.SideStore."


def require(condition, message, results):
    if not condition:
        results.append("FAIL: " + message)
    else:
        results.append("PASS: " + message)


def parse_xcconfig(path):
    values = {}
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("//") or "=" not in line:
            continue
        key, value = [part.strip() for part in line.rsplit("=", 1)]
        values[key] = value
    return values


def read_plist(path):
    with path.open("rb") as stream:
        value = plistlib.load(stream)
    if not isinstance(value, dict):
        raise ValueError("%s does not contain a plist dictionary" % path)
    return value


def main():
    results = ["ZN'S LIBRARY — SOURCE ENTITLEMENT AUDIT",
               "Mode: source/static only; no archive, signing, IPA or device test."]
    try:
        config = parse_xcconfig(ROOT / "xcconfigs/Global.xcconfig")
        debug_team = config.get("DEVELOPMENT_TEAM[config=Debug]")
        release_team = config.get("DEVELOPMENT_TEAM[config=Release]")
        group = config.get("APP_GROUP_SIDESTORE")
        release_suffix = config.get("DEVELOPMENT_TEAM_SUFFIX[config=Release]")
        require(debug_team == TEAM_EXPECTED and release_team == TEAM_EXPECTED,
                "Debug and Release Team IDs both match the configured signing team", results)
        require(isinstance(group, str) and group.startswith(GROUP_PREFIX) and group.endswith("." + TEAM_EXPECTED),
                "SideStore App Group has the expected container prefix and Team-ID suffix", results)
        require(release_suffix == "." + TEAM_EXPECTED,
                "Release bundle suffix matches the Team ID", results)
        require(config.get("LIVECONTAINER_BUNDLE_IDENTIFIER") == BUNDLE_PREFIX + "$(DEVELOPMENT_TEAM_SUFFIX)",
                "Host bundle identifier remains parameterized through DEVELOPMENT_TEAM_SUFFIX", results)

        host = read_plist(ROOT / "entitlements.xml")
        live = read_plist(ROOT / "LiveProcess/LiveProcess.entitlements")
        launch = read_plist(ROOT / "LaunchAppExtension/LaunchAppExtension.entitlements")
        share = read_plist(ROOT / "ShareExtension/ShareExtension.entitlements")
        group_key = "com.apple.security.application-groups"
        expected_template = ["$(APP_GROUP_SIDESTORE)"]
        require(host.get(group_key) == expected_template and live.get(group_key) == expected_template,
                "Host and LiveProcess request the same dynamic App Group", results)
        require(launch.get(group_key) == expected_template and share.get(group_key) == expected_template,
                "LaunchAppExtension and ShareExtension request the same dynamic App Group", results)
        require(host.get("application-identifier") == "$(DEVELOPMENT_TEAM).$(PRODUCT_BUNDLE_IDENTIFIER)",
                "Host application-identifier uses signing build settings", results)
        require(host.get("com.apple.developer.team-identifier") == "$(DEVELOPMENT_TEAM)",
                "Host team entitlement uses DEVELOPMENT_TEAM", results)
        require(host.get("com.apple.developer.kernel.increased-memory-limit") is True
                and live.get("com.apple.developer.kernel.increased-memory-limit") is True,
                "Host and LiveProcess request increased-memory-limit", results)
        host_keys = host.get("keychain-access-groups")
        live_keys = live.get("keychain-access-groups")
        require(isinstance(host_keys, list) and len(host_keys) == 128
                and host_keys == live_keys
                and all(item.startswith("$(AppIdentifierPrefix)com.kdt.livecontainer.shared") for item in host_keys),
                "Host and LiveProcess keychain groups are identical (128 configured groups)", results)
        generator = (ROOT / ".github/scripts/generate_widget_entitlements.py").read_text()
        require("application-identifier" in generator
                and "com.apple.developer.team-identifier" in generator
                and "com.apple.security.application-groups" in generator
                and "host_app_id[:-len(host_bundle_id)]" in generator,
                "Widget entitlement generator derives App ID prefix and inherits Host team/App Group", results)
    except Exception as exc:
        results.append("FAIL: source audit could not complete: %s" % exc)

    results.append("")
    results.append("SIGNED PROFILE STATUS: NOT VERIFIED — this job intentionally does not build or sign an IPA.")
    results.append("DEVICE RUNTIME STATUS: NOT VERIFIED.")
    REPORT.parent.mkdir(parents=True, exist_ok=True)
    REPORT.write_text("\n".join(results) + "\n")
    print("\n".join(results))
    failures = [line for line in results if line.startswith("FAIL:")]
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
