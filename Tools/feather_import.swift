import Foundation
import CryptoKit
import UIKit

@main
enum ImportCheck {
    private static let fm = FileManager.default

    static func main() throws {
        Zip.addCustomFileExtension("ipa")
        let urls = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath:$0) }
        precondition(urls.count==3)
        let previous = try inspect(urls[0], expected:"4.2.1")
        let current = try inspect(urls[1], expected:"4.2.2")
        let stored = try inspect(urls[2], expected:"4.2.2")
        precondition(previous.keys.sorted()==current.keys.sorted())
        precondition(current==stored)
        print("PASS equal SHA256 for all \(stored.count) extracted files")
    }

    private static func inspect(_ ipa: URL, expected: String) throws -> [String:Data] {
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let work = root.appendingPathComponent("Import",isDirectory:true)
        let library = root.appendingPathComponent("Unsigned",isDirectory:true)
        try fm.createDirectory(at:work,withIntermediateDirectories:true)
        defer { try? fm.removeItem(at:root) }
        try fm.createDirectory(at:library,withIntermediateDirectories:true)
        let local = work.appendingPathComponent(ipa.lastPathComponent)
        try fm.copyItem(at:ipa,to:local)
        var progress = 0.0
        try Zip.unzipFile(local,destination:work,overwrite:true,password:nil,progress:{ progress = $0 })
        precondition(progress==1)
        let imported = library.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fm.moveItem(at:work.appendingPathComponent("Payload"),to:imported)
        try fm.removeItem(at:work)
        let apps = try fm.contentsOfDirectory(at:imported,includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
            .filter { $0.pathExtension=="app" }
        precondition(apps.count==1)
        let path = apps[0]
        guard let bundle = Bundle(url:path),
              let name = (bundle.object(forInfoDictionaryKey:"CFBundleDisplayName")
                          ?? bundle.object(forInfoDictionaryKey:"CFBundleName")) as? String,
              let version = bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String,
              let icons = bundle.object(forInfoDictionaryKey:"CFBundleIcons") as? [String:Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String:Any],
              let icon = (primary["CFBundleIconFiles"] as? [String])?.last else {
            fatalError("Missing bundle metadata")
        }
        precondition(!name.isEmpty && bundle.bundleIdentifier=="com.raysec.IMUNavigator" && version==expected)
        let png = path.appendingPathComponent(icon+"@2x.png")
        precondition(UIImage(contentsOfFile:png.path) != nil)
        let widget = path.appendingPathComponent("PlugIns/INSLiveActivityExtension.appex",isDirectory:true)
        precondition(Bundle(url:widget)?.bundleIdentifier=="com.raysec.IMUNavigator.INSLiveActivity")
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        let files = fm.enumerator(at:path,includingPropertiesForKeys:Array(keys))!
        var hashes = [String:Data]()
        for case let file as URL in files {
            if try file.resourceValues(forKeys:keys).isRegularFile != true { continue }
            let relative = file.pathComponents.dropFirst(path.pathComponents.count).joined(separator:"/")
            hashes[relative] = Data(SHA256.hash(data:try Data(contentsOf:file,options:.mappedIfSafe)))
        }
        precondition(hashes.count==31 && hashes["IMUNavigator"] != nil)
        print("PASS Zip 2.1.2 copy, extract, move, app, bundle, icon, extension",ipa.lastPathComponent,name,version,hashes.count)
        return hashes
    }
}
