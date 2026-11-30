import Darwin
import Foundation
import ExtensionFoundation
import XPC

/// Opt-in diagnostic client for proving a single helper-to-host shared mapping.
/// This does not allocate guest memory and must not be called from the UI thread.
@available(iOS 26.0, *)
@MainActor
final class ZNMemoryDonorClient {
    private static let expectedSize = 128 * 1024 * 1024
    private static let expectedMarker: UInt64 = 0x5A4E4D454D4C4142

    private var monitor: AppExtensionPoint.Monitor?
    private var process: AppExtensionProcess?
    private var session: XPCSession?

    func runSharedMemoryProof() async throws -> String {
        guard session == nil, process == nil else {
            throw donorError("ZNMemoryDonorClient", 1, "A donor diagnostic session is already active.")
        }

        let monitor = try await AppExtensionPoint.Monitor(appExtensionPoint: .znMemoryHelper)
        self.monitor = monitor
        guard let identity = monitor.identities.first else {
            throw donorError("ZNMemoryDonorClient.Discovery", 2, "No enabled ZNMemoryHelper extension was discovered.")
        }

        let configuration = AppExtensionProcess.Configuration(
            appExtensionIdentity: identity,
            onInterruption: {
                NSLog("[ZN RAM Donor] Helper process was interrupted.")
            }
        )
        let process = try await AppExtensionProcess(configuration: configuration)
        self.process = process

        do {
            let session = try process.makeXPCSession()
            try session.activate()
            self.session = session

            let identify = try await send(operation: "identify")
            try throwIfHelperFailed(identify)
            guard let helperPID = identify["pid"] as Int64?,
                  helperPID > 0,
                  helperPID != Int64(getpid()) else {
                throw donorError("ZNMemoryDonorClient.Identity", 3, "Helper PID was missing or matched the host PID.")
            }

            let allocation = try await send(operation: "allocate")
            try throwIfHelperFailed(allocation)
            guard let size = allocation["size"] as Int64?, size == Int64(Self.expectedSize),
                  let sharedObject = allocation["region", as: xpc_object_t.self] else {
                throw donorError("ZNMemoryDonorClient.Allocate", 4, "Helper reply did not contain the expected 128 MiB shared-memory object.")
            }

            var hostAddress: UnsafeMutableRawPointer?
            let mappedSize = xpc_shmem_map(sharedObject, &hostAddress)
            guard mappedSize == Self.expectedSize, let address = hostAddress else {
                throw donorError("ZNMemoryDonorClient.Map", 5, "xpc_shmem_map failed or returned an unexpected mapping length.")
            }

            var didUnmap = false
            defer {
                if !didUnmap {
                    _ = munmap(address, mappedSize)
                }
            }

            let marker = address.load(as: UInt64.self)
            guard marker == Self.expectedMarker else {
                throw donorError("ZNMemoryDonorClient.Marker", 6, "Host did not observe the helper's initial marker.")
            }

            let nonce = UInt64.random(in: 1...UInt64.max)
            address.storeBytes(of: nonce, toByteOffset: MemoryLayout<UInt64>.size, as: UInt64.self)

            let verification = try await send(operation: "verify", nonce: nonce)
            try throwIfHelperFailed(verification)
            guard verification["verified"] as Bool? == true else {
                throw donorError("ZNMemoryDonorClient.Verify", 7, "Helper did not confirm the host-written nonce.")
            }

            guard munmap(address, mappedSize) == 0 else {
                didUnmap = true
                throw donorError(NSPOSIXErrorDomain, Int32(errno), "Host munmap failed.")
            }
            didUnmap = true

            let release = try await send(operation: "release")
            try throwIfHelperFailed(release)
            guard release["released"] as Bool? == true else {
                throw donorError("ZNMemoryDonorClient.Release", 8, "Helper did not confirm release.")
            }

            tearDown()
            return "PASS — helper PID \(helperPID), host PID \(getpid()), mapped \(mappedSize) bytes, marker matched, host nonce verified by helper, both mappings released."
        } catch {
            // Best-effort cleanup. The helper also releases its mapping when its peer
            // is destroyed, but explicit release is preferred whenever transport survives.
            if session != nil {
                _ = try? await send(operation: "release")
            }
            tearDown()
            throw error
        }
    }

    func tearDown() {
        session = nil
        process?.invalidate()
        process = nil
        monitor = nil
    }

    private func send(operation: String, nonce: UInt64? = nil) async throws -> XPCDictionary {
        guard let session else {
            throw donorError("ZNMemoryDonorClient.Session", 9, "XPC session is not active.")
        }
        var request = XPCDictionary()
        request["operation"] = operation
        if let nonce {
            request["nonce"] = nonce
        }

        // XPCSession.sendSync may block indefinitely. Keep it on a utility queue,
        // never on the main actor or the session's target queue.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                do {
                    let reply = try session.sendSync(message: request)
                    continuation.resume(returning: reply)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func throwIfHelperFailed(_ reply: XPCDictionary) throws {
        guard let message = reply["error", as: String.self] else { return }
        let domain = reply["errorDomain", as: String.self] ?? "ZNMemoryHelper"
        let code = reply["errorCode"] as Int64? ?? -1
        let stage = reply["helperStage", as: String.self] ?? "unknown helper stage"
        throw NSError(domain: domain, code: Int(code), userInfo: [
            NSLocalizedDescriptionKey: message,
            "helperStage": stage
        ])
    }

    private func donorError(_ domain: String, _ code: Int32, _ message: String) -> NSError {
        NSError(domain: domain, code: Int(code), userInfo: [NSLocalizedDescriptionKey: message])
    }
}
