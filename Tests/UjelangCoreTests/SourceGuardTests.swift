import Foundation
import Testing

/// The rules of the insights features that no compiler checks: no cloud model, no map service or tiles, and nothing
/// from the visitor log in the summary, the assistant, shared files, Spotlight or the map. The tests read the repository's own
/// source. This file is under `Tests`, which is not read, so it can name the words.
@Suite("Source guards")
struct SourceGuardTests {
    /// A forbidden word, and the file that has it.
    struct Finding: Hashable, CustomStringConvertible {
        let file: String
        let word: String

        var description: String { "\(file): \(word)" }
    }

    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Every folder with code that ships: the package, the two apps, their widgets and what they share.
    private static let sourceFolders = ["Sources", "Ujelang", "UjelangWidget", "Shared", "QumaraWatch", "QumaraWatchWidget"]

    /// Where a figure leaves the screen it was requested for: into a prompt, a file, an image, Spotlight or the map.
    private static let foldersWithoutVisitorLog = [
        "Ujelang/Ask", "Ujelang/Share", "Ujelang/Wall", "Sources/UjelangCore/Insights", "Sources/UjelangCore/Search",
        // The Shortcuts action that makes the report's file, and what it is given to make it from.
        "Ujelang/Intents/MakeReportIntent.swift", "Sources/UjelangCore/Widgets/SiteInsightAnswers.swift",
        // The year in review outside the two guarded folders: its sample figures and the card that opens it.
        "Sources/UjelangCore/Demo/DemoDataProvider+YearInReview.swift", "Ujelang/Dashboard/Components/YearInReviewTeaser.swift",
        // What the wall display is made from, outside its folder.
        "Sources/UjelangCore/Models/WallRotation.swift",
    ] + mapFiles

    /// The visitor map, from the outlines to the screen. Its live request is among them (`LiveCountries.swift`), in
    /// a file of its own for this reason: the API client's file names the visitor log.
    private static let mapFiles = [
        "Sources/UjelangCore/Models/WorldMap.swift", "Sources/UjelangCore/Models/LiveCountries.swift",
        "Ujelang/Dashboard/VisitorMapView.swift", "Ujelang/Dashboard/VisitorMapViewModel.swift",
        "Ujelang/Dashboard/Components/WorldMapCanvas.swift",
    ]

    private static let cloudModelWords = [
        "PrivateCloudComputeLanguageModel", "private-cloud-compute", "com.apple.developer.private-cloud-compute",
    ]
    private static let visitorLogWords = ["VisitLogEntry", "VisitLogStep", "visitIp", "visitorId", "userId"]
    /// What the map has no use for: the visitor log's request and a visit's other fields, as the app and Matomo name
    /// them, and an address or a session of its own, which only a request past the API client would need.
    private static let mapWords = [
        "visitLogPage", "VisitLogPage", "ipAddress", "visitorID", "userID", "idVisit", "actionDetails", "URLSession", "://",
    ]
    /// Map views and tile servers, whatever is imported.
    private static let mapServiceWords = ["MKMapView", "MKTileOverlay", "MKMapSnapshotter", "openstreetmap", "mapbox", "maps.googleapis"]
    /// `import MapKit`, `@preconcurrency import MapKit`, `import struct MapKit.MKMapPoint`, `import _MapKit_SwiftUI`.
    private static let mapKitImport = #"\bimport\s+(?:\w+\s+)?_?MapKit(?![A-Za-z0-9])"#

    /// The files below `folders` with one of the extensions, and the files named directly. What is not there is skipped.
    private static func files(in folders: [String], of root: URL, extensions: Set<String>) -> [URL] {
        folders.map(root.appendingPathComponent).flatMap { url -> [URL] in
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { return [] }
            guard isFolder.boolValue else { return [url] }
            let found = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil)
            return (found?.compactMap { $0 as? URL } ?? []).filter { extensions.contains($0.pathExtension) }
        }
    }

    /// One finding for each file and each word, or pattern, the file contains.
    private static func findings(in files: [URL], of root: URL, words: [String] = [], patterns: [String] = []) throws -> Set<Finding> {
        let prefix = root.standardizedFileURL.path + "/"
        var found: Set<Finding> = []
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let path = file.standardizedFileURL.path
            let name = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            for word in words where text.contains(word) {
                found.insert(Finding(file: name, word: word))
            }
            for pattern in patterns where text.range(of: pattern, options: .regularExpression) != nil {
                found.insert(Finding(file: name, word: pattern))
            }
        }
        return found
    }

    private static func cloudModel(in root: URL) throws -> Set<Finding> {
        let files = files(in: sourceFolders + ["project.yml"], of: root, extensions: ["swift", "entitlements"])
        return try findings(in: files, of: root, words: cloudModelWords)
    }

    private static func mapService(in root: URL) throws -> Set<Finding> {
        try findings(
            in: files(in: sourceFolders, of: root, extensions: ["swift"]), of: root, words: mapServiceWords, patterns: [mapKitImport]
        )
    }

    private static func mapData(in root: URL) throws -> Set<Finding> {
        try findings(in: files(in: mapFiles, of: root, extensions: ["swift"]), of: root, words: mapWords)
    }

    private static func visitorLog(in root: URL) throws -> Set<Finding> {
        try findings(in: files(in: foldersWithoutVisitorLog, of: root, extensions: ["swift"]), of: root, words: visitorLogWords)
    }

    @Test func noCloudModelAnywhere() throws {
        // A scan that reads nothing finds nothing.
        let read = Self.files(in: Self.sourceFolders + ["project.yml"], of: Self.root, extensions: ["swift", "entitlements"])
        #expect(read.contains { $0.lastPathComponent == "project.yml" })
        #expect(read.contains { $0.pathExtension == "entitlements" })
        for folder in Self.sourceFolders {
            #expect(read.contains { $0.path.hasPrefix(Self.root.appendingPathComponent(folder).path + "/") }, "\(folder)")
        }
        #expect(try Self.cloudModel(in: Self.root).sorted { $0.description < $1.description } == [])
    }

    @Test func noMapService() throws {
        #expect(try Self.mapService(in: Self.root).sorted { $0.description < $1.description } == [])
    }

    @Test func visitorLogStaysOutOfInsightsShareAndSearch() throws {
        let read = Self.files(in: Self.foldersWithoutVisitorLog, of: Self.root, extensions: ["swift"])
        #expect(read.contains { $0.lastPathComponent == "SiteBriefing.swift" })
        // The report's files are read, too: a folder that was renamed would be skipped without a word.
        for name in [
            "ReportContent.swift", "ReportRenderer.swift", "ReportPages.swift", "ReportOptionsSheet.swift", "BreakdownShareCard.swift",
        ] {
            #expect(read.contains { $0.path.hasSuffix("/Ujelang/Share/" + name) }, "\(name)")
        }
        // The report's action is read by its own name, with the figures it is handed.
        #expect(read.contains { $0.path.hasSuffix("/Ujelang/Intents/MakeReportIntent.swift") })
        #expect(read.contains { $0.path.hasSuffix("/Sources/UjelangCore/Widgets/SiteInsightAnswers.swift") })
        // The wall display's files, each by its name.
        for name in ["WallDisplayView.swift", "WallDisplayViewModel.swift", "WallSetupSheet.swift"] {
            #expect(read.contains { $0.path.hasSuffix("/Ujelang/Wall/" + name) }, "\(name)")
        }
        #expect(read.contains { $0.path.hasSuffix("/Sources/UjelangCore/Models/WallRotation.swift") })
        #expect(try Self.visitorLog(in: Self.root).sorted { $0.description < $1.description } == [])
    }

    /// The wall display shows totals: it asks for counters and reports, and never for the visits themselves.
    @Test func wallAsksForTotalsOnly() throws {
        let read = Self.files(in: ["Ujelang/Wall", "Sources/UjelangCore/Models/WallRotation.swift"], of: Self.root, extensions: ["swift"])
        #expect(read.count == 4)
        let words = ["visitLogPage", "VisitLogPage", "liveCountries", "getLastVisitsDetails", "getVisitorProfile", "URLSession", "://"]
        #expect(try Self.findings(in: read, of: Self.root, words: words).sorted { $0.description < $1.description } == [])
    }

    /// A scene that disconnects need not be the wall's: an external display, an AirPlay session. The wall does not
    /// listen for it; its screen disappearing and the app going to the background say that it is left.
    @Test func wallDoesNotListenForDisconnectedScenes() throws {
        let read = Self.files(in: ["Ujelang/Wall", "Sources/UjelangCore/Models/WallRotation.swift"], of: Self.root, extensions: ["swift"])
        #expect(read.count == 4)
        #expect(try Self.findings(in: read, of: Self.root, words: ["didDisconnectNotification", "hasScene"]) == [])
        let view = try String(contentsOf: Self.root.appendingPathComponent("Ujelang/Wall/WallDisplayView.swift"), encoding: .utf8)
        #expect(view.contains(".onDisappear { leave { $0.isOnScreen = false } }"))
        #expect(view.contains("leave { $0.isAppInBackground = true }"))
    }

    /// How long a site shows is written in one place, `WallRotation.pageSeconds`: the sentence below "Start" takes it
    /// from there, in both languages.
    @Test func wallHintTakesItsSecondsFromTheRotation() throws {
        let texts = try String(contentsOf: Self.root.appendingPathComponent("Ujelang/App/PlatformTexts.swift"), encoding: .utf8)
        #expect(texts.contains("Each site shows for \\(WallRotation.pageSeconds) seconds."))
        let catalog = try String(contentsOf: Self.root.appendingPathComponent("Ujelang/Resources/Localizable.xcstrings"), encoding: .utf8)
        #expect(catalog.contains("Each site shows for %lld seconds."))
        #expect(catalog.contains("Jede Website wird %lld Sekunden lang gezeigt."))
        for words in ["for 20 seconds", "20 Sekunden lang"] {
            #expect(!texts.contains(words), "\(words)")
            #expect(!catalog.contains(words), "\(words)")
        }
    }

    @Test func mapHoldsCountsByCountryAndNothingOfAVisit() throws {
        // Every file of the map is read, by its own name: one that was moved would be skipped without a word.
        let read = Self.files(in: Self.mapFiles, of: Self.root, extensions: ["swift"])
        #expect(read.map(\.lastPathComponent).sorted() == [
            "LiveCountries.swift", "VisitorMapView.swift", "VisitorMapViewModel.swift", "WorldMap.swift", "WorldMapCanvas.swift",
        ])
        // The live request is in one of them, and nowhere else.
        let all = Self.files(in: Self.sourceFolders, of: Self.root, extensions: ["swift"])
        let asking = try all.filter { try String(contentsOf: $0, encoding: .utf8).contains("showColumns") }
        #expect(asking.map(\.lastPathComponent) == ["LiveCountries.swift"])
        #expect(try Self.mapData(in: Self.root).sorted { $0.description < $1.description } == [])
        // The visitor log's words are looked for in the map's files, too.
        let withoutVisitorLog = Self.files(in: Self.foldersWithoutVisitorLog, of: Self.root, extensions: ["swift"])
        #expect(read.allSatisfy(withoutVisitorLog.contains))
    }

    @Test func guardFindsThePlantedWord() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("SourceGuardTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let planted = [
            "Sources/UjelangCore/Insights/Prompt.swift": "let rows: [VisitLogEntry] = []\nlet id = entry.visitorId",
            "Sources/UjelangCore/Models/VisitLog.swift": "struct VisitLogEntry { let visitIp: String }",
            "Ujelang/Ask/AskModel.swift": "let model = PrivateCloudComputeLanguageModel()",
            "Ujelang/Wall/WallMap.swift": "@preconcurrency import MapKit\nimport SwiftUI",
            "Ujelang/Dashboard/Clean.swift": "import SwiftUI\n// MapKit is not used; importMapKitLater()",
            "Ujelang/Resources/Entitlements/Ujelang.entitlements": "<key>com.apple.developer.private-cloud-compute</key>",
            "QumaraWatch/Glance.swift": "import struct MapKit.MKMapPoint",
            "Ujelang/Dashboard/VisitorMapView.swift": "let tiles = \"https://tile.openstreetmap.org/1/1/1.png\"\nText(visit.visitorId)",
            "Ujelang/Dashboard/VisitorMapViewModel.swift": "let page = try await client.visitLogPage()\nlet ip = page.entries[0].ipAddress",
            "Ujelang/Dashboard/Components/WorldMapCanvas.swift": "import SwiftUI\n// Draws countries.",
            "UjelangTests/NotRead.swift": "import MapKit // PrivateCloudComputeLanguageModel",
            "project.yml": "com.apple.developer.private-cloud-compute: true",
        ]
        for (path, text) in planted {
            let file = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }

        #expect(try Self.cloudModel(in: root) == [
            Finding(file: "Ujelang/Ask/AskModel.swift", word: "PrivateCloudComputeLanguageModel"),
            Finding(file: "Ujelang/Resources/Entitlements/Ujelang.entitlements", word: "private-cloud-compute"),
            Finding(file: "Ujelang/Resources/Entitlements/Ujelang.entitlements", word: "com.apple.developer.private-cloud-compute"),
            Finding(file: "project.yml", word: "private-cloud-compute"),
            Finding(file: "project.yml", word: "com.apple.developer.private-cloud-compute"),
        ])
        #expect(try Self.mapService(in: root) == [
            Finding(file: "Ujelang/Wall/WallMap.swift", word: Self.mapKitImport),
            Finding(file: "QumaraWatch/Glance.swift", word: Self.mapKitImport),
            Finding(file: "Ujelang/Dashboard/VisitorMapView.swift", word: "openstreetmap"),
        ])
        #expect(try Self.mapData(in: root) == [
            Finding(file: "Ujelang/Dashboard/VisitorMapView.swift", word: "://"),
            Finding(file: "Ujelang/Dashboard/VisitorMapViewModel.swift", word: "visitLogPage"),
            Finding(file: "Ujelang/Dashboard/VisitorMapViewModel.swift", word: "ipAddress"),
        ])
        // The visitor log's own model may name its fields; the folders that do not exist are skipped.
        #expect(try Self.visitorLog(in: root) == [
            Finding(file: "Sources/UjelangCore/Insights/Prompt.swift", word: "VisitLogEntry"),
            Finding(file: "Sources/UjelangCore/Insights/Prompt.swift", word: "visitorId"),
            Finding(file: "Ujelang/Dashboard/VisitorMapView.swift", word: "visitorId"),
        ])
    }
}
