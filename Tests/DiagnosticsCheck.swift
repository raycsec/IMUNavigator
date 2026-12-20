import Foundation

@main struct DiagnosticsCheck {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        defer { try? FileManager.default.removeItem(at:root) }
        let logs = Diagnostics(folder:root)
        logs.begin(UUID())
        logs.event("record.start",sync:true)
        logs.event("background")
        logs.event("foreground",sync:true)
        logs.begin(UUID())
        let payload = String(repeating:"0",count:2048)
        for i in 0..<12500 {
            logs.event("sample",["i":String(i),"test":payload])
        }
        print("LOG CAP",await logs.summary())
        let files = try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)
        let size = try files.reduce(0) { $0 + (try Data(contentsOf:$1)).count }
        precondition(size <= 24*1024*1024 && size > 22*1024*1024)
        logs.begin(UUID())
        logs.event("record.stop",sync:true)
        for all in [false,true] {
            let archive = try await logs.export(all:all)
            let data = try Data(contentsOf:archive)
            precondition(data.prefix(2)==Data([80,75]))
            print("ZIP",all,data.count)
            try FileManager.default.removeItem(at:archive)
        }
        print("LOG CLEAR",await logs.summary(clear:true))
        let rest = try FileManager.default.contentsOfDirectory(atPath:root.path)
        precondition(rest.isEmpty)
    }
}
