import ReadiumNavigator
import SwiftUI
import UIKit

// ReadiumNavigator has its own `Color` type (for reading preferences), so a
// bare `Color` is ambiguous in this file. Always write `SwiftUI.Color` here.

enum AppTheme: String, CaseIterable, Identifiable {
    case dark
    case warm
    case light

    static let storageKey = "koios.theme"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dark: return "Dark"
        case .warm: return "Warm"
        case .light: return "Light"
        }
    }

    var symbol: String {
        switch self {
        case .dark: return "moon.fill"
        case .warm: return "sun.haze.fill"
        case .light: return "sun.max.fill"
        }
    }

    var colorScheme: ColorScheme {
        self == .dark ? .dark : .light
    }

    var background: SwiftUI.Color {
        switch self {
        case .dark: return SwiftUI.Color(red: 0.07, green: 0.07, blue: 0.08)
        case .warm: return SwiftUI.Color(red: 0.98, green: 0.94, blue: 0.86)
        case .light: return SwiftUI.Color(red: 1.0, green: 1.0, blue: 1.0)
        }
    }

    var foreground: SwiftUI.Color {
        switch self {
        case .dark: return SwiftUI.Color(red: 0.89, green: 0.87, blue: 0.84)
        case .warm: return SwiftUI.Color(red: 0.24, green: 0.18, blue: 0.12)
        case .light: return SwiftUI.Color(red: 0.08, green: 0.08, blue: 0.09)
        }
    }

    var accent: SwiftUI.Color {
        switch self {
        case .dark: return SwiftUI.Color(red: 0.91, green: 0.66, blue: 0.36)
        case .warm: return SwiftUI.Color(red: 0.65, green: 0.36, blue: 0.13)
        case .light: return SwiftUI.Color(red: 0.70, green: 0.40, blue: 0.13)
        }
    }

    /// Behind lists and forms in sheets (Reading Settings, Contents, Move
    /// to…). Dark and Warm use the page colour itself, so a sheet never
    /// flashes the system's white or grey; Light keeps iOS's soft grey, so
    /// its white rows still stand out.
    var sheetBackground: SwiftUI.Color {
        switch self {
        case .dark, .warm: return background
        case .light: return SwiftUI.Color(red: 0.95, green: 0.95, blue: 0.97)
        }
    }

    /// Rows and text boxes on `sheetBackground`: a card a step lighter than
    /// the page in Warm and Light, a step lighter grey in Dark.
    var surface: SwiftUI.Color {
        switch self {
        case .dark: return SwiftUI.Color(red: 0.14, green: 0.14, blue: 0.15)
        case .warm: return SwiftUI.Color(red: 1.0, green: 0.975, blue: 0.93)
        case .light: return SwiftUI.Color(red: 1.0, green: 1.0, blue: 1.0)
        }
    }

    var uiBackground: UIColor { UIColor(background) }

    /// The page colour Readium paints for this theme (its own Sepia for
    /// Warm, a shade off `background`). Fills the strip beside an EPUB page
    /// where the screen keeps a side clear, so the strip and the page read
    /// as one sheet.
    var readiumPageBackground: UIColor {
        readiumPreferences.theme?.backgroundColor.uiColor ?? uiBackground
    }

    /// EPUB text and page colors. Comics don't use these: they always read on
    /// black in Koios's own pager.
    var readiumPreferences: EPUBPreferences {
        switch self {
        case .dark: return EPUBPreferences(theme: .dark)
        case .warm: return EPUBPreferences(theme: .sepia)
        case .light: return EPUBPreferences(theme: .light)
        }
    }
}
