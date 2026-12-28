import SwiftUI
import AppKit

@main
enum TernDriveEntry {
    @MainActor
    static func main() {
        if HelperSmoke.isRequested {
            let application = NSApplication.shared
            let delegate = AppLifetime()
            application.delegate = delegate
            application.setActivationPolicy(.accessory)
            withExtendedLifetime(delegate) { application.run() }
        } else {
            TernDriveApp.main()
        }
    }
}

struct TernDriveApp: App {
    @State private var session = AppSession()
    @NSApplicationDelegateAdaptor(AppLifetime.self) private var lifetime
    private var fixtureWidth: CGFloat? { session.fixtureWindowSize.map { CGFloat($0.width) } }
    private var fixtureHeight: CGFloat? { session.fixtureWindowSize.map { CGFloat($0.height) } }

    var body: some Scene {
        Window("TernDrive", id: "main") {
            WorkspaceView(session: session)
                .frame(minWidth: 880, minHeight: 600)
                .frame(width: fixtureWidth, height: fixtureHeight)
                .modifier(FinderServiceSceneBridge(lifetime: lifetime, session: session))
                .alert("Update Available", isPresented: Binding(
                    get: { session.updater.showUpdateAlert },
                    set: { session.updater.showUpdateAlert = $0 }
                )) {
                    if session.updater.homebrewCommand != nil {
                        Button("Copy Command") { session.updater.copyHomebrewCommand() }
                        Button("OK", role: .cancel) {}
                    } else if session.updater.releasePage != nil {
                        Button("View Releases") { session.updater.openReleaseOrDownload() }
                        Button("Later", role: .cancel) {}
                    } else {
                        Button("OK", role: .cancel) {}
                    }
                } message: {
                    if let update = session.updater.availableUpdate {
                        if session.updater.isHomebrewManaged {
                            Text("Version \(update.shortVersionString) (Build \(update.version)) is available.\n\nTernDrive is installed via Homebrew. Run `brew upgrade --cask terndrive` in Terminal to upgrade.")
                        } else {
                            Text("The update feed lists version \(update.shortVersionString) (build \(update.version)). Review it on the releases page.")
                        }
                    } else {
                        Text(session.updater.statusMessage ?? "Check for updates again to refresh this result.")
                    }
                }
        }
        .windowToolbarStyle(.unified)
        .defaultSize(width: fixtureWidth ?? 1100, height: fixtureHeight ?? 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { session.checkForUpdates() }
                    .disabled(!session.updater.hasConfiguredUpdates || session.updater.isCheckingForUpdates)
            }
            WorkspaceCommands(session: session)
        }

        Settings {
            ProviderSettingsView(isFixture: session.isFixture, operations: session.operations, existingMounts: session.existingMounts,
                nativeOperationUnavailableReason: session.nativeOperationUnavailableReason, updater: session.updater)
                .frame(minWidth: 520, minHeight: 360)
        }
        MenuBarExtra {
            MenuBarPanel(session: session)
                .modifier(FinderServiceSceneBridge(lifetime: lifetime, session: session))
        } label: {
            Label("TernDrive", systemImage: "externaldrive")
                .accessibilityLabel("TernDrive")
                .accessibilityIdentifier("menubar.status-item")
                .modifier(FinderServiceSceneBridge(lifetime: lifetime, session: session))
        }
        .menuBarExtraStyle(.window)
    }
}

/// Native menu commands share the same admission as the window and reopen it when necessary.
private struct WorkspaceCommands: Commands {
    let session: AppSession
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandMenu("Drives") {
            Button("Show Drives", systemImage: "externaldrive") { show(nil) }
                .keyboardShortcut("1")
            Button("Existing Volumes…", systemImage: "externaldrive.badge.plus") { show(.existingMounts) }
                .keyboardShortcut("5")
            Divider()
            Button("Open Selected Volume in Finder", systemImage: "folder") {
                show(session.selection)
                if let volume = session.selectedVolume { session.openVolumeInFinder(volume.id) }
            }
            .disabled(!session.canOpenSelectedVolumeInFinder)
            Button("Copy Files to Selected Volume…", systemImage: "doc.on.doc") {
                show(session.selection)
                session.chooseSourcesForSelectedVolume()
            }
            .disabled(!session.canCopyToSelectedVolume)
            .help(String(localized: session.selectedCopyReadiness.message))
            Divider()
            Button("Mount Read-Only", systemImage: "lock.shield") {
                show(session.selection)
                session.reviewVolumeOperation(.mountReadOnly)
            }
            .disabled(!session.canMountSelectedVolume(access: .readOnly))
            Button("Mount Writable", systemImage: "externaldrive.badge.checkmark") {
                show(session.selection)
                session.reviewVolumeOperation(.mountWritable)
            }
            .disabled(!session.canMountSelectedVolume(access: .readWrite))
            Button("Unmount Volume…", systemImage: "eject") {
                show(session.selection)
                session.reviewVolumeOperation(.unmount)
            }
            .disabled(!session.canUnmountSelectedVolume)
            Divider()
            Button("Review Format…", systemImage: "externaldrive.badge.gearshape") {
                show(session.selection)
                session.reviewSelectedDevice()
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(!session.canReviewSelectedDevice)
            Button("Eject Device…", systemImage: "eject.fill") {
                show(session.selection)
                session.reviewEject()
            }
            .keyboardShortcut("e")
            .disabled(!session.canEjectSelectedDevice)
        }
        CommandMenu("Tools") {
            Button("Bootable USB", systemImage: "externaldrive.badge.plus") { show(.bootMedia) }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Drive Rules", systemImage: "slider.horizontal.3") { show(.driveRules) }
            Button("Drive Health", systemImage: "heart.text.square") { show(.driveHealth) }
                .keyboardShortcut("6")
            Button("Backups", systemImage: "externaldrive.badge.timemachine") { show(.backups) }
                .keyboardShortcut("7")
            Button("Analyze Storage", systemImage: "chart.pie") { show(.storageAnalysis) }
                .keyboardShortcut("8")
            Button("Unlock BitLocker", systemImage: "lock.open") { show(.bitlocker) }
                .keyboardShortcut("9")
            Button("Recover Files", systemImage: "arrow.counterclockwise.circle") { show(.recovery) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Disk Operations", systemImage: "externaldrive.badge.gearshape") { show(.operations) }
                .keyboardShortcut("4")
            Button("Transfers", systemImage: "doc.on.doc") { show(.transfers) }
                .keyboardShortcut("3")
            Button("Providers", systemImage: "externaldrive.badge.checkmark") { show(.providers) }
        }
        CommandGroup(after: .windowList) {
            Divider()
            Button("Open TernDrive") { show(session.selection) }
                .keyboardShortcut("o")
            Button("Activity", systemImage: "clock") { show(.activity) }
                .keyboardShortcut("2")
        }
    }

    private func show(_ selection: SidebarSelection?) {
        session.selection = selection
        openWindow(id: "main")
        NSApplication.shared.activate()
    }
}
