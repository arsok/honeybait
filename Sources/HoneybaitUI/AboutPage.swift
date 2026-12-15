import SwiftUI
import AppKit
import HoneybaitCore
import HoneybaitIPC

struct AboutPage: View {
    @State private var iconTaps = 0

    var body: some View {
        CenteredPage(horizontalPadding: 28, verticalPadding: 28) {
            VStack(spacing: 0) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 112, height: 112)
                    .modifier(IconWobble(trigger: iconTaps))
                    .modifier(IconHover())
                    .shadow(color: .black.opacity(0.28), radius: 12, y: 5)
                    .contentShape(Rectangle())
                    .onTapGesture { iconTaps += 1 }
                    .accessibilityHidden(true)
                Text("honeybait")
                    .font(.title.weight(.medium))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 16)
                Text("Leaves fake secret files around.\nIf some process opens one, you’ll know.")
                    .font(.title3)
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            .frame(maxWidth: 520)
        }
        // An inset, so on a short window the column moves up or scrolls and stays clear of the version line.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 5) {
                SelectableText("Version \(AboutInfo.version)", font: SelectableText.callout,
                               color: NSColor.secondaryLabelColor, alignment: .center, lines: 1)
                    .fixedSize()
                Text("·").font(.callout).foregroundStyle(HoneyAppearance.secondaryInk)
                    .accessibilityHidden(true)
                Link(destination: AboutInfo.repository) {
                    HStack(spacing: 2) {
                        Text("GitHub")
                        Image(systemName: "arrow.up.right").imageScale(.small).accessibilityHidden(true)
                    }
                }
                .font(.callout)
                .tint(HoneyAppearance.linkInk)
                .pointerStyle(.link)
                .help("github.com/arsok/honeybait")
                .accessibilityLabel("honeybait on GitHub")
            }
            .overlay(alignment: .top) {
                Text("Placing honeypots since 2026")
                    .font(.callout)
                    .foregroundStyle(HoneyAppearance.secondaryInk)
                    .fixedSize()
                    .alignmentGuide(.top) { d in d[.bottom] + AboutInfo.lineGap }
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            .padding(.bottom, 32)
            // The since line reaches 10 pt above the row, and 12 pt more stay clear.
            .padding(.top, 22)
        }
        .accessibilityIdentifier("honeybait.aboutPage")
    }
}

enum AboutInfo {
    /// SwiftUI previews run outside the app bundle and have no version.
    static let version: String = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "—"
    static let repository = URL(string: "https://github.com/arsok/honeybait")!
    static let lineGap: CGFloat = 3.5
}
