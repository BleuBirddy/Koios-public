import SwiftUI

// Everything Koios shows follows the theme picked in the side menu, sheets and
// pop-ups included. Without these, iOS draws sheets, lists and alert text
// boxes in its own white or grey, which glared over the Warm and Dark themes.

extension View {
    /// For a sheet's top view (usually its NavigationStack): the theme's
    /// background behind lists, forms and the title bar, the theme's accent
    /// on buttons, and light or dark to match. Rows still need `themedRow`.
    func themedSheet() -> some View { modifier(ThemedSheet()) }

    /// For each list section or row. `card` for grouped lists and forms
    /// (rows sit on a card), off for plain lists (rows sit on the page).
    func themedRow(card: Bool = true) -> some View { modifier(ThemedRow(card: card)) }
}

private struct ThemedSheet: ViewModifier {
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.warm.rawValue

    func body(content: Content) -> some View {
        let theme = AppTheme(rawValue: themeRaw) ?? .warm
        content
            .scrollContentBackground(.hidden)
            .background(theme.sheetBackground)
            .toolbarBackground(theme.sheetBackground, for: .navigationBar)
            .presentationBackground(theme.sheetBackground)
            .tint(theme.accent)
            .preferredColorScheme(theme.colorScheme)
    }
}

private struct ThemedRow: ViewModifier {
    let card: Bool
    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.warm.rawValue

    func body(content: Content) -> some View {
        let theme = AppTheme(rawValue: themeRaw) ?? .warm
        content.listRowBackground(card ? theme.surface : theme.sheetBackground)
    }
}

// MARK: - Text prompts

/// A text box in a `textPrompt`.
struct TextPromptField {
    let placeholder: String
    let text: Binding<String>
    var keyboard: UIKeyboardType = .default
    var capitalization: TextInputAutocapitalization = .words
}

/// A button in a `textPrompt`. Cancel is always added at the bottom.
struct TextPromptButton {
    let title: String
    var role: ButtonRole?
    var isDisabled = false
    let action: () -> Void
}

extension View {
    /// Koios's own version of an alert with text boxes (Rename, New Folder,
    /// Series…): a small sheet in the theme's colours. A system alert can't
    /// be recoloured, so its text box was always white.
    func textPrompt<Item>(
        _ title: String, item: Binding<Item?>, message: ((Item) -> String)? = nil,
        fields: [TextPromptField], buttons: @escaping (Item) -> [TextPromptButton]
    ) -> some View {
        sheet(isPresented: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })) {
            if let value = item.wrappedValue {
                TextPromptSheet(title: title, message: message?(value), fields: fields, buttons: buttons(value)) {
                    item.wrappedValue = nil
                }
            }
        }
    }

    func textPrompt(
        _ title: String, isPresented: Binding<Bool>, message: String? = nil,
        fields: [TextPromptField], buttons: [TextPromptButton]
    ) -> some View {
        sheet(isPresented: isPresented) {
            TextPromptSheet(title: title, message: message, fields: fields, buttons: buttons) {
                isPresented.wrappedValue = false
            }
        }
    }
}

private struct TextPromptSheet: View {
    let title: String
    let message: String?
    let fields: [TextPromptField]
    let buttons: [TextPromptButton]
    let close: () -> Void

    @AppStorage(AppTheme.storageKey) private var themeRaw = AppTheme.warm.rawValue
    @FocusState private var focused: Int?
    /// The card's own height, so the sheet is exactly as tall as its contents.
    @State private var height: CGFloat = 280

    private var theme: AppTheme { AppTheme(rawValue: themeRaw) ?? .warm }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                Text(title)
                    .font(.headline)
                if let message {
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(theme.foreground.opacity(0.7))
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 10) {
                ForEach(fields.indices, id: \.self) { index in
                    let field = fields[index]
                    TextField(field.placeholder, text: field.text)
                        .keyboardType(field.keyboard)
                        .textInputAutocapitalization(field.capitalization)
                        .autocorrectionDisabled(field.keyboard != .default)
                        .focused($focused, equals: index)
                        .submitLabel(index == fields.count - 1 ? .done : .next)
                        .onSubmit { submit(from: index) }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(theme.surface, in: RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(theme.foreground.opacity(0.12)))
                }
            }

            VStack(spacing: 8) {
                ForEach(buttons.indices, id: \.self) { index in
                    button(buttons[index], isMain: index == 0)
                }
                Button("Cancel", action: close)
                    .font(.body)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
            }
        }
        .foregroundStyle(theme.foreground)
        .tint(theme.accent)
        .padding(.horizontal, 24)
        .padding(.top, 28)
        .padding(.bottom, 12)
        .background {
            GeometryReader { proxy in
                SwiftUI.Color.clear.preference(key: PromptHeightKey.self, value: proxy.size.height)
            }
        }
        .onPreferenceChange(PromptHeightKey.self) { height = $0 }
        .presentationDetents([.height(height)])
        .presentationBackground(theme.sheetBackground)
        .presentationCornerRadius(28)
        .preferredColorScheme(theme.colorScheme)
        .onAppear { focused = 0 }
    }

    /// The first button is the main one (filled); a destructive one is red.
    private func button(_ item: TextPromptButton, isMain: Bool) -> some View {
        Button {
            item.action()
            close()
        } label: {
            Text(item.title)
                .font(.body.weight(isMain ? .semibold : .regular))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .foregroundStyle(isMain && item.role != .destructive ? theme.background : (item.role == .destructive ? .red : theme.accent))
                .background(
                    isMain && item.role != .destructive ? theme.accent : theme.surface,
                    in: RoundedRectangle(cornerRadius: 14)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item.isDisabled)
        .opacity(item.isDisabled ? 0.45 : 1)
    }

    /// Return moves to the next box; on the last, it presses the main button.
    private func submit(from index: Int) {
        if index < fields.count - 1 {
            focused = index + 1
        } else if let main = buttons.first, !main.isDisabled, main.role != .destructive {
            main.action()
            close()
        }
    }
}

private struct PromptHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 280
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}
