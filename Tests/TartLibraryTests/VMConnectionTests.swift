import XCTest
@testable import TartLibrary

final class VMConnectionTests: XCTestCase {
    func testClipboardFlagInspectionPreservesArgumentBoundariesAndIgnoresEnvironment() {
        let args = ["/path with spaces/tart", "run", "--no-clipboard", "vm with spaces"]
        let bytes = [UInt8(args.count), 0, 0, 0] + Array(("/path with spaces/tart\0\0" + args.joined(separator: "\0") + "\0TEST_VALUE=not-an-argument\0").utf8)
        XCTAssertEqual(VMRuntimeOptions.arguments(from: bytes), args)
        XCTAssertNil(VMRuntimeOptions.arguments(from: [1, 0, 0, 0, 65]))
    }

    func testScreenSharingAndSSHURLsForIPv4AndIPv6() throws {
        XCTAssertEqual(try VMConnection.url(address: "192.168.64.7").absoluteString, "vnc://192.168.64.7")
        XCTAssertEqual(try VMConnection.url(address: "192.168.64.7", username: "test-user").absoluteString,
                       "ssh://test-user@192.168.64.7")
        XCTAssertEqual(try VMConnection.url(address: "fd00::7").absoluteString, "vnc://[fd00::7]")
        XCTAssertEqual(try VMConnection.url(address: "fd00::7", username: "admin").absoluteString,
                       "ssh://admin@[fd00::7]")
    }

    func testConnectionInputCannotBecomeURLCredentialsPortsOrShellOptions() {
        for address in ["", "host.example", "127.0.0.1:5901", "127.0.0.1/path", "user@127.0.0.1", "127.0.0.1\nexample.com", "127.0.0.1\0example.com", "-oProxyCommand=bad"] {
            XCTAssertThrowsError(try VMConnection.url(address: address))
        }
        for username in ["", "-oProxyCommand=bad", "admin@host", "admin:password", "user name", "$(whoami)"] {
            XCTAssertThrowsError(try VMConnection.url(address: "192.168.64.7", username: username))
        }
    }

    func testIPDiscoveryUsesExactVMNameResolverAndBoundedWait() throws {
        let address = try VMConnection.address(name: "ci with spaces", resolver: "arp") { args in
            XCTAssertEqual(args, ["ip", "ci with spaces", "--resolver", "arp", "--wait", "5"])
            return CommandResult(arguments: args, output: "192.168.64.7\n", status: 0)
        }
        XCTAssertEqual(address, "192.168.64.7")
    }

    func testScreenSharingCheckReadsGuestListenersThroughTheAgent() {
        let header = "Active Internet connections (including servers)\nProto Recv-Q Send-Q  Local Address          Foreign Address        (state)\n"
        let sshOnly = header + """
        tcp4       0      0  *.22                   *.*                    LISTEN
        tcp6       0      0  *.22                   *.*                    LISTEN
        tcp4       0      0  192.168.65.30.49152    192.168.65.1.5900      ESTABLISHED
        tcp4       0      0  127.0.0.1.5900         *.*                    LISTEN
        tcp4       0      0  *.15900                *.*                    LISTEN
        """
        let sharing = sshOnly + "\ntcp6       0      0  *.5900                 *.*                    LISTEN\n"
        let linux = "tcp        0      0 0.0.0.0:5900            0.0.0.0:*               LISTEN\n"
        for (output, expected) in [(sshOnly, VMConnection.ScreenSharingStatus.off), (sharing, .on), (linux, .on)] {
            XCTAssertEqual(VMConnection.guestScreenSharing(name: "ci with spaces") { args in
                XCTAssertEqual(args, ["exec", "ci with spaces", "/usr/sbin/netstat", "-an", "-p", "tcp"])
                return CommandResult(arguments: args, output: output, status: 0)
            }, expected)
        }
    }

    func testScreenSharingCheckIsUnknownWithoutTheGuestAgent() {
        XCTAssertEqual(VMConnection.guestScreenSharing(name: "linux") {
            CommandResult(arguments: $0, output: "Error: failed to connect to the guest agent", status: 1)
        }, .unknown)
    }

    func testFailedOrMalformedIPDiscoveryIsActionable() {
        for (output, status) in [("192.168.64.7", Int32(1)), ("waiting for VM…", Int32(0)), ("", Int32(0))] {
            XCTAssertThrowsError(try VMConnection.address(name: "ci", resolver: "dhcp") {
                CommandResult(arguments: $0, output: output, status: status)
            })
        }
    }
}
