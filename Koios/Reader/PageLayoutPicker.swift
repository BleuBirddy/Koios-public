import SwiftUI
import UIKit

/// A small drawing of the page layout: one page, two pages side by side, or
/// (Auto) one page and two pages with a slash between them. Drawn rather than
/// an SF Symbol, since no symbol shows "two pages of a book" clearly.
struct PageLayoutIcon: View {
    let columns: ReaderColumns

    var body: some View {
        switch columns {
        case .one:
            PageShape()
                .aspectRatio(0.72, contentMode: .fit)
        case .two:
            HStack(spacing: 0) {
                PageShape()
                PageShape()
            }
            .aspectRatio(1.44, contentMode: .fit)
        case .auto:
            HStack(spacing: 3) {
                PageShape()
                    .aspectRatio(0.72, contentMode: .fit)
                    .scaleEffect(0.8)
                Text("/")
                    .font(.system(size: 12, weight: .light))
                HStack(spacing: 0) {
                    PageShape()
                    PageShape()
                }
                .aspectRatio(1.44, contentMode: .fit)
                .scaleEffect(0.8)
            }
        }
    }

    /// The same drawing as a template image, for menus (which only show images).
    @MainActor
    static func menuImage(_ columns: ReaderColumns) -> UIImage {
        let renderer = ImageRenderer(content: PageLayoutIcon(columns: columns)
            .foregroundStyle(.black)
            .frame(width: columns == .auto ? 34 : 24, height: 18))
        renderer.scale = 3
        return (renderer.uiImage ?? UIImage()).withRenderingMode(.alwaysTemplate)
    }
}

/// One page: an outline with three lines of "text".
private struct PageShape: View {
    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let line = max(1, size.height * 0.06)
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: size.width * 0.08)
                    .strokeBorder(lineWidth: max(1, size.width * 0.07))
                VStack(alignment: .leading, spacing: size.height * 0.12) {
                    ForEach([0.62, 0.62, 0.42], id: \.self) { width in
                        Capsule()
                            .frame(width: size.width * width, height: line)
                    }
                }
                .padding(.top, size.height * 0.24)
                .padding(.leading, size.width * 0.19)
            }
        }
    }
}

/// The Page Layout choice in the Aa panel: three tiles, each a drawing with
/// its name under it.
struct PageLayoutPicker: View {
    @Binding var selection: ReaderColumns

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ReaderColumns.allCases) { columns in
                let selected = columns == selection
                Button {
                    selection = columns
                } label: {
                    VStack(spacing: 6) {
                        PageLayoutIcon(columns: columns)
                            .frame(height: 30)
                            .frame(maxWidth: .infinity)
                        Text(columns.label)
                            .font(.caption)
                    }
                    .padding(.vertical, 10)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(selected ? Color.accentColor.opacity(0.12) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 1.5 : 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(columns.menuLabel)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}
