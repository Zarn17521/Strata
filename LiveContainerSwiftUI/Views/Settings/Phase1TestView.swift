import SwiftUI
import UIKit

private struct Phase1Check: Identifiable {
    let id: String
    let title: String
    let status: String
    let detail: String
    let evidence: [String: Any]
}

struct Phase1TestView: View {
    @AppStorage("ZN_RAM_DONOR_TEST_ARMED", store: LCUtils.appGroupUserDefault)
    private var runtimeTestArmed = false
    @State private var checks: [Phase1Check] = []
    @State private var reportText = ""
    @State private var lastRun = "No Phase 1 audit has been run."
    @State private var isRunning = false
    @AppStorage("ZN_PHASE1_ARMED_AT", store: LCUtils.appGroupUserDefault) private var phase1ArmedAt: Double = 0

    private let oneGiB: UInt64 = 1_073_741_824

    var body: some View {
        Form {
            Section {
                Button {
                    runAllTests()
                } label: {
                    Label(isRunning ? "Checking Phase 1…" : (phase1ArmedAt > 0 ? "Collect Phase 1 Logs" : "Run Phase 1 Test"), systemImage: "play.circle.fill")
                }
                .disabled(isRunning)

                Button {
                    guard !reportText.isEmpty else { return }
                    UIPasteboard.general.string = reportText
                    lastRun = "Complete Phase 1 report copied to clipboard."
                } label: {
                    Label("Copy All Phase 1 Logs", systemImage: "doc.on.doc")
                }
                .disabled(reportText.isEmpty)

                Text(lastRun)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } header: {
                Text("Phase 1 Test")
            } footer: {
                Text("First tap arms the bounded XPC/shared-memory runtime test. Launch BOTW once, return here, then tap again to collect its fresh logs. 1 GiB physical-memory and Jetsam stress tests are never started automatically.")
            }

            Section("Eight Test Results") {
                if checks.isEmpty {
                    Text("Tap Run All Tests to collect the current evidence.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(checks) { check in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(check.title).font(.body.weight(.medium))
                                Spacer()
                                Text(check.status)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(color(for: check.status))
                            }
                            Text(check.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        .padding(.vertical, 3)
                    }
                }
            }

            Section("Runtime Test Instructions") {
                Label(runtimeTestArmed ? "XPC test is armed" : "XPC test is not armed",
                      systemImage: runtimeTestArmed ? "timer" : "info.circle")
                Text("Run Phase 1 Test → launch BOTW once → return here → Collect Phase 1 Logs. The report is accepted only when its finishedAt timestamp is newer than the arm time.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("1 GiB Physical RAM and Jetsam require dedicated device-side evidence. If those logs are absent, their result remains NOT VERIFIED.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Phase 1 Test")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func color(for status: String) -> Color {
        switch status {
        case "PASS": return .green
        case "FAIL": return .red
        case "BLOCKED": return .orange
        default: return .secondary
        }
    }

    private func runAllTests() {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        let fm = FileManager.default
        guard let groupID = LCSharedUtils.appGroupID(),
              let root = fm.containerURL(forSecurityApplicationGroupIdentifier: groupID) else {
            checks = makeUnavailableChecks(reason: "App Group container unavailable.")
            reportText = makeReport(appGroupAvailable: false, files: [:], results: checks)
            lastRun = "App Group unavailable. No test evidence could be collected."
            return
        }

        let directory = root.appendingPathComponent("Library/StrataDiagnostics", isDirectory: true)
        let names = [
            "donor-provider-status.json",
            "donor-bootstrap-status.json",
            "donor-runtime-status.json",
            "ram-donor-test.json",
            "donor-heap-allocation.json",
            "phase1-allocation-telemetry.json",
            "phase1-physical-ram.json",
            "phase1-jetsam.json"
        ]
        var files: [String: [String: Any]] = [:]
        var textLogs: [String: String] = [:]
        for name in names {
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url),
                  data.count <= 512 * 1024,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            files[name] = object
        }
        // NxNative publishes its bounded Donor pool counters outside the
        // diagnostics directory. Read both telemetry contracts so Phase 1
        // does not silently fall back to the Host's map-only status.
        let donorPoolTelemetryURL = root
            .appendingPathComponent("Library/StrataDonor", isDirectory: true)
            .appendingPathComponent("telemetry.json")
        if let data = try? Data(contentsOf: donorPoolTelemetryURL),
           data.count <= 512 * 1024,
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            files["donor-pool-telemetry.json"] = object
        }
        if let enumerator = fm.enumerator(at: directory,
                                          includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
                                          options: [.skipsHiddenFiles]) {
            var scanned = 0
            for case let url as URL in enumerator {
                guard scanned < 80 else { break }
                guard ["log", "txt"].contains(url.pathExtension.lowercased()) else { continue }
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                guard values?.isRegularFile == true, (values?.fileSize ?? 0) <= 512 * 1024,
                      let content = try? String(contentsOf: url, encoding: .utf8) else { continue }
                let relative = String(url.path.dropFirst(directory.path.count + 1))
                textLogs[relative] = content
                scanned += 1
            }
        }

        let provider = files["donor-provider-status.json"] ?? [:]
        let runtime = files["donor-runtime-status.json"] ?? [:]
        let transport = files["ram-donor-test.json"] ?? [:]
        var allocation = files["donor-pool-telemetry.json"] ?? [:]
        allocation.merge(files["donor-heap-allocation.json"] ?? [:]) { _, newer in newer }
        allocation.merge(files["phase1-allocation-telemetry.json"] ?? [:]) { _, newer in newer }
        if allocation.isEmpty { allocation = runtime }
        let physical = files["phase1-physical-ram.json"] ?? [:]
        let jetsam = files["phase1-jetsam.json"] ?? [:]

        let xpc = transport["xpc"] as? [String: Any] ?? [:]
        let attempted = (xpc["requestsAttempted"] as? NSNumber)?.intValue ?? 0
        let passed = (xpc["requestsPassed"] as? NSNumber)?.intValue ?? -1
        let errors = (xpc["responseOrDisconnectErrors"] as? NSNumber)?.intValue ?? -1
        let timeouts = (xpc["timeouts"] as? NSNumber)?.intValue ?? -1
        let xpcOK = xpc["initialConnectionAvailable"] as? Bool == true &&
            attempted > 0 && attempted == passed && errors == 0 && timeouts == 0
        let separate = transport["crossProcessVerified"] as? Bool == true &&
            transport["executionMode"] as? String == "separateProcess"
        let lifecycle = transport["lifecycle"] as? [String: Any] ?? [:]
        let lifecycleOK = lifecycle["lifecycleChecksPassed"] as? Bool == true
        let backingBytes = (runtime["guestHeapBackingBytes"] as? NSNumber)?.uint64Value ?? 0
        let backingMapAcknowledged = runtime["guestHeapBackingMapAcknowledged"] as? Bool == true
        let backingClaimedBytes = (runtime["guestHeapBackingClaimedBytes"] as? NSNumber)?.uint64Value ?? 0
        let allocatorHooksReady = allocation["allocatorHooksReady"] as? Bool == true
        let telemetryBackingBytes = (allocation["donorRegionBytes"] as? NSNumber)?.uint64Value ?? 0
        let guestHeapTelemetryAttached = allocation["donorHeapAttached"] as? Bool == true &&
            allocatorHooksReady && telemetryBackingBytes > 0 &&
            (backingClaimedBytes == 0 || telemetryBackingBytes == backingClaimedBytes)
        let backingOK = (runtime["guestHeapBackingAttached"] as? Bool == true && backingBytes > 0) ||
            guestHeapTelemetryAttached
        let verifiedBackingBytes = backingOK
            ? max(backingBytes, (allocation["donorRegionBytes"] as? NSNumber)?.uint64Value ?? 0)
            : 0
        let allocated = (allocation["donorAllocatedBytes"] as? NSNumber)?.uint64Value
            ?? (allocation["guestAllocatedBytes"] as? NSNumber)?.uint64Value
            ?? (allocation["allocatedBytes"] as? NSNumber)?.uint64Value ?? 0
        let explicitTelemetryAvailable = allocation["guestAllocationTelemetryAvailable"] as? Bool == true
            || allocation["allocationTelemetryAvailable"] as? Bool == true
        let poolTelemetryAvailable = allocation["connected"] as? Bool == true &&
            allocation["ready"] as? Bool == true &&
            ((allocation["regionBytes"] as? NSNumber)?.uint64Value ?? 0) > 0
        let telemetryAvailable = explicitTelemetryAvailable || poolTelemetryAvailable ||
            (guestHeapTelemetryAttached && allocatorHooksReady)
        let allocationOK = telemetryAvailable && allocated > 0
        let poolCounterKeys = ["activeAllocations", "allocHits", "allocMisses", "fallbackCount", "highWaterBytes"]
        let heapCounterKeys = ["donorAllocationCount", "donorFreeCount", "allocationEventsOutsideDonorRegion", "invalidFreeEvents"]
        let telemetryCountersPresent = poolCounterKeys.allSatisfy { allocation[$0] != nil } ||
            heapCounterKeys.allSatisfy { allocation[$0] != nil }
        let physicalBytes = (physical["physicalPagesTouchedBytes"] as? NSNumber)?.uint64Value ?? 0
        let physicalOK = physical["verified"] as? Bool == true && physicalBytes >= oneGiB
        let jetsamOK = jetsam["verified"] as? Bool == true &&
            jetsam["terminationObserved"] as? Bool == false &&
            (jetsam["evidenceSource"] as? String)?.isEmpty == false

        checks = [
            item("xpc", "XPC Communication", xpcOK, "Connection \(xpcOK ? "and" : "or") request evidence: \(passed)/\(attempted) passed; errors \(errors), timeouts \(timeouts).", transport),
            item("cross-process", "Cross-process Shared Memory", separate, "Mode: \(transport["executionMode"] as? String ?? "UNKNOWN"); crossProcessVerified: \(String(describing: transport["crossProcessVerified"] ?? "missing")).", transport),
            item("read-write", "Read / Write + Lifecycle", lifecycleOK, "runtimeChecksPassed: \(String(describing: transport["runtimeChecksPassed"] ?? "missing")).", transport),
            item("heap", "Guest Heap Backing Verification", backingOK, "Map ACK: \(backingMapAcknowledged); claimed: \(backingClaimedBytes) bytes; Guest allocator evidence: \(guestHeapTelemetryAttached); verified backing: \(verifiedBackingBytes) bytes.", runtime.merging(allocation) { _, newer in newer }),
            item("allocation", "Actual Donor Allocation", allocationOK, "Telemetry available: \(telemetryAvailable); donor allocated: \(allocated) bytes.", allocation),
            item("telemetry", "Allocation Telemetry", telemetryCountersPresent && telemetryAvailable, "Counters present: \(telemetryCountersPresent); telemetry available: \(telemetryAvailable).", allocation),
            item("physical", "1GB Physical RAM Usage", physicalOK, "Verified: \(physical["verified"] as? Bool ?? false); physically touched: \(physicalBytes) bytes. Requires dedicated page-touch evidence.", physical),
            item("jetsam", "Jetsam Survival", jetsamOK, "Verified: \(jetsam["verified"] as? Bool ?? false); termination observed: \(String(describing: jetsam["terminationObserved"] ?? "missing")). Requires OS/device diagnostic evidence.", jetsam)
        ]

        let reportFinishedAt = (transport["finishedAt"] as? NSNumber)?.doubleValue ?? 0
        let freshRuntimeReport = phase1ArmedAt > 0 && reportFinishedAt > phase1ArmedAt
        if phase1ArmedAt == 0 {
            phase1ArmedAt = Date().timeIntervalSince1970
            runtimeTestArmed = true
            checks = []
            reportText = ""
            lastRun = "Phase 1 armed. Launch BOTW once, then return and tap Collect Phase 1 Logs."
            return
        }
        if !freshRuntimeReport {
            runtimeTestArmed = true
            checks = []
            reportText = ""
            lastRun = "Waiting for a fresh BOTW runtime report. Launch BOTW once, then return here."
            return
        }
        runtimeTestArmed = false
        phase1ArmedAt = 0
        reportText = makeReport(appGroupAvailable: true, files: files, results: checks, logs: textLogs)
        let passCount = checks.filter { $0.status == "PASS" }.count
        lastRun = "Collected \(checks.count) checks: \(passCount) PASS. Fresh BOTW report accepted."
    }

    private func item(_ id: String, _ title: String, _ passed: Bool, _ detail: String,
                      _ evidence: [String: Any]) -> Phase1Check {
        let status: String
        if passed { status = "PASS" }
        else if evidence.isEmpty { status = "NOT VERIFIED" }
        else { status = "NOT VERIFIED" }
        return Phase1Check(id: id, title: title, status: status,
                           detail: detail, evidence: evidence)
    }

    private func makeUnavailableChecks(reason: String) -> [Phase1Check] {
        [
            "XPC Communication", "Cross-process Shared Memory", "Read / Write + Lifecycle",
            "Guest Heap Backing Attach", "Actual Donor Allocation", "Allocation Telemetry",
            "1GB Physical RAM Usage", "Jetsam Survival"
        ].enumerated().map { index, title in
            Phase1Check(id: "unavailable-\(index)", title: title, status: "BLOCKED",
                        detail: reason, evidence: [:])
        }
    }

    private func makeReport(appGroupAvailable: Bool, files: [String: [String: Any]],
                            results: [Phase1Check], logs: [String: String] = [:]) -> String {
        let resultObjects: [[String: Any]] = results.map {
            ["id": $0.id, "test": $0.title, "status": $0.status,
             "detail": $0.detail, "evidence": $0.evidence]
        }
        let report: [String: Any] = [
            "schemaVersion": 1,
            "testName": "Project Zn X Astra 6.3 - Phase 1 Test",
            "generatedAt": ISO8601DateFormatter().string(from: Date()),
            "device": ["model": UIDevice.current.model,
                       "systemVersion": UIDevice.current.systemVersion,
                       "physicalMemoryBytes": ProcessInfo.processInfo.physicalMemory],
            "appGroupAvailable": appGroupAvailable,
            "results": resultObjects,
            "diagnosticFiles": files,
            "textLogs": logs
        ]
        guard JSONSerialization.isValidJSONObject(report),
              let data = try? JSONSerialization.data(withJSONObject: report,
                                                    options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{\"error\":\"Could not encode Phase 1 report.\"}"
        }
        return text
    }
}
