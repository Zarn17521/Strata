import Darwin
import Foundation
import ExtensionFoundation
import SwiftUI
import UIKit
import XPC

@available(iOS 26.0, *)
extension AppExtensionPoint {
    @Definition
    static var znMemoryHelper: AppExtensionPoint {
        Name("ZNMemoryHelper")
        EnhancedSecurity()
    }
}

/// On-device diagnostic only. This is a temporary 128 MiB IPC mapping,
/// not guest heap memory and not additional physical RAM.
@available(iOS 26.0, *)
struct ZNMemoryLabView: View {
    @State private var isRunning = false
    @State private var status = "Not tested"
    @State private var details = "Run the diagnostic to check helper discovery, XPC, shared mapping, bidirectional verification and cleanup."
    @State private var passed = false

    private var hostBundleID: String {
        Bundle.main.bundleIdentifier ?? "Unknown"
    }

    var body: some View {
        Form {
            Section("Host identity") {
                LabeledContent("Host Bundle ID", value: hostBundleID)
                    .textSelection(.enabled)
                LabeledContent("Helper Extension", value: "ZNMemoryHelper")
                LabeledContent("Diagnostic region", value: "128 MiB (temporary)")
            }

            Section("Diagnostic") {
                HStack {
                    Text("Status")
                    Spacer()
                    Text(status)
                        .foregroundStyle(passed ? .green : .secondary)
                        .multilineTextAlignment(.trailing)
                }

                Button {
                    Task { await runDiagnostic() }
                } label: {
                    HStack {
                        if isRunning { ProgressView().padding(.trailing, 4) }
                        Text(isRunning ? "Running diagnostic…" : "Run Full Diagnostic")
                    }
                }
                .disabled(isRunning)
            }

            Section("Result / Error details") {
                Text(details)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                Button("Copy Result") {
                    UIPasteboard.general.string = "ZN Memory Lab\nHost: \(hostBundleID)\nStatus: \(status)\n\(details)"
                }
            }

            Section {
                Text("This test proves only helper discovery and a temporary shared-memory IPC mapping. It does not donate RAM to NxNative, increase physical RAM, or connect guest allocators.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Important")
            }
        }
        .navigationTitle("ZN Memory Lab")
        .navigationBarTitleDisplayMode(.inline)
    }

    @MainActor
    private func runDiagnostic() async {
        guard !isRunning else { return }
        isRunning = true
        passed = false
        status = "Running"
        details = "Discovering ZNMemoryHelper…"
        defer { isRunning = false }

        let client = ZNMemoryLabClient()
        do {
            let result = try await client.runSharedMemoryProof()
            status = "PASS"
            passed = true
            details = result
        } catch {
            let nsError = error as NSError
            status = "FAIL"
            details = "Stage: \(client.currentStage)"
                + "\n\(nsError.localizedDescription)"
                + "\nDomain: \(nsError.domain)"
                + "\nCode: \(nsError.code)"
                + "\nUnderlying: \(String(describing: nsError.userInfo[NSUnderlyingErrorKey]))"
                + "\nFailure reason: \(nsError.localizedFailureReason ?? "none")"
                + "\nRecovery: \(nsError.localizedRecoverySuggestion ?? "none")"
        }
    }
}

@available(iOS 26.0, *)
@MainActor
private final class ZNMemoryLabClient {
    private static let expectedSize = 128 * 1024 * 1024
    private static let expectedMarker: UInt64 = 0x5A4E4D454D4C4142

    private var monitor: AppExtensionPoint.Monitor?
    private var process: AppExtensionProcess?
    private var session: XPCSession?
    private(set) var currentStage = "Starting diagnostic"

    func runSharedMemoryProof() async throws -> String {
        guard session == nil, process == nil else {
            throw donorError("ZNMemoryLab", 1, "A diagnostic session is already active.")
        }

        currentStage = "ExtensionKit discovery"
        let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: .znMemoryHelper)
        self.monitor = monitor
        guard let identity = monitor.identities.first else {
            throw donorError("ZNMemoryLab.Discovery", 2, "No enabled ZNMemoryHelper extension was discovered.")
        }

        currentStage = "Helper process launch"
        let process = try await AppExtensionProcess(configuration: .init(
            appExtensionIdentity: identity,
            onInterruption: {
                NSLog("[ZN Memory Lab][Host] Helper process interruption callback fired.")
            }
        ))
        self.process = process

        do {
            currentStage = "Create XPC session"
            let session = try process.makeXPCSession()
            currentStage = "Activate XPC session"
            try session.activate()
            self.session = session

            currentStage = "XPC identify request"
            let identify = try await send(operation: "identify")
            try throwIfHelperFailed(identify)
            guard let helperPID = identify["pid"] as Int64?,
                  helperPID > 0,
                  helperPID != Int64(getpid()) else {
                throw donorError("ZNMemoryLab.Identity", 3, "Helper PID was missing or matched the host PID.")
            }

            currentStage = "Helper 128 MiB anonymous mmap probe"
            let mmapProbe = try await send(operation: "mmapProbe")
            try throwIfHelperFailed(mmapProbe)
            guard mmapProbe["probePassed"] as Bool? == true else {
                throw donorError("ZNMemoryLab.MmapProbe", 10, "Helper did not confirm the anonymous mmap probe.")
            }

            currentStage = "Helper xpc_shmem_create probe"
            let shmemProbe = try await send(operation: "shmemProbe")
            try throwIfHelperFailed(shmemProbe)
            guard shmemProbe["probePassed"] as Bool? == true else {
                throw donorError("ZNMemoryLab.ShmemProbe", 11, "Helper did not confirm xpc_shmem_create.")
            }

            currentStage = "Release xpc_shmem_create probe mapping"
            let probeRelease = try await send(operation: "release")
            try throwIfHelperFailed(probeRelease)
            guard probeRelease["released"] as Bool? == true else {
                throw donorError("ZNMemoryLab.ShmemProbe", 12, "Helper did not release the probe mapping.")
            }

            currentStage = "XPC allocate request / shared-memory object reply"
            let allocation = try await send(operation: "allocate")
            try throwIfHelperFailed(allocation)
            guard let size = allocation["size"] as Int64?, size == Int64(Self.expectedSize),
                  let sharedObject = allocation["region", as: xpc_object_t.self] else {
                throw donorError("ZNMemoryLab.Allocate", 4, "Helper did not return the expected 128 MiB shared-memory object.")
            }

            currentStage = "Host xpc_shmem_map"
            var hostAddress: UnsafeMutableRawPointer?
            let mappedSize = xpc_shmem_map(sharedObject, &hostAddress)
            guard mappedSize == Self.expectedSize, let address = hostAddress else {
                throw donorError("ZNMemoryLab.Map", 5, "xpc_shmem_map failed or returned an unexpected mapping length.")
            }

            var didUnmap = false
            defer {
                if !didUnmap { _ = munmap(address, mappedSize) }
            }

            guard address.load(as: UInt64.self) == Self.expectedMarker else {
                throw donorError("ZNMemoryLab.Marker", 6, "The helper's initial marker did not match.")
            }

            let nonce = UInt64.random(in: 1...UInt64.max)
            address.storeBytes(of: nonce, toByteOffset: MemoryLayout<UInt64>.size, as: UInt64.self)

            currentStage = "Bidirectional nonce verification"
            let verification = try await send(operation: "verify", nonce: nonce)
            try throwIfHelperFailed(verification)
            guard verification["verified"] as Bool? == true else {
                throw donorError("ZNMemoryLab.Verify", 7, "The helper did not verify the host-written nonce.")
            }

            currentStage = "Host mapping cleanup"
            guard munmap(address, mappedSize) == 0 else {
                didUnmap = true
                throw donorError(NSPOSIXErrorDomain, Int32(errno), "Host munmap failed.")
            }
            didUnmap = true

            currentStage = "Helper mapping release"
            let release = try await send(operation: "release")
            try throwIfHelperFailed(release)
            guard release["released"] as Bool? == true else {
                throw donorError("ZNMemoryLab.Release", 8, "The helper did not confirm mapping release.")
            }

            tearDown()
            return "PASS — helper PID: \(helperPID); host PID: \(getpid()); mapped: \(mappedSize) bytes; marker matched; host nonce verified by helper; both mappings released."
        } catch {
            if session != nil { _ = try? await send(operation: "release") }
            tearDown()
            throw error
        }
    }

    private func send(operation: String, nonce: UInt64? = nil) async throws -> XPCDictionary {
        guard let session else {
            throw donorError("ZNMemoryLab.Session", 9, "XPC session is not active.")
        }
        var request = XPCDictionary()
        request["operation"] = operation
        if let nonce { request["nonce"] = nonce }

        NSLog("[ZN Memory Lab][Host] sendSync begin operation=%@", operation)
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let reply = try session.sendSync(message: request)
                    NSLog("[ZN Memory Lab][Host] sendSync reply received operation=%@ reply=%@", operation, String(describing: reply))
                    continuation.resume(returning: reply)
                } catch {
                    let e = error as NSError
                    NSLog("[ZN Memory Lab][Host] sendSync failed operation=%@ domain=%@ code=%ld description=%@", operation, e.domain, e.code, e.localizedDescription)
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func throwIfHelperFailed(_ reply: XPCDictionary) throws {
        NSLog("[ZN Memory Lab][Host] processing helper reply helperStage=%@", reply["helperStage", as: String.self] ?? "<missing>")
        guard let message = reply["error", as: String.self] else { return }
        throw NSError(
            domain: reply["errorDomain", as: String.self] ?? "ZNMemoryHelper",
            code: Int(reply["errorCode"] as Int64? ?? -1),
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    private func tearDown() {
        // XPCSession is stateful: cancel it explicitly before releasing the
        // final Swift reference so libxpc never disposes an active session.
        if let activeSession = session {
            activeSession.cancel(reason: "ZN Memory Lab diagnostic teardown")
        }
        session = nil

        // Invalidate the helper process only after the XPC session is canceled.
        process?.invalidate()
        process = nil
        monitor = nil
    }

    private func donorError(_ domain: String, _ code: Int32, _ message: String) -> NSError {
        NSError(domain: domain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: message])
    }
}
