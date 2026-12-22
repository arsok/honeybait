import SwiftUI
import AppKit
import HoneybaitCore
import HoneybaitIPC

#if DEBUG

/// A fresh model, without starting the delegate, database or background service.
@MainActor private struct HoneybaitPreview: View {
    @StateObject private var model: AppModel

    private let previewWidth: CGFloat
    private let previewHeight: CGFloat
    init(section: SectionName, configured: Bool = false, awaitingAccess: Bool = false,
         populated: Bool = false, showDetails: Bool = false, warning: Bool = false,
         width: CGFloat = 1000, height: CGFloat = 560) {
        previewWidth = width
        previewHeight = height
        let model = AppModel()
        model.section = section
        model.markPreviewStarted(connected: configured || awaitingAccess)
        if !configured {
            model.background = .notRegistered
            model.notifications = .notRequested
            model.phase = .unavailable
        }
        if awaitingAccess {
            model.background = .granted
            model.fda = .denied
            model.phase = .fda
        }
        if configured {
            model.background = .granted
            model.fda = .granted
            model.notifications = .granted
            model.phase = .monitoring
        }
        if populated {
            model.data = Snapshot.designPreview
            if showDetails { model.selectActivity(model.data.events.first?.id) }
            if warning { model.showPreviewWarning(model.data.events.first?.id) }
        }
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        RootView(model: model)
            .frame(width: previewWidth, height: previewHeight)
    }
}

#Preview("Activity — event details, minimum width") {
    HoneybaitPreview(section: .activity, configured: true, populated: true, showDetails: true, width: 1000)
}
#Preview("Activity — event details, light") {
    HoneybaitPreview(section: .activity, configured: true, populated: true, showDetails: true)
        .preferredColorScheme(.light)
}
#Preview("Honeypots — populated") {
    HoneybaitPreview(section: .pots, configured: true, populated: true)
}

#Preview("Activity — setup") {
    HoneybaitPreview(section: .activity)
}
#Preview("About — during setup") {
    HoneybaitPreview(section: .about)
}
#Preview("Activity — Full Disk Access") {
    HoneybaitPreview(section: .activity, awaitingAccess: true)
}
#Preview("Activity — Setup complete") {
    HoneybaitPreview(section: .activity, configured: true)
}
#Preview("Activity — complete, wide") {
    HoneybaitPreview(section: .activity, configured: true, width: 1400, height: 800)
}
#Preview("Activity — complete, minimum window") {
    HoneybaitPreview(section: .activity, configured: true, width: 1000, height: 500)
}
#Preview("Activity — initial, light") {
    HoneybaitPreview(section: .activity, width: 1000).preferredColorScheme(.light)
}
#Preview("Monitor control — setup") {
    MonitorFooter(presentation: MonitorFooterPresentation(initialCheck: false,
        configured: false, transitioning: false, retrying: false, displayedPaused: false,
        verified: false, pausedVerified: false, canPause: false, canResume: false), perform: {})
        .padding(12).frame(width: 300)
}
#Preview("Monitor control — minimum sidebar") {
    VStack(spacing: 24) {
        ForEach([false, true], id: \.self) { paused in
            MonitorFooter(presentation: MonitorFooterPresentation(initialCheck: false,
                configured: true, transitioning: false, retrying: false, displayedPaused: paused,
                verified: !paused, pausedVerified: paused, canPause: !paused, canResume: paused), perform: {})
        }
    }
    .padding(12).frame(width: 300)
}
#Preview("Honeypots — waiting for setup") {
    HoneybaitPreview(section: .pots, populated: true)
}
#Preview("Add Honeypot") {
    AddSheet(model: AppModel(), dismiss: {})
}
#Preview("Unexpected access warning") {
    UnexpectedAccessWarning(event: Snapshot.designPreview.events[0], waiting: 2, review: {}, dismiss: {})
        .frame(width: 1000)
        .honeyWindowSurface()
}
#Preview("Activity — warning, minimum width") {
    HoneybaitPreview(section: .activity, configured: true, populated: true, showDetails: true, warning: true,
                     width: 1000, height: 500)
}
#endif
