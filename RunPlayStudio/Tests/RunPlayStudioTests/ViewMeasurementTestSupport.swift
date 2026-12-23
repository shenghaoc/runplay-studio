import SwiftUI

/// The size SwiftUI lays `view` out at when offered `width` by `height`; `nil`
/// offers the view its ideal size. A view that cannot shrink to the offer
/// reports its minimum.
func layoutSize<V: View>(of view: V, width: CGFloat? = nil, height: CGFloat? = nil) -> CGSize {
    let renderer = ImageRenderer(content: view)
    renderer.proposedSize = ProposedViewSize(width: width, height: height)
    var size = CGSize.zero
    renderer.render { rendered, _ in size = rendered }
    return size
}
