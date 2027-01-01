import Foundation
import Testing
@testable import UjelangCore

/// H12: tracking links made on the device, the list of the last ones, and the campaign reports a server describes.
@Suite("Campaign links")
struct CampaignLinkTests {
    /// 2026-12-24T12:00:00Z
    private static let now = Date(timeIntervalSince1970: 1_798_113_600)

    private func link(
        _ page: String, name: String = "spring", source: String = "", medium: String = "", keyword: String = "",
        content: String = "", style: CampaignLink.Style = .matomo, createdAt: Date = now
    ) -> CampaignLink {
        CampaignLink(
            page: page, name: name, source: source, medium: medium, keyword: keyword, content: content, style: style,
            createdAt: createdAt
        )
    }

    private func address(_ link: CampaignLink) -> String? {
        link.url?.absoluteString
    }

    private func makeStore() -> (store: CampaignLinkStore, folder: URL) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("campaign-links-\(UUID().uuidString)")
        return (CampaignLinkStore(containerURL: folder), folder)
    }

    // MARK: - Link

    @Test func linkAddsMatomoParametersInOrder() {
        let full = link(
            "https://a.ch/p", name: " spring ", source: "newsletter", medium: "email", keyword: "boots", content: "header"
        )
        #expect(address(full) == "https://a.ch/p?mtm_campaign=spring&mtm_source=newsletter&mtm_medium=email&mtm_kwd=boots&mtm_content=header")
        // Empty ones, and ones of spaces only, are left out; the order stays.
        #expect(address(link("https://a.ch/p", source: "  ", medium: "email", content: "\n")) == "https://a.ch/p?mtm_campaign=spring&mtm_medium=email")
        #expect(address(link("  https://a.ch  ")) == "https://a.ch?mtm_campaign=spring")
        #expect(address(link("HTTP://a.ch/")) == "HTTP://a.ch/?mtm_campaign=spring")
    }

    @Test func linkUsesGoogleNames() {
        let full = link(
            "https://a.ch/p", source: "newsletter", medium: "email", keyword: "boots", content: "header", style: .google
        )
        #expect(address(full) == "https://a.ch/p?utm_campaign=spring&utm_source=newsletter&utm_medium=email&utm_term=boots&utm_content=header")
        #expect(CampaignLink.Style.allCases == [.matomo, .google])
    }

    @Test func linkKeepsExistingQueryAndFragment() {
        #expect(address(link("https://a.ch/p?x=1#top")) == "https://a.ch/p?x=1&mtm_campaign=spring#top")
        // What the page's own items look like is not touched.
        #expect(address(link("https://a.ch/p?q=a%20b&flag&e=#top")) == "https://a.ch/p?q=a%20b&flag&e=&mtm_campaign=spring#top")
        #expect(address(link("https://a.ch/p?#top")) == "https://a.ch/p?mtm_campaign=spring#top")
        #expect(address(link("https://user@a.ch:8443/p#a?b")) == "https://user@a.ch:8443/p?mtm_campaign=spring#a?b")
    }

    @Test func linkReplacesExistingCampaignParameters() {
        // All ten names go, whichever style is asked for; the new ones come after the page's own.
        #expect(address(link("https://a.ch/?utm_campaign=old&x=1&mtm_campaign=older&mtm_kwd=k")) == "https://a.ch/?x=1&mtm_campaign=spring")
        #expect(
            address(link("https://a.ch/?mtm_source=s&utm_term=t&utm_content=c&utm_medium=m&mtm_content=c&utm_source=s&mtm_medium=m", style: .google))
                == "https://a.ch/?utm_campaign=spring"
        )
        // A name that only looks like one stays.
        #expect(address(link("https://a.ch/?mtm_campaign_id=7&MTM_CAMPAIGN=x")) == "https://a.ch/?mtm_campaign_id=7&MTM_CAMPAIGN=x&mtm_campaign=spring")
    }

    @Test func linkEncodesSpacesAndUmlauts() {
        #expect(address(link("https://a.ch/p", name: "Frühling 2027", source: "a&b=c+d#e")) ==
            "https://a.ch/p?mtm_campaign=Fr%C3%BChling%202027&mtm_source=a%26b%3Dc%2Bd%23e")
        #expect(address(link("https://a.ch/p", name: "50% off/now?")) == "https://a.ch/p?mtm_campaign=50%25%20off%2Fnow%3F")
        // The link reads back as what was typed.
        let items = URLComponents(url: link("https://a.ch/p", name: "Frühling 2027", source: "a&b=c+d#e").url!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(items == [URLQueryItem(name: "mtm_campaign", value: "Frühling 2027"), URLQueryItem(name: "mtm_source", value: "a&b=c+d#e")])
    }

    @Test func linkIsNilWithoutNameOrHost() {
        #expect(link("https://a.ch/p", name: "").url == nil)
        #expect(link("https://a.ch/p", name: " \n").url == nil)
        for page in ["", "a.ch/p", "/p", "ftp://a.ch/p", "mailto:a@a.ch", "https://", "https:///p", "javascript:alert(1)", "qumara://site"] {
            #expect(link(page).url == nil, "\(page)")
        }
        #expect(link("https://a.ch").url != nil)
        #expect(link("http://localhost:8080/x").url != nil)
    }

    // MARK: - Store

    @Test func storeKeepsTwentyNewestFirst() throws {
        let (store, folder) = makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(store.load().isEmpty)

        var links: [CampaignLink] = []
        for number in 1...22 {
            let new = link("https://a.ch/p", name: "c\(number)", createdAt: Self.now + Double(number))
            links.append(new)
            try store.add(new)
        }
        #expect(store.load().map(\.name) == (3...22).reversed().map { "c\($0)" })
        #expect(store.load().first == links.last, "every field comes back")
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("campaign-links.json").path))

        // The same link again moves up and is not listed twice.
        try store.add(link("https://a.ch/p", name: "c5", createdAt: Self.now + 100))
        #expect(store.load().count == 20)
        #expect(store.load().prefix(2).map(\.name) == ["c5", "c22"])
        #expect(store.load().first?.createdAt == Self.now + 100)
        #expect(store.load().filter { $0.name == "c5" }.count == 1)

        try store.remove(id: links[21].id)
        #expect(store.load().count == 19)
        #expect(store.load().prefix(2).map(\.name) == ["c5", "c21"])
        try store.remove(id: UUID())
        #expect(store.load().count == 19, "an unknown one changes nothing")
    }

    @Test func storeSurvivesCorruptFile() throws {
        let (store, folder) = makeStore()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("campaign-links.json")

        try Data("{ not json".utf8).write(to: file)
        #expect(store.load().isEmpty)
        try store.remove(id: UUID())
        #expect(try Data(contentsOf: file) == Data("{ not json".utf8), "nothing to write: the file is left as it was")
        try store.add(link("https://a.ch/p", name: "after"))
        #expect(store.load().map(\.name) == ["after"])
        // What could not be read is kept aside.
        #expect(try Data(contentsOf: folder.appendingPathComponent("campaign-links-unreadable.json")) == Data("{ not json".utf8))

        // One entry this version can't read costs only itself.
        let good = link("https://a.ch/p", name: "good")
        let goodJSON = try #require(String(data: JSONEncoder().encode(good), encoding: .utf8))
        try Data(#"[{"id":"x"},\#(goodJSON),7,{"style":"other"}]"#.utf8).write(to: file)
        #expect(store.load() == [good])
        try store.add(link("https://a.ch/p", name: "newer"))
        #expect(store.load().map(\.name) == ["newer", "good"])

        // A style from a later version reads as Matomo's; a missing optional field as empty.
        let id = UUID()
        try Data(#"[{"id":"\#(id.uuidString)","page":"https://a.ch","name":"n","style":"later","createdAt":0}]"#.utf8).write(to: file)
        let read = try #require(store.load().first)
        #expect(read.id == id && read.style == .matomo && read.source.isEmpty && read.content.isEmpty)
        #expect(read.url?.absoluteString == "https://a.ch?mtm_campaign=n")
    }

    @Test func addingPutsALinkFirstWithoutAFile() {
        // What the store does, for a list that is kept nowhere (Demo Mode).
        var links: [CampaignLink] = []
        for number in 1...22 {
            links = CampaignLinkStore.adding(link("https://a.ch/p", name: "c\(number)"), to: links)
        }
        #expect(links.map(\.name) == (3...22).reversed().map { "c\($0)" })
        // The same link is the same with spaces around a field: both make one address.
        links = CampaignLinkStore.adding(link(" https://a.ch/p", name: "c5 ", source: " "), to: links)
        #expect(links.count == 20 && links.prefix(2).map(\.name) == ["c5 ", "c22"])
        #expect(CampaignLinkStore.adding(link("https://a.ch/p", name: "c5", style: .google), to: links).count == 20)
        #expect(CampaignLinkStore.adding(link("https://a.ch/p", name: "c5", style: .google), to: links).prefix(2).map(\.style) == [.google, .matomo])
    }

    // MARK: - Demo

    @Test func demoHasCampaignReportsWithRows() {
        let descriptors = DemoDataProvider.campaignReports(siteID: 1)
        #expect(descriptors.map(\.id) == [
            "dyn.MarketingCampaignsReporting.getName", "dyn.MarketingCampaignsReporting.getSource",
            "dyn.MarketingCampaignsReporting.getMedium",
        ])
        #expect(descriptors.allSatisfy { $0.group == .campaigns && $0.sortColumn == "nb_visits" && $0.listsCampaigns })
        #expect(DemoDataProvider.campaignReports(siteID: 2).isEmpty && DemoDataProvider.campaignReports(siteID: 3).isEmpty)
        for descriptor in descriptors {
            let rows = DemoDataProvider.breakdownRows(descriptorID: descriptor.id, siteID: 1, range: .preset(.last30), now: Self.now)
            #expect(rows.count >= 3, "\(descriptor.id)")
            #expect(rows.map(\.value) == rows.map(\.value).sorted(by: >), "\(descriptor.id)")
            #expect(rows == DemoDataProvider.breakdownRows(descriptorID: descriptor.id, siteID: 1, range: .preset(.last30), now: Self.now))
        }
        // The names are those of the demo's own Campaigns list, with the same visits.
        let names = DemoDataProvider.breakdownRows(descriptorID: "dyn.MarketingCampaignsReporting.getName", siteID: 1, range: .preset(.last30), now: Self.now)
        let campaigns = DemoDataProvider.breakdownRows(descriptorID: "referrers.campaigns", siteID: 1, range: .preset(.last30), now: Self.now)
        #expect(names.map(\.label) == campaigns.map(\.label) && names.map(\.value) == campaigns.map(\.value))
    }

    @Test func demoHasSampleLinks() {
        let links = DemoDataProvider.campaignLinks(page: "https://alpenblog.ch")
        #expect(links.count == 2)
        #expect(links == DemoDataProvider.campaignLinks(page: "https://alpenblog.ch"), "the same every time, ids included")
        #expect(links.allSatisfy { $0.url != nil && $0.page.hasPrefix("https://alpenblog.ch") })
        #expect(links.first?.style == .matomo)
        #expect(links.map(\.createdAt) == links.map(\.createdAt).sorted(by: >), "newest first")
    }

    // MARK: - Reports

    /// Built from the plugin's public source (MarketingCampaignsReporting 5.x), not captured from a server.
    private static let metadata = #"""
    [{"module":"Referrers","action":"getCampaigns","name":"Campaigns","dimension":"Campaign","metrics":{"nb_visits":"Visits"}},
     {"category":"Referrers","module":"MarketingCampaignsReporting","action":"getName","name":"Campaign Name",
      "dimension":"Campaign Name","metrics":{"nb_visits":"Visits","nb_actions":"Actions"},
      "processedMetrics":{"bounce_rate":"Bounce Rate"}},
     {"module":"MarketingCampaignsReporting","action":"getKeyword","name":"Campaign Keyword","dimension":"Campaign Keyword",
      "metrics":{"nb_visits":"Visits"}},
     {"module":"MarketingCampaignsReporting","action":"getSource","name":"Campaign Source","dimension":"Campaign Source",
      "metrics":{"nb_visits":"Visits"}},
     {"module":"MarketingCampaignsReporting","action":"getSourceMedium","name":"Campaign Source - Medium",
      "dimension":"Campaign Source - Medium","metrics":{"nb_visits":"Visits"}},
     {"module":"MarketingCampaignsReporting","action":"get","name":"Totals","metrics":{"nb_visits":"Visits"}},
     {"module":"MarketingCampaignsReporting","action":"get/x","name":"Odd","dimension":"Odd","metrics":{"nb_visits":"Visits"}},
     {"module":"CustomDimensions","action":"getCustomDimension","name":"Plan","dimension":"Plan",
      "metrics":{"nb_visits":"Visits"},"parameters":{"idDimension":"1"}}]
    """#

    @Test func campaignDescriptorsComeFromMetadata() throws {
        let reports = try JSONDecoder().decode(ReportMetadataList.self, from: Data(Self.metadata.utf8)).reports
        #expect(ServerReportCatalog.campaignModules == ["MarketingCampaignsReporting"])
        let descriptors = ServerReportCatalog.descriptors(from: reports, modules: ServerReportCatalog.campaignModules, group: .campaigns)
        #expect(descriptors.map(\.id) == [
            "dyn.MarketingCampaignsReporting.getName", "dyn.MarketingCampaignsReporting.getKeyword",
            "dyn.MarketingCampaignsReporting.getSource", "dyn.MarketingCampaignsReporting.getSourceMedium",
        ], "the dimension reports, in the server's order")
        #expect(descriptors.map(\.title) == ["Campaign Name", "Campaign Keyword", "Campaign Source", "Campaign Source - Medium"])
        #expect(descriptors.allSatisfy { $0.group == .campaigns && $0.sortColumn == "nb_visits" && $0.valueHeader == "Visits" })
        #expect(descriptors.first?.method == "MarketingCampaignsReporting.getName")
        #expect(descriptors.first?.extraParams == [:])

        // A server without the plugin: no group. The app's own Campaigns list doesn't depend on it.
        let without = reports.filter { $0.module != "MarketingCampaignsReporting" }
        #expect(ServerReportCatalog.descriptors(from: without, modules: ServerReportCatalog.campaignModules, group: .campaigns).isEmpty)
        #expect(BreakdownCatalog.descriptor(id: "referrers.campaigns")?.group == .acquisition)

        // Appended: the groups before it, the catalog's own groups and its file names stay.
        #expect(BreakdownDescriptor.Group.allCases == [.pages, .acquisition, .audience, .events, .ai, .custom, .campaigns])
        #expect(BreakdownDescriptor.Group.campaigns.rawValue == "campaigns")
        #expect(!BreakdownDescriptor.Group.campaigns.title.isEmpty)
        #expect(BreakdownCatalog.grouped.map(\.group) == [.pages, .acquisition, .audience, .events])
    }
}
