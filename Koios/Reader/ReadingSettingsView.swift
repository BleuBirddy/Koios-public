import SwiftUI

/// The "Aa" panel in the EPUB reader. Opens as a half-height sheet so the page
/// stays visible behind it and every change shows on the real page.
struct ReadingSettingsView: View {
    @Binding var settings: ReadingSettings
    @Binding var themeRaw: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Theme") {
                    Picker("Theme", selection: $themeRaw) {
                        ForEach(AppTheme.allCases) { theme in
                            Text(theme.label).tag(theme.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                .themedRow()

                Section("Text") {
                    fontSizeRow
                    // A pushed list, grouped by kind: too many fonts for a menu.
                    Picker("Font", selection: $settings.font) {
                        ForEach(ReaderFont.Group.allCases) { group in
                            Section(group.rawValue) {
                                ForEach(group.fonts) { font in
                                    Text(font.label)
                                        .font(font.previewFont)
                                        .tag(font)
                                }
                            }
                            .themedRow()
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
                .themedRow()

                Section {
                    Toggle("Book's spacing and alignment", isOn: $settings.usesBookLayout)
                    SettingSlider(
                        title: "Line spacing",
                        value: changesLayout(\.lineHeight),
                        range: ReadingSettings.lineHeightRange,
                        step: 0.1,
                        format: { String(format: "%.1f", $0) }
                    )
                    SettingSlider(
                        title: "Paragraph spacing",
                        value: changesLayout(\.paragraphSpacing),
                        range: ReadingSettings.paragraphSpacingRange,
                        step: 0.1,
                        format: { String(format: "%.1f", $0) }
                    )
                    // A plain binding: margins work with the book's own layout
                    // on, so moving this slider doesn't switch it off.
                    SettingSlider(
                        title: "Margins",
                        value: $settings.pageMargins,
                        range: ReadingSettings.pageMarginsRange,
                        // 1% steps, so any margin can be set exactly (26%).
                        step: 0.01,
                        showsNudgeButtons: true,
                        format: { "\(Int(($0 * 100).rounded()))%" }
                    )
                    Picker("Alignment", selection: changesLayout(\.alignment)) {
                        ForEach(ReaderAlignment.allCases) { alignment in
                            Text(alignment.label).tag(alignment)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Layout")
                } footer: {
                    Text("Moving a spacing slider or alignment switches off the book's own layout. Turn it back on to restore the book's design. Margins work either way.")
                }
                .themedRow()

                Section {
                    PageLayoutPicker(selection: $settings.columns)
                } header: {
                    Text("Page Layout")
                } footer: {
                    Text("Auto shows two pages when the screen is wide, like an iPad turned sideways.")
                }
                .themedRow()

                Section {
                    Button("Reset to Defaults", role: .destructive) {
                        settings = ReadingSettings()
                    }
                }
                .themedRow()
            }
            .themedSheet()
            .navigationTitle("Reading Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    /// Fast taps here are fine: ReaderViewController waits a moment and
    /// re-lays out the book once for a burst of taps.
    private var fontSizeRow: some View {
        HStack {
            Button {
                settings.fontSize = max(ReadingSettings.fontSizeRange.lowerBound, settings.fontSize - ReadingSettings.fontSizeStep)
            } label: {
                Image(systemName: "textformat.size.smaller")
                    .frame(width: 44, height: 32)
            }
            .accessibilityLabel("Smaller text")

            Spacer()
            Text("\(Int((settings.fontSize * 100).rounded()))%")
                .font(.body.monospacedDigit())
            Spacer()

            Button {
                settings.fontSize = min(ReadingSettings.fontSizeRange.upperBound, settings.fontSize + ReadingSettings.fontSizeStep)
            } label: {
                Image(systemName: "textformat.size.larger")
                    .frame(width: 44, height: 32)
            }
            .accessibilityLabel("Larger text")
        }
        // Without this, a Form row with two buttons fires both on any tap.
        .buttonStyle(.borderless)
    }

    /// A binding that also switches off the book's own layout when changed,
    /// because Readium ignores these settings while publisher styles are on.
    private func changesLayout<Value>(_ keyPath: WritableKeyPath<ReadingSettings, Value>) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: {
                settings[keyPath: keyPath] = $0
                settings.usesBookLayout = false
            }
        )
    }
}

private extension ReaderFont {
    /// How the font's name looks in the picker. Apple's fonts use SwiftUI's
    /// designs because their CSS keywords aren't font names iOS knows. The
    /// bundled fonts show correctly because Info.plist registers them
    /// (UIAppFonts in project.yml).
    var previewFont: Font {
        switch self {
        case .original: return .body
        case .newYork: return .system(size: 17, design: .serif)
        case .sanFrancisco: return .system(size: 17)
        case .sfRounded: return .system(size: 17, design: .rounded)
        // Lives inside Readium's bundle, so the app can't preview it.
        case .openDyslexic: return .body
        default: return familyName.map { .custom($0, size: 17) } ?? .body
        }
    }
}

/// A slider that saves its value only when the finger lifts.
///
/// Why: every saved change makes Readium re-lay out the whole book. Saving on
/// every notch of a fast drag queued a dozen re-layouts and the page lagged
/// behind. While dragging, only the number beside the title follows the finger.
///
/// No `step:` on the Slider: a stepped slider plays a haptic tick per notch,
/// which turned a fast drag into a buzz. The value is rounded to `step` here instead.
private struct SettingSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    /// − and + beside the slider, one step each. For fine steps (Margins
    /// moves 1% at a time, about one point of slider on a phone), where
    /// dragging to an exact number is fiddly: drag close, then tap.
    var showsNudgeButtons = false
    let format: (Double) -> String

    /// The value under the finger while dragging; nil when not dragging.
    @State private var draft: Double?
    @State private var isDragging = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(format(draft ?? value))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if showsNudgeButtons { nudgeButton(-1) }
                Slider(value: sliderBinding, in: range) { editing in
                    isDragging = editing
                    if !editing, let draft {
                        value = draft
                        self.draft = nil
                    }
                }
                .accessibilityLabel(title)
                .accessibilityValue(format(draft ?? value))
                if showsNudgeButtons { nudgeButton(1) }
            }
        }
    }

    private func nudgeButton(_ direction: Double) -> some View {
        let next = min(max(((value / step).rounded() + direction) * step, range.lowerBound), range.upperBound)
        return Button {
            value = next
        } label: {
            Image(systemName: direction < 0 ? "minus" : "plus")
                .font(.body.weight(.semibold))
                .frame(width: 32, height: 32)
                .contentShape(Rectangle())
        }
        // Plain, so a tap on one button doesn't press the whole list row.
        .buttonStyle(.borderless)
        .disabled(next == value)
        .accessibilityLabel(direction < 0 ? "Narrower \(title)" : "Wider \(title)")
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { draft ?? value },
            set: { newValue in
                let rounded = min(max((newValue / step).rounded() * step, range.lowerBound), range.upperBound)
                // VoiceOver adjusts without a drag, so save those right away.
                if isDragging {
                    draft = rounded
                } else {
                    value = rounded
                }
            }
        )
    }
}
