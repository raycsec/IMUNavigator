import Foundation

nonisolated func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey:key,value:key,table:nil)
}

nonisolated func LF(_ key: String,_ arguments: CVarArg...) -> String {
    String(format:L(key),arguments:arguments)
}
