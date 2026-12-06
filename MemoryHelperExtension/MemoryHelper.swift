import Darwin
import Foundation
import ExtensionFoundation
import Synchronization
import XPC

@available(iOS 26.0, *)
@main
struct ZNMemoryHelperExtension: AppExtension {
    @AppExtensionPoint.Bind
    var boundExtensionPoint: AppExtensionPoint {
        // Release host identifier is intentionally aligned with the existing
        // LiveContainer release bundle identifier. Debug binding is not enabled
        // until its signing-derived host identifier can be generated safely.
        AppExtensionPoint.Identifier(host: "com.kdt.livecontainer", name: "ZNMemoryHelper")
    }

    var configuration: some AppExtensionConfiguration {
        ConnectionHandler(onSessionRequest: { request in
            request.accept { _ in ZNMemoryPeer() }
        })
    }
}

@available(iOS 26.0, *)
private final class ZNMemoryPeer: XPCPeerHandler {
    private static let regionSize = 128 * 1024 * 1024
    private static let initialMarker: UInt64 = 0x5A4E4D454D4C4142
    private let mapping = Mutex<UnsafeMutableRawPointer?>(nil)

    deinit { _ = releaseMapping() }

    func handleIncomingRequest(_ message: XPCDictionary) -> XPCDictionary? {
        var reply = XPCDictionary()
        do {
            switch message["operation", as: String.self] {
            case "identify":
                reply["pid"] = Int64(getpid())
                reply["helperStage"] = "identify"
            case "allocate":
                let region = try allocateRegion()
                reply["region"] = region
                reply["size"] = Int64(Self.regionSize)
                reply["marker"] = Self.initialMarker
                reply["helperStage"] = "shared region exported"
            case "verify":
                let expected = message["nonce", as: UInt64.self]
                guard let expected else {
                    throw failure("ZNMemoryHelper.Request", 2, "verify request is missing nonce")
                }
                let observed = mapping.withLock { pointer -> UInt64? in
                    guard let pointer else { return nil }
                    return pointer.load(fromByteOffset: MemoryLayout<UInt64>.size, as: UInt64.self)
                }
                guard observed == expected else {
                    throw failure("ZNMemoryHelper.Verify", 3, "host nonce mismatch; observed \(String(describing: observed))")
                }
                reply["verified"] = true
                reply["nonce"] = expected
                reply["helperStage"] = "bidirectional shared mapping verified"
            case "release":
                let result = releaseMapping()
                guard result == 0 else {
                    throw failure(NSPOSIXErrorDomain, Int32(result), "munmap failed")
                }
                reply["released"] = true
                reply["helperStage"] = "mapping released"
            default:
                throw failure("ZNMemoryHelper.Request", 1, "unsupported operation")
            }
        } catch {
            let e = error as NSError
            reply["error"] = e.localizedDescription
            reply["errorDomain"] = e.domain
            reply["errorCode"] = Int64(e.code)
            reply["helperStage"] = e.userInfo["helperStage"] as? String ?? "request failed"
        }
        return reply
    }

    private func allocateRegion() throws -> xpc_object_t {
        try mapping.withLock { current in
            guard current == nil else {
                throw failure("ZNMemoryHelper", 1, "a shared-memory allocation is already active")
            }

            // mkstemp is available to Swift on iOS, unlike the variadic
            // shm_open declaration. Unlink immediately: the open descriptor
            // keeps the backing file alive for the shared mapping.
            // App extensions cannot write to the global /tmp directory.
            // Use this helper process's sandboxed temporary directory instead.
            let temporaryPath = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("zn-memory-lab-XXXXXX")
                .path
            var template = Array(temporaryPath.utf8CString)
            let fd = template.withUnsafeMutableBufferPointer { buffer -> Int32 in
                guard let baseAddress = buffer.baseAddress else { return -1 }
                return mkstemp(baseAddress)
            }
            guard fd >= 0 else { throw posixFailure("mkstemp") }
            _ = template.withUnsafeBufferPointer { buffer in
                buffer.baseAddress.map { unlink($0) }
            }
            defer { _ = close(fd) }

            guard ftruncate(fd, off_t(Self.regionSize)) == 0 else { throw posixFailure("ftruncate") }
            let raw = mmap(nil, Self.regionSize, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0)
            guard let pointer = raw, pointer != MAP_FAILED else { throw posixFailure("mmap(MAP_SHARED)") }

            var retained = false
            defer { if !retained { _ = munmap(pointer, Self.regionSize) } }
            pointer.initializeMemory(as: UInt8.self, repeating: 0, count: Self.regionSize)
            pointer.storeBytes(of: Self.initialMarker, as: UInt64.self)

            guard let shared = zn_create_shared_memory(pointer, Self.regionSize) else {
                throw failure("ZNMemoryHelper", 4, "xpc_shmem_create returned nil")
            }
            current = pointer
            retained = true
            return shared
        }
    }

    private func releaseMapping() -> Int32 {
        mapping.withLock { current in
            guard let pointer = current else { return 0 }
            guard munmap(pointer, Self.regionSize) == 0 else { return errno == 0 ? EIO : errno }
            current = nil
            return 0
        }
    }

    private func posixFailure(_ operation: String) -> NSError {
        let code = errno
        return failure(NSPOSIXErrorDomain, code, "\(operation): \(String(cString: strerror(code)))")
    }

    private func failure(_ domain: String, _ code: Int32, _ message: String) -> NSError {
        NSError(domain: domain, code: Int(code), userInfo: [
            NSLocalizedDescriptionKey: message,
            "helperStage": message
        ])
    }
}
