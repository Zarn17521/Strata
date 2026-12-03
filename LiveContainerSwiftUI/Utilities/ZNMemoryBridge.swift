import Foundation
import Darwin

public struct ZNMemorySnapshot: Codable, Sendable {
    public let timestamp: Date
    public let origin: String
    public let physicalBytes: UInt64
    public let residentBytes: UInt64
    public let helperActive: Bool
    public let statusNote: String

    public var physicalMB: Double {
        Double(physicalBytes) / 1_048_576
    }

    public var residentMB: Double {
        Double(residentBytes) / 1_048_576
    }

    public var formattedSummary: String {
        String(
            format: "%@ · RAM %.0f MB · Resident %.0f MB",
            origin,
            physicalMB,
            residentMB
        )
    }

    public init(
        timestamp: Date = Date(),
        origin: String,
        physicalBytes: UInt64,
        residentBytes: UInt64,
        helperActive: Bool,
        statusNote: String
    ) {
        self.timestamp = timestamp
        self.origin = origin
        self.physicalBytes = physicalBytes
        self.residentBytes = residentBytes
        self.helperActive = helperActive
        self.statusNote = statusNote
    }
}

public enum ZNMemoryProbe {
    public static func residentBytes() -> UInt64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size
        )

        let result = withUnsafeMutablePointer(to: &info) { infoPointer in
            infoPointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(
                    mach_task_self_,
                    task_flavor_t(MACH_TASK_BASIC_INFO),
                    $0,
                    &count
                )
            }
        }

        guard result == KERN_SUCCESS else {
            return 0
        }

        return UInt64(info.resident_size)
    }

    public static func capture(
        origin: String,
        helperActive: Bool = false,
        statusNote: String = ""
    ) -> ZNMemorySnapshot {
        ZNMemorySnapshot(
            origin: origin,
            physicalBytes: ProcessInfo.processInfo.physicalMemory,
            residentBytes: residentBytes(),
            helperActive: helperActive,
            statusNote: statusNote
        )
    }
}

public final class ZNMemoryBridgeStore {
    public static let shared: ZNMemoryBridgeStore = {
        let groupID = LCSharedUtils.appGroupID()
        return ZNMemoryBridgeStore(suiteName: groupID == "Unknown" ? nil : groupID)
    }()

    private let defaults: UserDefaults
    private let key = "zn_library_memory_snapshot_v1"

    public init(suiteName: String? = nil) {
        if let suiteName, let suiteDefaults = UserDefaults(suiteName: suiteName) {
            defaults = suiteDefaults
        } else {
            defaults = .standard
        }
    }

    public func save(_ snapshot: ZNMemorySnapshot) {
        guard let data = try? JSONEncoder().encode(snapshot) else {
            return
        }
        defaults.set(data, forKey: key)
    }

    public func latestSnapshot() -> ZNMemorySnapshot? {
        guard let data = defaults.data(forKey: key) else {
            return nil
        }
        return try? JSONDecoder().decode(ZNMemorySnapshot.self, from: data)
    }
}
