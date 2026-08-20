import Foundation

@main
enum LicenseOnlineCheck {
    static func main() async {
        guard [2, 4].contains(CommandLine.arguments.count) else {
            FileHandle.standardError.write(Data("Cách dùng: LicenseOnlineCheck <key> [--expect-revoked <device-id>]\n".utf8))
            Foundation.exit(2)
        }

        let expectsRevoked = CommandLine.arguments.count == 4
            && CommandLine.arguments[2] == "--expect-revoked"
        if expectsRevoked {
            UserDefaults.standard.set(
                CommandLine.arguments[3],
                forKey: "vn.local.xepanha3.device-id"
            )
        }

        do {
            let session = try await LicenseManager.shared.activate(key: CommandLine.arguments[1])
            if expectsRevoked {
                FileHandle.standardError.write(Data("LICENSE_REVOKED_CHECK_FAILED thiết bị bị gỡ vẫn đăng nhập được\n".utf8))
                Foundation.exit(1)
            }
            print(
                "LICENSE_ONLINE_CHECK_OK " +
                "customer=\(session.record.customerName) " +
                "device=\(session.deviceName) " +
                "limit=\(session.record.maxMachines)"
            )
        } catch LicenseError.deviceRemoved where expectsRevoked {
            print("LICENSE_REVOKED_CHECK_OK device=\(CommandLine.arguments[3])")
        } catch {
            FileHandle.standardError.write(Data("LICENSE_ONLINE_CHECK_FAILED \(error.localizedDescription)\n".utf8))
            Foundation.exit(1)
        }
    }
}
