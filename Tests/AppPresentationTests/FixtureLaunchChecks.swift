import Testing
@testable import TernDrive

struct FixtureLaunchChecks {
    @Test func ordinaryLaunchHasNoImplicitTestSession() {
        for args in [[], ["TernDrive", "-AppleLocale", "en_GB"], ["--helper-smoke"]] {
            let launch = FixtureLaunch(arguments: args)
            #expect(launch.name == nil)
            #expect(!launch.showControls)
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
