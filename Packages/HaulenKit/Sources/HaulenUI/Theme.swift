import AppKit
import HaulenCore
import SwiftUI

/// The "Calm Harbor" palette. No color in it is red, and nothing outside this file names one.
public enum Theme {
    public struct Token: Sendable, Equatable {
        public let light: UInt32
        public let dark: UInt32

        public var color: Color { Color(nsColor: nsColor) }
        public var nsColor: NSColor {
            NSColor(name: nil) { appearance in
                NSColor(hex: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light)
            }
        }
    }

    enum Tokens {
        static let background = Token(light: 0xF5F7F8, dark: 0x0E1418)
        static let surface = Token(light: 0xFFFFFF, dark: 0x162027)
        static let raised = Token(light: 0xEDF1F4, dark: 0x1D2932)
        static let border = Token(light: 0xDCE3E8, dark: 0x26343E)
        static let ink = Token(light: 0x15242C, dark: 0xE6EDF1)
        static let secondary = Token(light: 0x54606B, dark: 0x95A3B0)
        static let brand = Token(light: 0x1B5E72, dark: 0x5CB3C9)
        static let onBrand = Token(light: 0xFFFFFF, dark: 0x0B1A20)
        static let download = Token(light: 0x1D7A68, dark: 0x4CC2A4)
        static let active = Token(light: 0x1C7C8C, dark: 0x4EC2D4)
        static let seeding = Token(light: 0x345B8C, dark: 0x7CA5D6)
        static let off = Token(light: 0xD8E0E5, dark: 0x2A353E)
        static let amber = Token(light: 0x8A5813, dark: 0xE0AA52)
        static let amberFill = Token(light: 0xA36B1E, dark: 0xE0AA52)
        static let amberWash = Token(light: 0xFBF2E3, dark: 0x2A2116)
        static let bronze = Token(light: 0x785634, dark: 0xC79A66)
        static let bronzeWash = Token(light: 0xF4ECE2, dark: 0x292118)
        static let lilac = Token(light: 0x5D569C, dark: 0xA49DDB)
        static let slate = Token(light: 0x54606B, dark: 0x95A3B0)

        static let all: [(String, Token)] = [
            ("background", background), ("surface", surface), ("raised", raised), ("border", border), ("ink", ink), ("secondary", secondary),
            ("brand", brand), ("onBrand", onBrand), ("download", download), ("active", active), ("seeding", seeding), ("off", off), ("amber", amber),
            ("amberFill", amberFill), ("amberWash", amberWash), ("bronze", bronze), ("bronzeWash", bronzeWash), ("lilac", lilac), ("slate", slate),
        ]
    }

    public static let background = Tokens.background.color
    public static let surface = Tokens.surface.color
    /// Fields, chips and tracks.
    public static let raised = Tokens.raised.color
    public static let border = Tokens.border.color
    public static let ink = Tokens.ink.color
    public static let secondary = Tokens.secondary.color
    public static let brand = Tokens.brand.color
    public static let onBrand = Tokens.onBrand.color
    public static let download = Tokens.download.color
    public static let active = Tokens.active.color
    public static let seeding = Tokens.seeding.color
    public static let off = Tokens.off.color
    /// Warnings, limits and pauses.
    public static let amber = Tokens.amber.color
    public static let amberFill = Tokens.amberFill.color
    public static let amberWash = Tokens.amberWash.color
    /// Failures and removal.
    public static let bronze = Tokens.bronze.color
    public static let bronzeWash = Tokens.bronzeWash.color

    public static let gauge = [seeding, brand, active, amberFill]
    static let cardRadius: CGFloat = 12
    static let controlRadius: CGFloat = 8
    static let spring = Animation.spring(response: 0.32, dampingFraction: 0.86)
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255, alpha: 1)
    }
}

extension TagColor {
    var token: Theme.Token {
        switch self {
        case .harbor: Theme.Tokens.brand
        case .sea: Theme.Tokens.active
        case .pine: Theme.Tokens.download
        case .ocean: Theme.Tokens.seeding
        case .lilac: Theme.Tokens.lilac
        case .amber: Theme.Tokens.amberFill
        case .bronze: Theme.Tokens.bronze
        case .slate: Theme.Tokens.slate
        }
    }
    public var color: Color { token.color }
}

extension ScheduleState {
    var color: Color {
        switch self {
        case .active: Theme.active
        case .seeding: Theme.seeding
        case .downloading: Theme.download
        case .off: Theme.off
        }
    }
    var symbol: String {
        switch self {
        case .active: "arrow.up.arrow.down"
        case .seeding: "arrow.up"
        case .downloading: "arrow.down"
        case .off: "moon.zzz"
        }
    }
    @MainActor var title: String { tr("schedule.\(self)") }
}

extension TaskStatus {
    var color: Color {
        switch self {
        case .downloading: Theme.download
        case .processing, .completed: Theme.active
        case .seeding, .seedWaiting: Theme.seeding
        case .waiting: Theme.secondary
        case .paused: Theme.amberFill
        case .failed: Theme.bronze
        }
    }
    @MainActor var title: String { tr("status.\(rawValue)") }
}

@MainActor func title(of tag: DownloadTag) -> String { DownloadTag.builtInNames.contains(tag.name) ? tr("tag.\(tag.name)") : tag.name }
