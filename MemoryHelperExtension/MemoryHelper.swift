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
    private static let regionSize = 16 * 1024 * 1024
    private static let initialMarker: UInt64 = 0x5A4E4D454D4C4142
    private let mapping = Mutex<(pointer: UnsafeMutableRawPointer, size: Int)?>(nil)

    deinit { _ = releaseMapping() }

    func handleIncomingRequest(_ message: XPCDictionary) -> XPCDictionary? {
        var reply = XPCDictionary()
        let operation = message["operation", as: String.self] ?? "<missing>"
        print("[ZNMemoryHelper] request received operation=\(operation)")
        do {
            switch message["operation", as: String.self] {
            case "identify":
                reply["pid"] = Int64(getpid())
                reply["helperStage"] = "identify"
            case "mmapProbe":
                try probeAnonymousMapping()
                reply["probePassed"] = true
                reply["helperStage"] = "16 MiB anonymous mmap probe passed"
            case "shmemProbe":
                let region = try allocateRegion(Self.regionSize)
                _ = region
                reply["probePassed"] = true
                reply["helperStage"] = "xpc_shmem_create succeeded; shared object not sent to host"
            case "allocate":
                let requestedSize = Int(message["size"] as Int64? ?? Int64(Self.regionSize))
                let region = try allocateRegion(requestedSize)
                reply["region"] = region
                reply["size"] = Int64(requestedSize)
                reply["marker"] = Self.initialMarker
                reply["helperStage"] = "shared region exported"
                print("[ZNMemoryHelper] allocate reply packed: shared region exported size=\(requestedSize)")
            case "verify":
                let expected = message["nonce", as: UInt64.self]
                guard let expected else {
                    throw failure("ZNMemoryHelper.Request", 2, "verify request is missing nonce")
                }
                let observed = mapping.withLock { current -> UInt64? in
                    guard let current else { return nil }
                    return current.pointer.load(fromByteOffset: MemoryLayout<UInt64>.size, as: UInt64.self)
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
            print("[ZNMemoryHelper] request failed operation=\(operation) domain=\(e.domain) code=\(e.code) description=\(e.localizedDescription)")
            reply["error"] = e.localizedDescription
            reply["errorDomain"] = e.domain
            reply["errorCode"] = Int64(e.code)
            reply["helperStage"] = e.userInfo["helperStage"] as? String ?? "request failed"
        }
        print("[ZNMemoryHelper] reply ready operation=\(operation) keys=\(String(describing: reply))")
        return reply
    }

    private func probeAnonymousMapping() throws {
        let pageSize = getpagesize()
        errno = 0
        print("[ZNMemoryHelper] mmapProbe begin size=\(Self.regionSize) pageSize=\(pageSize)")
        let raw = mmap(nil, Self.regionSize, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0)
        let mmapErrno = errno
        guard let pointer = raw, pointer != MAP_FAILED else {
            print("[ZNMemoryHelper] mmapProbe failed errno=\(mmapErrno)")
            throw posixFailure("mmapProbe(MAP_SHARED | MAP_ANON)")
        }
        defer {
            let result = munmap(pointer, Self.regionSize)
            print("[ZNMemoryHelper] mmapProbe munmap result=\(result) errno=\(errno)")
        }
        guard pageSize > 0, UInt(bitPattern: pointer) % UInt(pageSize) == 0,
              Self.regionSize % Int(pageSize) == 0 else {
            throw failure("ZNMemoryHelper", 6, "mmapProbe returned an invalid page alignment or size")
        }
        pointer.storeBytes(of: Self.initialMarker, as: UInt64.self)
        pointer.storeBytes(of: UInt8(0x5A), toByteOffset: Self.regionSize - 1, as: UInt8.self)
        print("[ZNMemoryHelper] mmapProbe success pointer=\(pointer) size=\(Self.regionSize) pageSize=\(pageSize) errno=\(mmapErrno)")
    }

    private func allocateRegion(_ requestedSize: Int) throws -> xpc_object_t {
        guard requestedSize >= 4 * 1024 * 1024, requestedSize <= 1024 * 1024 * 1024,
              requestedSize.isMultiple(of: 4096) else {
            throw failure("ZNMemoryHelper.Request", 7, "requested shared-memory size is outside the supported 4 MiB–1 GiB range")
        }
        return try mapping.withLock { current in
            guard case nil = current else {
                throw failure("ZNMemoryHelper", 1, "a shared-memory allocation is already active")
            }

            // Avoid filesystem-backed temporary files: ExtensionKit helper
            // processes may not have a writable temporary-file location.
            // xpc_shmem_create exports this page-aligned anonymous VM region.
            let pageSize = getpagesize()
            errno = 0
            print("[ZNMemoryHelper] mmap begin size=\(requestedSize) pageSize=\(pageSize)")
            let raw = mmap(
                nil,
                requestedSize,
                PROT_READ | PROT_WRITE,
                MAP_SHARED | MAP_ANON,
                -1,
                0
            )
            let mmapErrno = errno
            guard let pointer = raw, pointer != MAP_FAILED else {
                print("[ZNMemoryHelper] mmap failed errno=\(mmapErrno)")
                throw posixFailure("mmap(MAP_SHARED | MAP_ANON)")
            }

            let address = UInt(bitPattern: pointer)
            let alignmentRemainder = pageSize > 0 ? address % UInt(pageSize) : UInt.max
            let sizeRemainder = pageSize > 0 ? requestedSize % Int(pageSize) : -1
            print("[ZNMemoryHelper] mmap success pointer=\(pointer) size=\(requestedSize) pageSize=\(pageSize) addressModuloPage=\(alignmentRemainder) sizeModuloPage=\(sizeRemainder) errnoAfterMmap=\(mmapErrno)")
            guard pageSize > 0, alignmentRemainder == 0, sizeRemainder == 0 else {
                throw failure("ZNMemoryHelper", 5, "mmap region is not page aligned or size is not a page multiple")
            }

            var retained = false
            defer { if !retained { _ = munmap(pointer, requestedSize) } }
            // Anonymous VM pages are zero-filled by the OS; touch only the marker page.
            pointer.storeBytes(of: Self.initialMarker, as: UInt64.self)

            errno = 0
            print("[ZNMemoryHelper] zn_create_shared_memory begin pointer=\(pointer) size=\(requestedSize)")
            let shared = zn_create_shared_memory(pointer, requestedSize)
            let shmemErrno = errno
            guard let shared else {
                print("[ZNMemoryHelper] zn_create_shared_memory returned nil errno=\(shmemErrno)")
                throw failure("ZNMemoryHelper", 4, "xpc_shmem_create returned nil (errno snapshot: \(shmemErrno))")
            }
            print("[ZNMemoryHelper] zn_create_shared_memory success errnoSnapshot=\(shmemErrno)")
            current = (pointer: pointer, size: requestedSize)
            retained = true
            return shared
        }
    }

    private func releaseMapping() -> Int32 {
        mapping.withLock { current in
            guard let existing = current else { return 0 }
            guard munmap(existing.pointer, existing.size) == 0 else { return errno == 0 ? EIO : errno }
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
