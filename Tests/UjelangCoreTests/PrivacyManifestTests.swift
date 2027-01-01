import Foundation
import Testing

/// Every target's privacy manifest names the system functions with a "required reason" that its code uses. All four
/// contain UjelangCore, which sorts damaged files by their creation date.
@Suite("Privacy manifests")
struct PrivacyManifestTests {
    private struct Manifest: Decodable {
        struct AccessedAPI: Decodable {
            let NSPrivacyAccessedAPIType: String
            let NSPrivacyAccessedAPITypeReasons: [String]
        }

        let NSPrivacyTracking: Bool
        let NSPrivacyCollectedDataTypes: [String]
        let NSPrivacyAccessedAPITypes: [AccessedAPI]
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Apple's list ("Describing use of required reason API"), as whole words.
    private static let names = [
        "FileTimestamp": #"creationDate(Key)?|modificationDate|fileModificationDate|contentModificationDate(Key)?|f?getattrlist(at|bulk)?|[fl]?stat|fstatat"#,
        "SystemBootTime": "systemUptime|mach_absolute_time",
        "DiskSpace": #"volumeAvailableCapacity\w*|volumeTotalCapacity\w*|systemFreeSize|systemSize|f?statv?fs"#,
        "ActiveKeyboards": "activeInputModes",
        // SwiftUI's wrapper stores in the same place.
        "UserDefaults": "UserDefaults|NSUserDefaults|AppStorage",
    ]

    /// The categories whose names the code uses, outside of comments.
    private static func categories(in code: String) -> Set<String> {
        // The slashes of an address in a string are no comment.
        let code = code.replacingOccurrences(of: #"(?<!:)//[^\n]*"#, with: "", options: .regularExpression)
        return Set(names.filter { code.range(of: "\\b(\($0.value))\\b", options: .regularExpression) != nil }.keys)
    }

    /// The target's own source paths in `project.yml`, and the package that every target contains.
    private static func sources(of target: String) throws -> [URL] {
        var current = ""
        var paths = ["Sources/UjelangCore", "Sources/UjelangDesign"]
        for line in try String(contentsOf: root.appendingPathComponent("project.yml"), encoding: .utf8).split(separator: "\n") {
            if line.hasPrefix("  "), !line.hasPrefix("   "), line.hasSuffix(":") {
                current = line.dropFirst(2).dropLast().description
            } else if current == target, line.hasPrefix("      - path: ") {
                paths.append(line.dropFirst("      - path: ".count).description)
            }
        }
        #expect(paths.contains(target))
        return try paths.map(root.appendingPathComponent).flatMap { url -> [URL] in
            guard url.pathExtension != "swift" else { return [url] }
            let files = try #require(FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil))
            return files.compactMap { $0 as? URL }.filter { ["swift", "c", "h", "m"].contains($0.pathExtension) }
        }
    }

    @Test(arguments: ["Ujelang", "UjelangWidget", "QumaraWatch", "QumaraWatchWidget"])
    func namesWhatTheCodeUses(target: String) throws {
        let file = Self.root.appendingPathComponent("\(target)/Resources/PrivacyInfo.xcprivacy")
        let manifest = try PropertyListDecoder().decode(Manifest.self, from: Data(contentsOf: file))
        #expect(!manifest.NSPrivacyTracking)
        #expect(manifest.NSPrivacyCollectedDataTypes.isEmpty)
        let reasons = Dictionary(uniqueKeysWithValues: manifest.NSPrivacyAccessedAPITypes.map {
            ($0.NSPrivacyAccessedAPIType, $0.NSPrivacyAccessedAPITypeReasons)
        })
        #expect(reasons["NSPrivacyAccessedAPICategoryFileTimestamp"] == ["C617.1"], "files in the app's own folders")

        var used: Set<String> = []
        for source in try Self.sources(of: target) {
            used.formUnion(Self.categories(in: try String(contentsOf: source, encoding: .utf8)))
        }
        #expect(Set(reasons.keys) == Set(used.map { "NSPrivacyAccessedAPICategory\($0)" }))
    }

    @Test(arguments: [
        ("UserDefaults.standard.bool(forKey: key)", ["UserDefaults"]), ("@AppStorage(\"a\") var a = 1", ["UserDefaults"]),
        ("ProcessInfo.processInfo.systemUptime", ["SystemBootTime"]), ("UITextInputMode.activeInputModes", ["ActiveKeyboards"]),
        ("[.volumeAvailableCapacityForImportantUsageKey]", ["DiskSpace"]), ("statfs(path, &info)", ["DiskSpace"]),
        ("attributes[.modificationDate]", ["FileTimestamp"]), ("lstat(path, &info)", ["FileTimestamp"]),
        (#"open("https://example.com", UserDefaults.standard)"#, ["UserDefaults"]),
        ("let a = 1 // not UserDefaults", []), ("kSecAttrModificationDate; status; static", []),
    ])
    func findsTheNames(code: String, categories: [String]) {
        #expect(Self.categories(in: code) == Set(categories))
    }
}
