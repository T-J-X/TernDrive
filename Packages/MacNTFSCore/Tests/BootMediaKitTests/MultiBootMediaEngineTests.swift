import BootMediaKit
import Foundation
import Testing

@Test func testMultiBootLayoutCalculation() {
    let diskSize: UInt64 = 32 * 1024 * 1024 * 1024 // 32 GiB
    let layout = MultiBootMediaEngine.calculateLayout(diskSizeBytes: diskSize, sectorSize: 512)

    #expect(layout != nil)
    #expect(layout?.espStartSector == 2048)
    #expect(layout?.espSizeBytes == 32 * 1024 * 1024)
    #expect(layout?.dataStartSector == 2048 + (32 * 1024 * 1024 / 512))
    #expect(layout?.dataSizeBytes ?? 0 > 31 * 1024 * 1024 * 1024)

    // Refuses drives smaller than 1 GiB
    #expect(MultiBootMediaEngine.calculateLayout(diskSizeBytes: 500 * 1024 * 1024) == nil)
}

@Test func testGrubConfigGeneration() {
    let isos = [
        MultiBootMediaEngine.ISOEntry(fileName: "ubuntu-24.04-desktop-amd64.iso", displayName: "Ubuntu 24.04 LTS"),
        MultiBootMediaEngine.ISOEntry(fileName: "Win11_24H2_English_x64.iso", displayName: "Windows 11 24H2"),
        MultiBootMediaEngine.ISOEntry(fileName: "archlinux-x86_64.iso", displayName: "Arch Linux")
    ]

    let config = MultiBootMediaEngine.generateGrubConfig(isoEntries: isos, themeTitle: "TernDrive Multi-Boot", timeoutSeconds: 15)

    #expect(config.contains("set timeout=15"))
    #expect(config.contains("=== TernDrive Multi-Boot ==="))
    #expect(config.contains("insmod loopback"))
    #expect(config.contains("menuentry \"Boot Ubuntu 24.04 LTS\""))
    #expect(config.contains("iso-scan/filename=$isofile"))
    #expect(config.contains("menuentry \"Boot Windows 11 24H2\""))
    #expect(config.contains("chainloader (loop)/efi/boot/bootx64.efi"))
    #expect(config.contains("menuentry \"Boot Arch Linux\""))
    #expect(config.contains("menuentry \"System: Reboot Computer\""))
    #expect(config.contains("menuentry \"System: Power Off\""))
}

@Test func testWindows11BypassAutomation() {
    let reg = MultiBootMediaEngine.generateWindows11BypassReg(bypasses: .allBypasses)
    #expect(reg.contains("\"BypassTPMCheck\"=dword:00000001"))
    #expect(reg.contains("\"BypassSecureBootCheck\"=dword:00000001"))
    #expect(reg.contains("\"BypassRAMCheck\"=dword:00000001"))
    #expect(reg.contains("\"BypassStorageCheck\"=dword:00000001"))
    #expect(reg.contains("\"BypassCPUCheck\"=dword:00000001"))
    #expect(reg.contains("\"BypassNRO\"=dword:00000001"))

    let json = MultiBootMediaEngine.generateVentoyJSON(bypasses: .allBypasses)
    #expect(json.contains("\"VTOY_WIN11_BYPASS_CHECK\": 1"))
    #expect(json.contains("\"VTOY_WIN11_BYPASS_NRO\": 1"))
}
