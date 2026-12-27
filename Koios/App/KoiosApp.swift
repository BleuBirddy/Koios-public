import SwiftUI

@main
struct KoiosApp: App {
    @State private var library = LibraryStore()
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.warm.rawValue

    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .warm }

    var body: some Scene {
        WindowGroup {
            LibraryView()
                .environment(library)
                .preferredColorScheme(theme.colorScheme)
                .tint(theme.accent)
        }
    }
}
