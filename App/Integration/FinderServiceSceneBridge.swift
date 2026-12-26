import AppKit
import SwiftUI

/// Keep the Finder entry point able to reopen the app after its window closes.
struct FinderServiceSceneBridge: ViewModifier {
    let lifetime: AppLifetime
    let session: AppSession
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            lifetime.showMainWindow = { openWindow(id: "main") }
            lifetime.attach(session)
        }
    }
}
