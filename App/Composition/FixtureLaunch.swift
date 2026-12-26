/// Resolve test intent before any smoke, service, discovery or toolchain path.
/// A missing value must never turn a fixture request into a real session.
struct FixtureLaunch: Equatable, Sendable {
    enum WindowSize: String, Sendable {
        case minimum = "880x600", standard = "1100x740"
        var width: Int { self == .minimum ? 880 : 1100 }
        var height: Int { self == .minimum ? 600 : 740 }
    }
    let name: String?
    let showControls: Bool
    let windowSize: WindowSize?

    init(arguments: [String]) {
        let selectors = ["--fixture", "--ui-test-fixture"]
        let guards: Set<String> = [
            "--ui-testing-fixtures", "--ui-test-fixtures", "--ui-testing-fixture",
            "--polish-fixture-launch-diagnostic", "--polish-history-ux-fixture", "--show-fixture-controls",
        ]
        var requested = false
        var first: String?
        var size: WindowSize?
        for index in arguments.indices {
            let argument = arguments[index]
            let fields = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let flag = fields.first.map(String.init) else { continue }
            if flag == "--fixture-window-size" {
                requested = true
                if fields.count == 2 { size = WindowSize(rawValue: String(fields[1])) }
                continue
            }
            if guards.contains(flag) { requested = true }
            guard selectors.contains(flag) else { continue }
            requested = true
            guard first == nil else { continue }
            let value = fields.count == 2 ? String(fields[1]) :
                arguments.indices.contains(index + 1) ? arguments[index + 1] : ""
            // The diagnostics observe duplicate flags without changing the first selection.
            let valid = (1...96).contains(value.utf8.count) && value.utf8.allSatisfy {
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
            }
            first = valid ? value : "empty"
        }
        name = requested ? first ?? "empty" : nil
        showControls = requested && arguments.contains("--show-fixture-controls")
        windowSize = size
    }
}
