import SwiftUI

/// On an iPad or a Mac window, keeps scrolling content in a comfortable reading column instead of
/// stretching it edge to edge. On an iPhone it changes nothing.
struct ReadableWidth: ViewModifier {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    var maxWidth: CGFloat = 760

    func body(content: Content) -> some View {
        if horizontalSizeClass == .regular {
            GeometryReader { proxy in
                content
                    .contentMargins(.horizontal, max(0, (proxy.size.width - maxWidth) / 2), for: .scrollContent)
            }
        } else {
            content
        }
    }
}

extension View {
    func readableWidth(_ maxWidth: CGFloat = 760) -> some View {
        modifier(ReadableWidth(maxWidth: maxWidth))
    }
}
