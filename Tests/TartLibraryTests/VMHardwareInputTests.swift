import XCTest
@testable import TartLibrary

final class VMHardwareInputTests: XCTestCase {
    func testHardwareCommandKeepsMemoryInMegabytesAndVMNameAsOneArgument() {
        let input = VMHardwareInput(cpu: "4", memory: "4096", display: "1920x1080")
        XCTAssertNil(input.validationMessage)
        XCTAssertEqual(input.arguments(for: "My CI VM"),
                       ["set", "My CI VM", "--cpu", "4", "--memory", "4096", "--display", "1920x1080"])
    }

    func testInvalidResourcesCannotSubmitACommand() {
        for input in [
            VMHardwareInput(cpu: "0", memory: "4096", display: "1920x1080"),
            VMHardwareInput(cpu: "2.5", memory: "4096", display: "1920x1080"),
            VMHardwareInput(cpu: "4", memory: "-1", display: "1920x1080"),
            VMHardwareInput(cpu: "4", memory: "999999999999999999999", display: "1920x1080"),
            VMHardwareInput(cpu: "4", memory: "", display: "1920x1080"),
            VMHardwareInput(cpu: "4", memory: "4096", display: "0x1080"),
            VMHardwareInput(cpu: "4", memory: "4096", display: "1920x0"),
            VMHardwareInput(cpu: "4", memory: "4096", display: "HD")
        ] {
            XCTAssertNotNil(input.validationMessage)
            XCTAssertNil(input.arguments(for: "test"))
        }
    }

    func testDisplayUnitsAcceptedByTartRemainAvailable() {
        for display in ["1280x800", "1280x800pt", "2560x1600px"] {
            XCTAssertNotNil(VMHardwareInput(cpu: "4", memory: "4096", display: display).arguments(for: "test"))
        }
    }
}
