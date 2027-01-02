// This host-only regression uses a unique key, never application/user settings.
import Foundation

@main
enum PiPSettingsDomainCheck {
    static func main() throws {
        let args = CommandLine.arguments
        if args.count >= 3 {
            let operation = args[1], key = args[2]
            let store = UserDefaults.standard
            switch operation {
            case "shadow":
                precondition(store.volatileDomain(forName: UserDefaults.argumentDomain)[key] != nil)
                precondition(store.bool(forKey: key))
                store.set(false, forKey: key)
                precondition(store.synchronize())
                precondition(store.bool(forKey: key), "Argument domain should still win")
            case "read-off":
                precondition(store.volatileDomain(forName: UserDefaults.argumentDomain)[key] == nil)
                precondition(store.object(forKey: key) != nil && !store.bool(forKey: key))
            case "write-on":
                store.set(true, forKey: key)
                precondition(store.synchronize() && store.bool(forKey: key))
            case "read-on":
                precondition(store.bool(forKey: key))
            case "cleanup":
                store.removeObject(forKey: key)
                precondition(store.synchronize())
            default:
                preconditionFailure("Invalid test operation")
            }
            return
        }

        let key = "test-trip-pip-" + UUID().uuidString
        let me = URL(fileURLWithPath: args[0]).standardizedFileURL
        #if os(Linux)
        let isolatedHome = FileManager.default.temporaryDirectory.appendingPathComponent(key, isDirectory: true)
        try FileManager.default.createDirectory(at: isolatedHome, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: isolatedHome) }
        #endif
        func run(_ operation: String, arguments: [String] = []) throws {
            let child = Process()
            #if os(Linux)
            var env = ProcessInfo.processInfo.environment
            env["HOME"] = isolatedHome.path
            env["XDG_CONFIG_HOME"] = isolatedHome.path
            child.environment = env
            #endif
            child.executableURL = me
            child.arguments = [operation, key] + arguments
            try child.run(); child.waitUntilExit()
            guard child.terminationReason == .exit && child.terminationStatus == 0 else {
                throw NSError(domain: "PiPSettingsDomainCheck", code: Int(child.terminationStatus))
            }
        }
        defer { try? run("cleanup") }
        try run("shadow", arguments: ["-" + key, "YES"])
        try run("read-off")
        try run("write-on")
        try run("read-on")
        print("PASS real argument shadow, writable preference and two independent process restores")
    }
}
