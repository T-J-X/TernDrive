import Testing
@testable import FilesystemProviders

@Suite("NTFS mount label boundary")
struct NTFSMountLabelTests {
    @Test(arguments: ["TernDrive", "MEDIA BACKUP", "Café", "資料", "Photos 🦆",
                      "--allow_other", "name=value", "$(whoami)", "`whoami`",
                      String(repeating: "a", count: 32), String(repeating: "🦆", count: 16)])
    func preservesReviewedLabelExactly(_ label: String) throws {
        #expect(try NTFSMountLabel(label).rawValue == label)
    }

    @Test(arguments: ["", "Data,allow_other", "Data,volname=Other", "../Data", "A\\B",
                      "A:B", "A*B", "A?B", "A\"B", "A<B", "A>B", "A|B", "A\0B",
                      "A\nB", "A\rB", "A\tB", "A\u{7f}B", "A\u{85}B", "A\u{9f}B",
                      String(repeating: "a", count: 33), String(repeating: "🦆", count: 17)])
    func refusesInjectionAndInvalidLabels(_ label: String) {
        #expect(throws: NTFSCommandPolicyError.invalidLabel) { try NTFSMountLabel(label) }
    }

    @Test func countsUTF16UnitsRatherThanDisplayedCharacters() throws {
        let sixteenDecomposed = String(repeating: "e\u{301}", count: 16)
        #expect(try NTFSMountLabel(sixteenDecomposed).rawValue == sixteenDecomposed)
        #expect(throws: NTFSCommandPolicyError.invalidLabel) {
            try NTFSMountLabel(sixteenDecomposed + "e\u{301}")
        }
    }
}
