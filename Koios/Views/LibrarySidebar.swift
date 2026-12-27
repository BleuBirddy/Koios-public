import SwiftUI

/// The library's side menu: Home as a big row, then dropdowns that open in
/// place (Status, Library, Sort By with the kinds of book to show), then Library (import, new folder, export), Sort By and
/// Theme groups, with Delete Entire Library alone at the very bottom.
/// Glass on a soft wash of the theme's accent colour, so the glass has
/// something to refract.
///
/// On iPad it sits at the left edge, and the selected section is a tab the
/// colour of the library page, joined to it with curved corners. On iPhone
/// it slides in over the library, so the selection is a plain pill.
struct LibrarySidebar: View {
    @Environment(LibraryStore.self) private var library
    @Binding var themeRaw: String
    /// Searches the whole library; results show on the top-level page.
    @Binding var query: String
    let theme: AppTheme
    /// iPad: the selected tab runs into the page beside the sidebar.
    let joinsPage: Bool
    let isBusy: Bool
    let actions: LibraryActions
    /// After picking a section (closes the iPhone sidebar, returns to the top level).
    let onPick: () -> Void
    /// While typing a search (returns to the top level, where results show).
    let onSearch: () -> Void
    /// Return pressed in the search field (closes the iPhone sidebar).
    let onSubmitSearch: () -> Void
    /// The hide button, or a swipe to the left.
    let onHide: () -> Void

    @FocusState private var searchFocused: Bool
    @State private var statusOpen = false
    @State private var libraryOpen = false
    @State private var exportOpen = false
    @State private var sortOpen = false
    /// Export: include reading status, places and series (the usual choice).
    @State private var exportsReadingData = true
    @State private var showsLicenses = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let sections: [LibraryFilter] = [.all]
    /// Kinds of book, chosen in the Sort By menu rather than as rows.
    private static let kinds = LibraryFilter.kinds
    private static let statuses = LibraryFilter.statuses

    var body: some View {
        // One scroll for everything, so a short iPhone screen never squeezes
        // a group; on a tall screen Delete still sits at the very bottom.
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                        .padding(.horizontal, 24)
                        .padding(.top, 28)
                        .padding(.bottom, 18)
                    searchField
                        .padding(.horizontal, 16)
                        .padding(.bottom, 14)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Self.sections) { section($0) }
                        Spacer().frame(height: 10)
                        statusDisclosure
                        libraryDisclosure
                        sortDisclosure
                        groupTitle("Theme")
                        themeChips
                            .padding(.horizontal, 16)
                    }
                    .padding(.vertical, 4)

                    // A wide gap even on a short screen, so a tap meant for
                    // the groups above can't land on Delete.
                    Spacer(minLength: 96)
                    if !library.books.isEmpty || !library.folders.isEmpty {
                        deleteButton
                            .padding(.horizontal, 16)
                    }
                    footerLinks
                        .padding(.top, 14)
                    Spacer().frame(height: 6)
                }
                .frame(minHeight: geometry.size.height, alignment: .top)
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .foregroundStyle(theme.foreground)
        .background { glass }
        .sheet(isPresented: $showsLicenses) { LicensesView() }
        // A clear swipe to the left tucks the menu away; up and down still scroll.
        .simultaneousGesture(
            DragGesture(minimumDistance: 24)
                .onEnded { drag in
                    let size = drag.translation
                    if size.width < -60, abs(size.width) > abs(size.height) * 1.5 { onHide() }
                }
        )
    }

    // MARK: Parts

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "books.vertical.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(theme.accent)
                Text("Koios")
                    .font(.system(size: 30, weight: .bold, design: .serif))
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button(action: onHide) {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(theme.foreground.opacity(0.7))
                    .frame(width: 38, height: 38)
                    .background(Circle().fill(theme.foreground.opacity(0.07)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hide Menu")
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(theme.foreground.opacity(0.6))
            TextField("Title, author or file name", text: $query)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit(onSubmitSearch)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(theme.foreground.opacity(0.45))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background {
            RoundedRectangle(cornerRadius: 14)
                .fill(theme.background.opacity(searchFocused ? 0.95 : 0.7))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(searchFocused ? theme.accent.opacity(0.6) : theme.foreground.opacity(0.08))
        }
        .onChange(of: query) { _, text in
            if !text.isEmpty { onSearch() }
        }
    }

    /// The published policy, the same address as App Store Connect's Privacy
    /// Policy URL field. Its text is kept in `AppStore/PrivacyPolicy.md`.
    private static let privacyPolicyURL = URL(string: "https://bleubirddy.github.io/koios-privacy/")!
    private static let supportURL = URL(string: "https://github.com/BleuBirddy/koios-privacy/issues")!

    /// Small and quiet at the very bottom, under Delete: both have to be
    /// findable (App Review guideline 5.1.1(i) wants the privacy policy
    /// inside the app; the licenses of the code and fonts inside Koios ask
    /// for their text to come with the app), but nobody needs them day to day.
    private var footerLinks: some View {
        HStack(spacing: 0) {
            // Opens in the browser: Koios itself loads nothing.
            Link(destination: Self.privacyPolicyURL) { footerLabel("Privacy Policy") }
            Link(destination: Self.supportURL) { footerLabel("Support") }
                .accessibilityHint("Opens GitHub. Issues are public. Keep personal details, books and notes private.")
            Button { showsLicenses = true } label: { footerLabel("Licenses") }
        }
        .buttonStyle(.plain)
    }

    private func footerLabel(_ title: String) -> some View {
        Text(title)
            .font(.footnote)
            .underline()
            .foregroundStyle(theme.foreground.opacity(0.6))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
    }

    /// Deliberately unlike everything else in the menu: its own button at
    /// the very bottom, blood red with a slow, dim pulse, so nobody mistakes
    /// it for an ordinary tool. It only starts the three questions in
    /// `WipeAlerts`; nothing is deleted from here.
    private var deleteButton: some View {
        DeleteLibraryButton(reduceMotion: reduceMotion) { actions.deleteLibrary() }
            .disabled(isBusy)
            .opacity(isBusy ? 0.5 : 1)
    }

    private func groupTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.caption.weight(.semibold))
            .tracking(1.2)
            .foregroundStyle(theme.foreground.opacity(0.55))
            .padding(.leading, 28)
            .padding(.top, 18)
            .padding(.bottom, 4)
    }

    private func section(_ filter: LibraryFilter) -> some View {
        // Home stays lit while the Sort By menu narrows it to one kind.
        let selected = filter == .all ? !library.filter.isStatus : library.filter == filter
        return Button {
            library.filter = filter
            onPick()
        } label: {
            HStack(spacing: 16) {
                Image(systemName: filter.symbolName)
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 26)
                Text(filter == .all ? "Home" : filter.label)
                    .font(.system(size: 17, weight: selected ? .semibold : .medium))
                    .tracking(0.3)
                Spacer(minLength: 0)
            }
            .foregroundStyle(selected ? theme.accent : theme.foreground)
            .padding(.leading, 22)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
            .background {
                if selected {
                    if joinsPage {
                        SidebarTab(radius: 26)
                            .fill(theme.background)
                            .padding(.leading, 12)
                            // A little past the edge, over the glass rim.
                            .padding(.trailing, -3)
                    } else {
                        Capsule()
                            .fill(theme.background.opacity(0.9))
                            .padding(.horizontal, 12)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .animation(.snappy(duration: 0.25), value: library.filter)
    }

    // MARK: Dropdowns

    /// Books by reading status. The closed row names the status being
    /// shown; tapping the chosen status again goes back to all books.
    private var statusDisclosure: some View {
        let active = library.filter.isStatus ? library.filter.label : nil
        return SidebarDisclosure(title: "Status", subtitle: active, symbol: "flag", theme: theme, isOpen: $statusOpen, isHighlighted: active != nil) {
            ForEach(Self.statuses) { filter in
                let checked = library.filter == filter
                Button {
                    library.filter = checked ? .all : filter
                    onPick()
                } label: {
                    SidebarChildRow(title: filter.label, symbol: filter.symbolName, theme: theme, isChecked: checked)
                }
                .accessibilityAddTraits(checked ? .isSelected : [])
            }
        }
    }

    /// Library tools, opened in place.
    private var libraryDisclosure: some View {
        SidebarDisclosure(title: "Library", symbol: "tray.full", theme: theme, isOpen: $libraryOpen) {
            Button { actions.importInto(nil) } label: {
                SidebarChildRow(title: isBusy ? "Working\u{2026}" : "Import Books", symbol: "square.and.arrow.down", theme: theme, busy: isBusy)
            }
            .disabled(isBusy)
            Button { actions.newFolder(nil) } label: {
                SidebarChildRow(title: "New Folder", symbol: "folder.badge.plus", theme: theme)
            }
            SidebarDisclosure(title: "Export Library", symbol: "square.and.arrow.up.on.square", theme: theme, isOpen: $exportOpen, level: 1) {
                Button { exportsReadingData.toggle() } label: {
                    // Reading data = status, reading places and series.
                    SidebarChildRow(title: "Include reading data", symbol: exportsReadingData ? "checkmark.square.fill" : "square", theme: theme, isChecked: exportsReadingData, showsCheckmark: false)
                }
                .accessibilityHint("Reading status, places and series")
                .accessibilityAddTraits(exportsReadingData ? .isSelected : [])
                Button { actions.export(.library, .share, exportsReadingData) } label: {
                    SidebarChildRow(title: "Share\u{2026}", symbol: "square.and.arrow.up", theme: theme)
                }
                Button { actions.export(.library, .files, exportsReadingData) } label: {
                    SidebarChildRow(title: "Save to Files\u{2026}", symbol: "folder", theme: theme)
                }
            }
            .disabled(isBusy)
        }
    }

    /// What to show (kind of book) and how to sort, opened in place. The
    /// closed row says what's chosen.
    private var sortDisclosure: some View {
        let showsKind = !library.filter.isStatus && library.filter != .all
        let summary = showsKind ? "\(library.filter.label) \u{00B7} \(library.sort.label)" : library.sort.label
        return SidebarDisclosure(title: "Sort By", subtitle: summary, symbol: "arrow.up.arrow.down", theme: theme, isOpen: $sortOpen) {
            SidebarChildHeading(text: "Show", theme: theme)
            ForEach(Self.kinds) { filter in
                let checked = library.filter == filter || (filter == .all && library.filter.isStatus)
                Button {
                    library.filter = filter
                    onPick()
                } label: {
                    SidebarChildRow(title: filter == .all ? "All Books" : "\(filter.label) Only", symbol: filter.symbolName, theme: theme, isChecked: checked)
                }
                .accessibilityAddTraits(checked ? .isSelected : [])
            }
            SidebarChildHeading(text: "Sort", theme: theme)
            ForEach(LibrarySort.allCases) { sort in
                let checked = library.sort == sort
                Button { library.sort = sort } label: {
                    SidebarChildRow(title: sort.label, symbol: sort.symbolName, theme: theme, isChecked: checked)
                }
                .accessibilityAddTraits(checked ? .isSelected : [])
            }
        }
    }

    /// The three themes side by side, each showing its own colours.
    private var themeChips: some View {
        HStack(spacing: 8) {
            ForEach(AppTheme.allCases) { option in
                let selected = option == theme
                Button {
                    themeRaw = option.rawValue
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: option.symbol)
                            .font(.system(size: 15, weight: .semibold))
                        Text(option.label)
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(option.foreground)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(RoundedRectangle(cornerRadius: 12).fill(option.background))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(selected ? theme.accent : theme.foreground.opacity(0.12), lineWidth: selected ? 2 : 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(option.label) theme")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }


    // MARK: Glass

    /// A wash of accent colour, then glass over it: Liquid Glass on iOS 26
    /// and later, a frosted material with a light edge before that.
    private var glass: some View {
        let shape = UnevenRoundedRectangle(bottomTrailingRadius: joinsPage ? 32 : 28, topTrailingRadius: joinsPage ? 32 : 28)
        return ZStack {
            // Sliding over the library (iPhone), the page behind would show
            // through and make the menu hard to read.
            if !joinsPage { theme.background }
            LinearGradient(
                colors: [theme.accent.opacity(0.55), theme.foreground.opacity(0.18), theme.accent.opacity(0.4)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Circle()
                .fill(theme.accent.opacity(0.6))
                .frame(width: 220)
                .blur(radius: 60)
                .offset(x: -60, y: -180)
            Circle()
                .fill(theme.foreground.opacity(0.35))
                .frame(width: 260)
                .blur(radius: 70)
                .offset(x: 80, y: 260)
        }
        .clipShape(shape)
        .overlay { GlassLayer(shape: shape, theme: theme, isClear: joinsPage) }
        .ignoresSafeArea()
    }
}

/// The glass itself.
private struct GlassLayer<S: Shape>: View {
    let shape: S
    let theme: AppTheme
    /// Clear glass beside the page (iPad); regular, frostier glass when
    /// sliding over it (iPhone).
    let isClear: Bool

    var body: some View {
        if #available(iOS 26.0, *) {
            Color.clear
                // Clear glass: the regular kind frosts the colour wash nearly white.
                .glassEffect(isClear ? .clear : .regular, in: shape)
        } else {
            // The usual CSS recipe: a faint white gradient, blur, a soft
            // shadow and a thin light border.
            shape
                .fill(.ultraThinMaterial)
                .overlay(
                    shape.fill(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0)], startPoint: .topLeading, endPoint: .bottomTrailing))
                )
                .overlay(shape.stroke(.white.opacity(0.25), lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 16, x: 0, y: 8)
        }
    }
}

/// The selected section on iPad: rounded on the left, running off the right
/// edge into the page, with the corners above and below curving outward so
/// the tab and page read as one piece.
struct SidebarTab: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.height / 2)
        var path = Path()
        // Start above the tab at the right edge, curving in to its top.
        path.move(to: CGPoint(x: rect.maxX, y: rect.minY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.minY), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(180), clockwise: true)
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - r))
        path.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY))
        // And out again below it.
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY + r), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// "Delete Entire Library": a dark red slab with white letters and a slow
/// red glow that breathes in and out (still, with Reduce Motion on).
private struct DeleteLibraryButton: View {
    let reduceMotion: Bool
    let action: () -> Void
    @State private var glowing = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .bold))
                VStack(alignment: .leading, spacing: 1) {
                    Text("DELETE ENTIRE LIBRARY")
                        .font(.system(size: 13, weight: .heavy))
                        .tracking(1.0)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Text("Every book, gone for good")
                        .font(.system(size: 11, weight: .medium))
                        .opacity(0.75)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .fill(LinearGradient(
                        colors: [Color(red: 0.62, green: 0.04, blue: 0.04), Color(red: 0.28, green: 0.0, blue: 0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    ))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(Color(red: 1, green: 0.3, blue: 0.25).opacity(0.45), lineWidth: 1)
            }
            .shadow(color: Color(red: 0.8, green: 0, blue: 0).opacity(glowing ? 0.55 : 0.2), radius: glowing ? 14 : 6)
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Delete Entire Library")
        .accessibilityHint("Asks before deleting every book")
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.4).repeatForever(autoreverses: true)) { glowing = true }
        }
    }
}

// MARK: - Dropdown rows

/// A row that opens in place, like a folder tree: "+" when closed; when
/// open, a dark pill with "−" and its rows hanging below on a thin line.
struct SidebarDisclosure<Content: View>: View {
    let title: String
    var subtitle: String?
    let symbol: String
    let theme: AppTheme
    @Binding var isOpen: Bool
    /// 0 for a top row, 1 for a row inside another dropdown.
    var level = 0
    /// Closed but holding the current choice: drawn in the accent colour.
    var isHighlighted = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { isOpen.toggle() }
            } label: {
                HStack(spacing: level == 0 ? 16 : 12) {
                    Image(systemName: symbol)
                        .font(.system(size: level == 0 ? 18 : 15, weight: .semibold))
                        .frame(width: level == 0 ? 26 : 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: level == 0 ? 17 : 15, weight: .medium))
                        if let subtitle, !isOpen {
                            Text(subtitle)
                                .font(.caption)
                                .opacity(0.65)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                    Image(systemName: isOpen ? "minus" : "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
                .foregroundStyle(isOpen ? theme.background : isHighlighted ? theme.accent : theme.foreground)
                .padding(.leading, level == 0 ? 22 : 12)
                .padding(.trailing, 20)
                .padding(.vertical, level == 0 ? 13 : 10)
                .background {
                    if isOpen {
                        // The accent, not the text colour: in Dark the text
                        // colour is near-white, which made a glaring white pill.
                        Capsule().fill(theme.accent)
                            .padding(.horizontal, level == 0 ? 12 : 0)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(subtitle.map { "\(title), \($0)" } ?? title)
            .accessibilityValue(isOpen ? "Open" : "Closed")

            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    content()
                }
                .buttonStyle(.plain)
                .padding(.leading, level == 0 ? 48 : 22)
                .padding(.trailing, level == 0 ? 12 : 0)
                .overlay(alignment: .topLeading) {
                    // The guide line, down from under the row's icon.
                    Rectangle()
                        .fill(theme.foreground.opacity(0.25))
                        .frame(width: 1)
                        .padding(.vertical, 6)
                        .padding(.leading, level == 0 ? 35 : 23)
                }
                .padding(.top, 4)
                .padding(.bottom, level == 0 ? 8 : 4)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// One row inside a dropdown.
struct SidebarChildRow: View {
    let title: String
    let symbol: String
    let theme: AppTheme
    var isChecked = false
    /// Off when the icon itself shows the state (a checkbox).
    var showsCheckmark = true
    var busy = false

    var body: some View {
        HStack(spacing: 12) {
            if busy {
                ProgressView().frame(width: 22)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .regular))
                    .frame(width: 22)
            }
            Text(title)
                .font(.system(size: 15, weight: isChecked ? .semibold : .regular))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if isChecked, showsCheckmark {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .bold))
            }
        }
        .foregroundStyle(isChecked ? theme.accent : theme.foreground)
        .padding(.leading, 12)
        .padding(.trailing, 20)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }
}

/// A small label splitting a dropdown's rows into groups.
struct SidebarChildHeading: View {
    let text: String
    let theme: AppTheme

    var body: some View {
        Text(text.uppercased())
            .font(.caption2.weight(.semibold))
            .tracking(1.1)
            .foregroundStyle(theme.foreground.opacity(0.5))
            .padding(.leading, 14)
            .padding(.top, 8)
            .padding(.bottom, 2)
    }
}
