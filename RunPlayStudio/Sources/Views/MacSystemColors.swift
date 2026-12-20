import SwiftUI

#if os(macOS)
import AppKit

/// macOS-only: AppKit supplies semantic system colors that SwiftUI does not name.
enum MacSystemColors {
    static let panel = Color(nsColor: .controlBackgroundColor)
    static let card = Color(nsColor: .underPageBackgroundColor)
    static let workspace = Color(nsColor: .windowBackgroundColor)
}
#else
enum MacSystemColors {
    static let panel = Color(.sRGB, white: 0.95, opacity: 1)
    static let card = Color(.sRGB, white: 0.97, opacity: 1)
    static let workspace = Color(.sRGB, white: 0.92, opacity: 1)
}
#endif
