import Testing
@testable import TernDrive

struct FixtureLaunchChecks {
    @Test func ordinaryLaunchHasNoImplicitTestSession() {
        for args in [[], ["TernDrive", "-AppleLocale", "en_GB"], ["--helper-smoke"]] {
            let launch = FixtureLaunch(arguments: args)
            #expect(launch.name == nil)
            #expect(!launch.showControls)
            #expect(launch.windowSize == nil)
        }
    }

    @Test func layoutPresetsAlwaysRunInAnOfflineSession() {
        for value in [FixtureLaunch.WindowSize.minimum, .standard] {
            let args = ["--fixture-window-size=" + value.rawValue]
            let launch = FixtureLaunch(arguments: args)
            #expect(launch.name == "empty")
            #expect(launch.windowSize == value)
            #expect("\(value.width)x\(value.height)" == value.rawValue)
            #expect(FixtureLaunch(arguments: args + ["--fixture", "journeyHappy"]).name == "journeyHappy")
        }
        for flag in ["--fixture-window-size", "--fixture-window-size=", "--fixture-window-size=500x500"] {
            let launch = FixtureLaunch(arguments: [flag, "--helper-smoke"])
            #expect(launch.name == "empty")
            #expect(launch.windowSize == nil)
        }
    }

    @Test func uiAndPresentationHarnessesSelectTheSameFixture() {
        for args in [
            ["--ui-testing-fixtures", "--fixture", "journeyHappy"],
            ["--ui-test-fixture", "journeyHappy"],
            ["checks", "--fixture", "journeyHappy"],
            ["--fixture=journeyHappy", "--fixture", "selectionHappy"],
        ] {
            #expect(FixtureLaunch(arguments: args).name == "journeyHappy")
        }
    }

    @Test func malformedFixtureIntentAlwaysRemainsOffline() {
        for args in [
            ["--ui-testing-fixtures"], ["--ui-test-fixture"], ["--fixture"], ["--fixture="],
            ["--fixture", "--helper-smoke"], ["--fixture", "--fixture", "selectionHappy"],
            ["--fixture", "../not-a-fixture"], ["--polish-fixture-launch-diagnostic"],
            ["--ui-test-fixtures"], ["--ui-testing-fixture"], ["--show-fixture-controls"],
            ["--polish-history-ux-fixture"],
            ["--fixture", String(repeating: "x", count: 97)],
        ] {
            #expect(FixtureLaunch(arguments: args).name == "empty")
        }
    }

    @Test func mixedDiagnosticFlagsCannotStartAnOrdinarySession() {
        let mixed = FixtureLaunch(arguments: ["--helper-smoke", "--ui-testing-fixtures", "--fixture", "empty"])
        #expect(mixed.name == "empty")
        #expect(!mixed.showControls)
        let controls = FixtureLaunch(arguments: ["--show-fixture-controls", "--fixture", "analysisQuit"])
        #expect(controls.showControls)
        #expect(controls.name == "analysisQuit")
    }
}
