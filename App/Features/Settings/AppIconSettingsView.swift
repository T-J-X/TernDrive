import AppKit
import Foundation
import Observation
import SwiftUI

enum AppIconStyle: String, CaseIterable, Sendable, Identifiable {
    case teal, midnight, ice, copper, forest, purple
    var id: String { rawValue }
    var title: LocalizedStringResource {
        switch self {
        case .teal: "Teal"
        case .midnight: "Midnight"
        case .ice: "Ice"
        case .copper: "Copper"
        case .forest: "Forest"
        case .purple: "Purple"
        }
    }
}

private actor AppIconAssets {
    private nonisolated let queue = DispatchSerialQueue(label: "personal.macntfs.icon-assets", qos: .utility)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    func read() -> [AppIconStyle: Data] {
        var result: [AppIconStyle: Data] = [:]
        for style in AppIconStyle.allCases {
            guard let url = Bundle.main.url(forResource: style.rawValue, withExtension: "png", subdirectory: "AlternateAppIcons"),
                  let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= 8_388_608, let data = try? Data(contentsOf: url), data.count == size else { continue }
            result[style] = data
        }
        return result
    }
}

@MainActor @Observable
final class AppIconPreferences {
    static let shared = AppIconPreferences()
    private(set) var selected: AppIconStyle
    private(set) var images: [AppIconStyle: NSImage] = [:]
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let assets = AppIconAssets()
    private let preferenceKey = "TernDrive.AppIconStyle"

    private init() {
        selected = AppIconStyle(rawValue: UserDefaults.standard.string(forKey: "TernDrive.AppIconStyle") ?? "") ?? .teal
    }

    func load(applySavedChoice: Bool) {
        guard images.isEmpty, task == nil else { return }
        task = Task {
            let data = await assets.read()
            guard !Task.isCancelled else { return }
            images = data.compactMapValues { NSImage(data: $0) }
            if applySavedChoice { apply(selected) }
            task = nil
        }
    }

    func select(_ style: AppIconStyle) {
        guard images[style] != nil else { return }
        selected = style
        UserDefaults.standard.set(style.rawValue, forKey: preferenceKey)
        apply(style)
    }

    private func apply(_ style: AppIconStyle) {
        if style == .teal { NSApplication.shared.applicationIconImage = nil }
        else if let image = images[style] { NSApplication.shared.applicationIconImage = image }
    }

    func stop() { task?.cancel(); task = nil }
}

struct AppIconSettingsView: View {
    let isFixture: Bool
    private let model = AppIconPreferences.shared

    var body: some View {
        Section("App Icon") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88), spacing: 12)], spacing: 12) {
                ForEach(AppIconStyle.allCases) { style in
                    Button {
                        model.select(style)
                    } label: {
                        VStack(spacing: 6) {
                            if let image = model.images[style] {
                                Image(nsImage: image).resizable().scaledToFit().frame(width: 64, height: 64)
                            } else {
                                Image(systemName: "bird.fill").font(.system(size: 32)).frame(width: 64, height: 64)
                            }
                            HStack(spacing: 4) {
                                Text(style.title)
                                if model.selected == style { Image(systemName: "checkmark.circle.fill") }
                            }
                            .font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(8)
                        .background(model.selected == style ? Color.accentColor.opacity(0.12) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 10))
                        .contentShape(RoundedRectangle(cornerRadius: 10))
                    }
                    .buttonStyle(.plain)
                    .disabled(isFixture || model.images[style] == nil)
                    .accessibilityLabel(Text(style.title))
                    .accessibilityAddTraits(model.selected == style ? .isSelected : [])
                    .accessibilityIdentifier("settings.app-icon.\(style.rawValue)")
                }
            }
            Text("Your choice is remembered for the Dock and app switcher. Finder uses the installed teal icon.")
                .foregroundStyle(.secondary)
        }
        .task { model.load(applySavedChoice: !isFixture) }
    }
}
