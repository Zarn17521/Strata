import SwiftUI

struct StrataNxBuiltInSkin: Identifiable {
    let id: String
    let title: String
    static let all: [StrataNxBuiltInSkin] = [
        .init(id: "switch-neon", title: "Switch Neon Blue"),
        .init(id: "link-awakening-gold", title: "For Link Aweanking")
    ]
}
