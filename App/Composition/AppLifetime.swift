import AppKit

@MainActor
final class AppLifetime: NSObject, NSApplicationDelegate {
    var session: AppSession?
    private var terminationTask: Task<Void, Never>?
    private var diagnosticTask: Task<Void, Never>?
    private var diagnosticFinished = false
    private var finderService: FinderFormatService?
    var showMainWindow: (() -> Void)?

    func attach(_ session: AppSession) {
        self.session = session
        session.start()
        if !session.isFixture, !HelperSmoke.isRequested { AppIconPreferences.shared.load(applySavedChoice: true) }
        guard finderService == nil, !session.isFixture, !HelperSmoke.isRequested else { return }
        let service = FinderFormatService { [weak self, weak session] result in
            guard let self, let session else { return }
            session.selection = .operations
            self.showMainWindow?()
            NSApplication.shared.activate()
            session.operations.receiveFinderRequest(result)
        }
        finderService = service
        NSApplication.shared.servicesProvider = service
        NSUpdateDynamicServices()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard HelperSmoke.isRequested else { return }
        diagnosticTask = Task {
            _ = await HelperSmoke.runIfRequested()
            diagnosticFinished = true
            diagnosticTask = nil
            NSApplication.shared.terminate(nil)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if HelperSmoke.isRequested { return diagnosticFinished ? .terminateNow : .terminateCancel }
        guard let session else { return .terminateNow }
        guard terminationTask == nil else { return .terminateLater }
        finderService?.stop()
        AppIconPreferences.shared.stop()
        NSApplication.shared.servicesProvider = nil
        terminationTask = Task {
            await session.prepareToQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
