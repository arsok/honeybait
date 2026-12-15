import Foundation

/// Opens centred in the visible area every time, since AppKit's own centring sits a little high.
enum HoneybaitWindow {
    static let openingSize = CGSize(width: 1000, height: 560)
    static let minimumSize = CGSize(width: 1000, height: 500)
    /// Keeps the window clear of the Dock on a small screen.
    static let screenShare: CGFloat = 0.9
    static func fittedSize(in visible: CGSize) -> CGSize {
        let width: CGFloat = max(minimumSize.width, min(openingSize.width, visible.width * screenShare))
        let height: CGFloat = max(minimumSize.height, min(openingSize.height, visible.height * screenShare))
        return CGSize(width: width, height: height)
    }
}
