#!/usr/bin/env python3
from pathlib import Path

root = Path(__file__).resolve().parents[2]
runner = (root / "LiveProcess/StrataRAMDonorTest.m").read_text()
header = (root / "LiveProcess/StrataRAMDonorTest.h").read_text()
host = (root / "MultitaskSupport/AppSceneViewController.m").read_text()
ui = (root / "LiveContainerSwiftUI/Views/StrataMemoryCapabilities.swift").read_text()
main = (root / "LiveProcess/main.m").read_text()

checks = {
    "shared XPC protocol": "ZNRAMDonorTestHost" in header and "ping:(uint64_t)sequence" in header,
    "100 sequential XPC requests": "sequence <= 100" in runner and '"requestsAttempted": @100' in runner,
    "two-second request timeout": "2.0" in runner and "timeouts" in runner,
    "disconnect and reconnect diagnostics": "interruptionHandler" in runner and "reconnectPassed" in runner,
    "bounded 16/32/64 MB stages": "@[@16, @32, @64]" in runner,
    "real page commitment and release": "mmap(" in runner and "munmap(" in runner and "getpagesize()" in runner,
    "helper footprint and headroom": "phys_footprint" in runner and "os_proc_available_memory()" in runner,
    "JSON export": 'ram-donor-test.json' in runner and "Copy latest RAM Donor test JSON" in ui,
    "host listener endpoint handoff": "anonymousListener" in host and "znRAMDonorEndpoint" in host,
    "LiveProcess test invocation": "ZNRunRAMDonorRuntimeTest" in main,
    "jetsam caveat recorded": "NOT_VERIFIABLE_IN_PROCESS" in runner,
}
for label, passed in checks.items():
    print(("PASS" if passed else "FAIL") + ": " + label)
if not all(checks.values()):
    raise SystemExit(1)
print("PASS: RAM Donor harness source checks.")
