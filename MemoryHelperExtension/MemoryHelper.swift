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
        let operation = message["operation", as: String.self] ?? "<missing>"
        NSLog("[ZNMemoryHelper] request received operation=%@", operation)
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
                NSLog("[ZNMemoryHelper] allocate reply packed: shared region exported size=%ld", Self.regionSize)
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
            NSLog("[ZNMemoryHelper] request failed operation=%@ domain=%@ code=%ld description=%@", operation, e.domain, e.code, e.localizedDescription)
            reply["error"] = e.localizedDescription
            reply["errorDomain"] = e.domain
            reply["errorCode"] = Int64(e.code)
            reply["helperStage"] = e.userInfo["helperStage"] as? String ?? "request failed"
        }
        NSLog("[ZNMemoryHelper] reply ready operation=%@ keys=%@", operation, String(describing: reply))
        return reply
    }

    private func allocateRegion() throws -> xpc_object_t {
        try mapping.withLock { current in
            guard current == nil else {
                throw failure("ZNMemoryHelper", 1, "a shared-memory allocation is already active")
            }

            // Avoid filesystem-backed temporary files: ExtensionKit helper
            // processes may not have a writable temporary-file location.
            // xpc_shmem_create exports this page-aligned anonymous VM region.
            let pageSize = getpagesize()
            errno = 0
            NSLog("[ZNMemoryHelper] mmap begin size=%ld pageSize=%d", Self.regionSize, pageSize)
            let raw = mmap(
                nil,
                Self.regionSize,
                PROT_READ | PROT_WRITE,
                MAP_SHARED | MAP_ANON,
                -1,
                0
            )
            let mmapErrno = errno
            guard let pointer = raw, pointer != MAP_FAILED else {
                NSLog("[ZNMemoryHelper] mmap failed errno=%d", mmapErrno)
                throw posixFailure("mmap(MAP_SHARED | MAP_ANON)")
            }

            let address = UInt(bitPattern: pointer)
            let alignmentRemainder = pageSize > 0 ? address % UInt(pageSize) : UInt.max
            let sizeRemainder = pageSize > 0 ? Self.regionSize % Int(pageSize) : -1
            NSLog("[ZNMemoryHelper] mmap success pointer=%p size=%ld pageSize=%d addressModuloPage=%llu sizeModuloPage=%d errnoAfterMmap=%d", pointer, Self.regionSize, pageSize, alignmentRemainder, sizeRemainder, mmapErrno)
            guard pageSize > 0, alignmentRemainder == 0, sizeRemainder == 0 else {
                throw failure("ZNMemoryHelper", 5, "mmap region is not page aligned or size is not a page multiple")
            }

            var retained = false
            defer { if !retained { _ = munmap(pointer, Self.regionSize) } }
            pointer.initializeMemory(as: UInt8.self, repeating: 0, count: Self.regionSize)
            pointer.storeBytes(of: Self.initialMarker, as: UInt64.self)

            errno = 0
            NSLog("[ZNMemoryHelper] zn_create_shared_memory begin pointer=%p size=%ld", pointer, Self.regionSize)
            let shared = zn_create_shared_memory(pointer, Self.regionSize)
            let shmemErrno = errno
            guard let shared else {
                NSLog("[ZNMemoryHelper] zn_create_shared_memory returned nil errno=%d", shmemErrno)
                throw failure("ZNMemoryHelper", 4, "xpc_shmem_create returned nil (errno snapshot: \(shmemErrno))")
            }
            NSLog("[ZNMemoryHelper] zn_create_shared_memory success errnoSnapshot=%d", shmemErrno)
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
