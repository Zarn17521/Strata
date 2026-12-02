import SwiftUI

struct StrataNxBuiltInSkin: Identifiable {
    let id: String
    let title: String

    // Keep the public picker intentionally small and stable.
    static let all: [StrataNxBuiltInSkin] = [
        .init(id: "pearl", title: "Pearl Light"),
        .init(id: "amoled", title: "Dark AMOLED"),
        .init(id: "switch-neon", title: "Neon Switch"),
        .init(id: "switch-blue-red", title: "Blue & Red Switch")
    ]
}
