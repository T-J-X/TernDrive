import AppKit
import InstallerCore

@main @MainActor final class InstallerApplication: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let flow = InstallerFlow(binding: EmbeddedPayload.binding, service: NativeInstallerService(bundleURL: Bundle.main.bundleURL))
    private var window: NSWindow!
    private let titleLabel = NSTextField(labelWithString: "Install TernDrive")
    private let detailLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let primary = NSButton(title: "Install", target: nil, action: nil)
    private let secondary = NSButton(title: "Cancel", target: nil, action: nil)
    private let logs = NSButton(title: "Show Log", target: nil, action: nil)
    private let review = NSButton(title: "Open TernDrive", target: nil, action: nil)
    private var task: Task<Void, Never>?

    static func main() {
        let application = NSApplication.shared
        let delegate = InstallerApplication()
        application.delegate = delegate
        application.setActivationPolicy(.regular)
        application.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let quit = NSMenuItem(title: "Quit Installer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let appMenu = NSMenu(); appMenu.addItem(quit)
        let rootItem = NSMenuItem(); rootItem.submenu = appMenu
        let menu = NSMenu(); menu.addItem(rootItem); NSApp.mainMenu = menu

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 440),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Install TernDrive"; window.delegate = self; window.isReleasedWhenClosed = false
        let icon = NSImageView()
        icon.image = NSImage(named: NSImage.applicationIconName)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityLabel("TernDrive")
        icon.widthAnchor.constraint(equalToConstant: 80).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 80).isActive = true
        titleLabel.font = .systemFont(ofSize: 24, weight: .semibold)
        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        detailLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 64).isActive = true
        progress.style = .bar; progress.isIndeterminate = true
        primary.bezelStyle = .rounded; primary.keyEquivalent = "\r"
        secondary.bezelStyle = .rounded; secondary.keyEquivalent = "\u{1b}"
        logs.bezelStyle = .rounded
        review.bezelStyle = .rounded
        primary.target = self; primary.action = #selector(primaryPressed)
        secondary.target = self; secondary.action = #selector(secondaryPressed)
        logs.target = self; logs.action = #selector(showLog)
        review.target = self; review.action = #selector(openForEject)
        let spacer = NSView(); spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let buttons = NSStackView(views: [logs, review, spacer, secondary, primary])
        buttons.orientation = .horizontal; buttons.spacing = 8
        let stack = NSStackView(views: [icon, titleLabel, detailLabel, progress, buttons])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 24),
            stack.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -24),
            detailLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            progress.widthAnchor.constraint(equalTo: stack.widthAnchor),
            buttons.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        flow.changed = { [weak self] in self?.render() }
        render(); window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate()
    }

    private func render() {
        titleLabel.stringValue = "Install TernDrive"
        primary.title = "Try Again"; primary.isHidden = flow.isBusy
        secondary.title = flow.isBusy ? "Cancel" : "Close"
        secondary.isEnabled = !flow.isBusy || flow.canCancel
        logs.isHidden = flow.logURL == nil
        review.isHidden = flow.phase != .needsEject || flow.isBusy
        progress.isHidden = !flow.isBusy
        if flow.isBusy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        switch flow.phase {
        case .ready:
            primary.title = "Install"
            let version = EmbeddedPayload.binding.map { " \($0.version) (\($0.build))" } ?? ""
            detailLabel.stringValue = "Install TernDrive\(version) and its filesystem providers. TernDrive will close normally. Eject its mounted drives first. macOS will ask for administrator approval."
        case .checking(let message): detailLabel.stringValue = message
        case .needsEject: detailLabel.stringValue = InstallerFailure.needsEject.message
        case .installing:
            titleLabel.stringValue = "Installing TernDrive"
            detailLabel.stringValue = "Approve the native macOS administrator dialog to continue. Once installation starts, let it finish."
        case .verifying:
            titleLabel.stringValue = "Checking the installation"
            detailLabel.stringValue = "Verifying the installed app and helper, then checking supported helper setup…"
        case .installed(let readiness, let attention):
            titleLabel.stringValue = "TernDrive is installed"
            primary.title = "Open TernDrive"
            let message: String
            switch readiness {
            case .ready: message = "The installed helper responded successfully. TernDrive is ready to open."
            case .approvalRequired: message = "Allow TernDrive in System Settings → General → Login Items & Extensions, then open TernDrive to check helper readiness."
            case .unavailable: message = "The app and providers are installed. Open TernDrive to review helper setup; the helper has not passed its readiness check."
            }
            detailLabel.stringValue = attention.map { message + "\n" + $0 } ?? message
        case .cancelled(let attention):
            titleLabel.stringValue = "Installation cancelled"
            detailLabel.stringValue = attention ?? "The package was not installed. You can try again when you are ready."
        case .failed(let message): titleLabel.stringValue = "Installation needs attention"; detailLabel.stringValue = message
        }
    }

    @objc private func primaryPressed() {
        guard !flow.isBusy else { return }
        if case .installed = flow.phase {
            task = Task { await flow.openInstalledApplication() }
        } else { task = Task { await flow.run() } }
    }
    @objc private func secondaryPressed() {
        if flow.isBusy { flow.cancelBeforeInstallation() } else { NSApp.terminate(nil) }
    }
    @objc private func showLog() {
        guard let url = flow.logURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
    @objc private func openForEject() { task = Task { await flow.openCurrentApplicationForEject() } }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if flow.isBusy { NSSound.beep(); return false }
        NSApp.terminate(nil); return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if flow.isBusy { NSSound.beep(); return .terminateCancel }
        return .terminateNow
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
