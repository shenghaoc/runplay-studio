import SwiftUI

/// Icon for the label of a borderless `Menu` that carries its own
/// accessibility label, even one that repeats the visible title.
///
/// With such a label, macOS describes the menu button by its icon, and for an
/// `Image(systemName:)` it speaks the symbol's name ("Paint palette") after the
/// label. `accessibilityHidden(true)`, `accessibilityLabel` and the label
/// styles do not change that. A symbol drawn into an image has no name to
/// speak. Toolbar menus and menus without their own accessibility label are
/// not affected and use a plain `systemImage`.
enum DecorativeMenuSymbol {
    /// Fits the symbols in use at the body size a menu button draws them.
    private static let size = CGSize(width: 18, height: 16)

    static func image(systemName: String) -> Image {
        Image(size: size, label: Text(verbatim: "")) { context in
            var symbol = context.resolve(Image(systemName: systemName))
            // Opaque, because the button tints the image as a template.
            symbol.shading = .color(.black)
            context.draw(symbol, at: CGPoint(x: size.width / 2, y: size.height / 2))
        }
        .renderingMode(.template)
    }
}
