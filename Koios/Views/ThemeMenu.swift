import SwiftUI

struct ThemeMenu: View {
    @Binding var themeRaw: String

    var body: some View {
        Menu {
            Picker("Theme", selection: $themeRaw) {
                ForEach(AppTheme.allCases) { theme in
                    Label(theme.label, systemImage: theme.symbol).tag(theme.rawValue)
                }
            }
        } label: {
            Image(systemName: (AppTheme(rawValue: themeRaw) ?? .warm).symbol)
        }
        .accessibilityLabel("Theme")
    }
}
