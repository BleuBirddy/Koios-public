import UIKit

extension UIView {
    /// Adds `content` full height but only as wide as the safe area, so book
    /// pages stay clear of whatever sits at the left or right edge: the
    /// camera, clock and Wi-Fi column down the side of a closed iPhone Duo,
    /// or the Dynamic Island on an iPhone held sideways. This view's own
    /// background fills the strip beside the page.
    ///
    /// Top and bottom are left to the reader: Readium keeps EPUB text clear
    /// of the status bar and home indicator itself, but it ignores left and
    /// right insets, and comic and PDF pages are meant to run under the
    /// reader's floating bars.
    ///
    /// Constraints rather than a frame read once, because the inset changes
    /// at any time: folding or unfolding a Duo, or turning a phone.
    func addSubviewInsideHorizontalSafeArea(_ content: UIView) {
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor),
        ])
    }
}
