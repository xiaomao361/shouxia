import SwiftUI

enum WatchTheme {
    static let breeze = Color(red: 0x4C / 255, green: 0x95 / 255, blue: 0x83 / 255)
    static let accentInk = Color(red: 0x8B / 255, green: 0xD2 / 255, blue: 0xBC / 255)
    static let apricot = Color(red: 0xE4 / 255, green: 0x8A / 255, blue: 0x67 / 255)
    static let mist = Color(red: 0xA8 / 255, green: 0x9C / 255, blue: 0xC8 / 255)
    static let skyWash = Color(red: 0x6A / 255, green: 0xA8 / 255, blue: 0xC2 / 255)
    static let warning = Color(red: 0xF3 / 255, green: 0xAB / 255, blue: 0x8B / 255)
    static let cardSurface = Color.white.opacity(0.09)

    static func accent(for platformKey: String?) -> Color {
        switch platformKey {
        case "菜鸟":
            apricot
        case "丰巢":
            breeze
        case "京东":
            mist
        default:
            skyWash
        }
    }
}
