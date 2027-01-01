import Foundation
import SwiftUI
import UjelangCore
import XCTest
@testable import Ujelang

/// H12: the campaign reports a server with the plugin describes, and the tracking-link builder.
final class CampaignTests: XCTestCase {
    private static let site = MatomoSite(id: 3, name: "Blog", mainURL: "https://blog.example.com")
    private static let other = MatomoSite(id: 4, name: "Other", mainURL: "https://other.example.com")
    nonisolated private static let now = ISO8601DateFormatter().date(from: "2026-12-24T12:00:00Z")!

    /// Built from the plugin's public source (MarketingCampaignsReporting 5.x), not captured from a server.
    nonisolated private static let pluginMetadata = #"""
    [{"module":"Referrers","action":"getCampaigns","name":"Campaigns","dimension":"Campaign","metrics":{"nb_visits":"Visits"}},
     {"module":"CustomDimensions","action":"getCustomDimension","name":"Plan","dimension":"Plan",
      "metrics":{"nb_visits":"Visits"},"parameters":{"idDimension":"1"}},
     {"module":"MarketingCampaignsReporting","action":"getName","name":"Campaign Name","dimension":"Campaign Name",
      "metrics":{"nb_visits":"Visits","nb_actions":"Actions"}},
     {"module":"MarketingCampaignsReporting","action":"getSource","name":"Campaign Source","dimension":"Campaign Source",
      "metrics":{"nb_visits":"Visits"}},
     {"module":"MarketingCampaignsReporting","action":"get","name":"Totals","metrics":{"nb_visits":"Visits"}}]
    """#
    nonisolated private static let plainMetadata = #"""
    [{"module":"Referrers","action":"getCampaigns","name":"Campaigns","dimension":"Campaign","metrics":{"nb_visits":"Visits"}}]
    """#

    private static let builtInGroups: [BreakdownDescriptor.Group] = [.pages, .acquisition, .audience, .events]

    @MainActor
    private func catalogCard(_ dashboard: SiteDashboardViewModel) -> ReportsCatalogCard {
        ReportsCatalogCard(
            destination: SiteDestination(profileID: dashboard.profileID, site: dashboard.site),
            extraGroups: dashboard.serverReportGroups
        )
    }

    @MainActor
    func testCampaignGroupOnlyWhenServerHasThePlugin() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            let url = request.url?.absoluteString ?? ""
            requests.record(url)
            if url.contains("API.getReportMetadata") {
                return (Data((url.contains("idSites=3") ? Self.pluginMetadata : Self.plainMetadata).utf8), 200)
            }
            if url.contains("MarketingCampaignsReporting.getName") {
                return (Data(#"[{"label":"spring","nb_visits":"12"},{"label":"autumn","nb_visits":3}]"#.utf8), 200)
            }
            return (Data("[]".utf8), 200)
        })
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site, Self.other])
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: server.id, site: Self.site),
            nowProvider: { Self.now }
        )
        XCTAssertEqual(catalogCard(dashboard).groups.map(\.group), Self.builtInGroups, "before the server said anything")
        XCTAssertNil(dashboard.reportDescriptor(id: "dyn.MarketingCampaignsReporting.getName"))

        // A server with the plugin: its dimension reports, in its order, after the app's own groups.
        await dashboard.loadServerDescriptors()
        let groups = catalogCard(dashboard).groups
        XCTAssertEqual(groups.map(\.group), Self.builtInGroups + [.campaigns, .custom])
        XCTAssertEqual(groups.first { $0.group == .campaigns }?.descriptors.map(\.title), ["Campaign Name", "Campaign Source"])
        XCTAssertEqual(groups.first { $0.group == .campaigns }?.group.title, "Campaigns")
        XCTAssertEqual(dashboard.serverDescriptors.map(\.title), ["Plan"], "the custom dimensions stay their own group")
        XCTAssertTrue(groups.first { $0.group == .acquisition }?.descriptors.contains { $0.id == "referrers.campaigns" } ?? false)
        XCTAssertFalse(requests.urls.contains { $0.contains("MarketingCampaignsReporting") }, "the lists load when opened")

        // One of them opens like any report, and offers the link builder.
        let descriptor = try XCTUnwrap(dashboard.reportDescriptor(id: "dyn.MarketingCampaignsReporting.getName"))
        let report = dashboard.makeBreakdownViewModel(for: descriptor)
        await report.load()
        XCTAssertEqual(report.status, .loaded)
        XCTAssertEqual(report.rows.map(\.label), ["spring", "autumn"])
        XCTAssertEqual(report.rows.map(\.value), [12, 3])
        let sent = try XCTUnwrap(requests.urls.last { $0.contains("MarketingCampaignsReporting.getName") })
        XCTAssertTrue(sent.contains("idSite=3") && sent.contains("filter_sort_column=nb_visits"), sent)
        XCTAssertEqual(report.makeCampaignLinkBuilder()?.page, "https://blog.example.com")

        // The app's own Campaigns list offers it, too; other reports don't.
        let campaigns = try XCTUnwrap(BreakdownCatalog.descriptor(id: "referrers.campaigns"))
        XCTAssertNotNil(dashboard.makeBreakdownViewModel(for: campaigns).makeCampaignLinkBuilder())
        for id in ["referrers.websites", "pages.urls", "dyn.CustomDimensions.getCustomDimension.1"] {
            let other = try XCTUnwrap(dashboard.reportDescriptor(id: id), id)
            XCTAssertNil(dashboard.makeBreakdownViewModel(for: other).makeCampaignLinkBuilder(), id)
        }

        // A site whose server doesn't describe the plugin: no group, the Campaigns list as before.
        dashboard.selectSite(Self.other)
        XCTAssertEqual(dashboard.campaignDescriptors, [], "never another site's")
        await dashboard.loadServerDescriptors()
        let plain = catalogCard(dashboard).groups
        XCTAssertEqual(plain.map(\.group), Self.builtInGroups)
        XCTAssertTrue(plain.first { $0.group == .acquisition }?.descriptors.contains { $0.id == "referrers.campaigns" } ?? false)
        XCTAssertNil(dashboard.reportDescriptor(id: "dyn.MarketingCampaignsReporting.getName"))
        XCTAssertEqual(dashboard.makeBreakdownViewModel(for: campaigns).makeCampaignLinkBuilder()?.page, "https://other.example.com")
        XCTAssertNil(dashboard.errorMessage)
    }

    @MainActor
    func testCampaignGroupComesBackFromTheCachedReportList() async throws {
        let harness = NavigationHarness()
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        let reports = try JSONDecoder().decode([ReportMetadata].self, from: Data(Self.pluginMetadata.utf8))
        try harness.appState.snapshotCache.saveReportMetadata(
            ReportMetadataSnapshot(reports: reports, fetchedAt: Self.now - 3 * 86_400), profileID: server.id, siteID: 3
        )
        let dashboard = SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: server.id, site: Self.site),
            nowProvider: { Self.now }
        )
        // No network: the list of three days ago still names the group.
        await dashboard.loadServerDescriptors()
        XCTAssertEqual(dashboard.campaignDescriptors.map(\.id), ["dyn.MarketingCampaignsReporting.getName", "dyn.MarketingCampaignsReporting.getSource"])
    }

    /// Demo Mode has a campaign group and links of its own: nothing of a real server's shows there, and nothing made
    /// there is kept.
    @MainActor
    func testDemoModeHasItsOwnCampaignGroupAndLinks() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data("[]".utf8), 200)
        })
        defer { harness.cleanup() }
        // What the user made for a real site, last with Google's names.
        let store = harness.appState.campaignLinkStore
        try store.add(CampaignLink(page: "https://real.example.com/launch", name: "secret-launch", style: .google, createdAt: Self.now))
        let real = store.load()

        harness.appState.enterDemoMode()
        let site = DemoDataProvider.sites[0]
        let demo = SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: DemoDataProvider.demoProfileID, site: site),
            nowProvider: { Self.now }
        )
        await demo.loadServerDescriptors()
        XCTAssertEqual(demo.campaignDescriptors.map(\.id), [
            "dyn.MarketingCampaignsReporting.getName", "dyn.MarketingCampaignsReporting.getSource",
            "dyn.MarketingCampaignsReporting.getMedium",
        ])
        XCTAssertEqual(catalogCard(demo).groups.map(\.group), Self.builtInGroups + [.campaigns, .custom])

        // Each of its lists opens with rows, and offers the builder.
        for descriptor in demo.campaignDescriptors {
            let report = demo.makeBreakdownViewModel(for: try XCTUnwrap(demo.reportDescriptor(id: descriptor.id)))
            await report.load()
            XCTAssertEqual(report.status, .loaded, descriptor.id)
            XCTAssertGreaterThanOrEqual(report.rows.count, 3, descriptor.id)
            XCTAssertNotNil(report.makeCampaignLinkBuilder(), descriptor.id)
        }

        // The builder: the demo's own list, Matomo's names, and nothing of it in the real file.
        let campaigns = try XCTUnwrap(BreakdownCatalog.descriptor(id: "referrers.campaigns"))
        let builder = try XCTUnwrap(demo.makeBreakdownViewModel(for: campaigns).makeCampaignLinkBuilder())
        XCTAssertEqual(builder.page, site.mainURL)
        XCTAssertEqual(builder.style, .matomo, "not the names of the real list")
        XCTAssertFalse(builder.recent.isEmpty)
        XCTAssertFalse(builder.recent.contains { $0.name == "secret-launch" || $0.page.contains("real.example.com") })
        XCTAssertTrue(builder.recent.allSatisfy { $0.page.hasPrefix(site.mainURL) })
        let samples = builder.recent

        builder.name = "demo-try"
        builder.save()
        XCTAssertEqual(builder.recent.first?.name, "demo-try", "listed while the sheet is open")
        XCTAssertEqual(builder.recent.count, samples.count + 1)
        builder.remove(try XCTUnwrap(builder.recent.last))
        XCTAssertEqual(builder.recent.count, samples.count)
        XCTAssertEqual(store.load(), real, "the real list is neither read nor written")

        // Opened again: the samples, as before.
        let again = try XCTUnwrap(demo.makeBreakdownViewModel(for: campaigns).makeCampaignLinkBuilder())
        XCTAssertEqual(again.recent, samples)
        XCTAssertEqual(requests.urls, [])

        // Back on a real server the list is the user's.
        harness.appState.exitDemoMode()
        let server = try harness.saveServer(sites: [Self.site])
        let live = SiteDashboardViewModel(
            appState: harness.appState, destination: SiteDestination(profileID: server.id, site: Self.site), nowProvider: { Self.now }
        )
        let liveBuilder = try XCTUnwrap(live.makeBreakdownViewModel(for: campaigns).makeCampaignLinkBuilder())
        XCTAssertEqual(liveBuilder.recent, real)
        XCTAssertEqual(liveBuilder.style, .google)
    }

    @MainActor
    func testLinkBuilderSavesOnCopyAndShareAndAsksTheServerForNothing() async throws {
        let requests = RequestRecorder()
        let harness = NavigationHarness(transport: ConcurrentMockTransport { request in
            requests.record(request.url?.absoluteString ?? "")
            return (Data("[]".utf8), 200)
        })
        defer { harness.cleanup() }
        let server = try harness.saveServer(sites: [Self.site])
        requests.reset()
        let store = harness.appState.campaignLinkStore
        var copied: [URL] = []
        func makeModel() -> CampaignLinkBuilderModel {
            CampaignLinkBuilderModel(store: store, page: Self.site.mainURL, nowProvider: { Self.now }, writeToPasteboard: { copied.append($0) })
        }

        let model = makeModel()
        XCTAssertEqual(model.page, "https://blog.example.com")
        XCTAssertEqual(model.style, .matomo)
        XCTAssertNil(model.url)
        XCTAssertFalse(model.isPageInvalid, "only the name is missing")
        model.copy()
        model.save()
        XCTAssertEqual(copied, [])
        XCTAssertEqual(store.load(), [], "nothing to keep without a link")

        model.name = "spring"
        model.medium = "email"
        XCTAssertEqual(model.url?.absoluteString, "https://blog.example.com?mtm_campaign=spring&mtm_medium=email")
        XCTAssertEqual(store.load(), [], "typing keeps nothing")
        model.copy()
        XCTAssertEqual(copied.map(\.absoluteString), ["https://blog.example.com?mtm_campaign=spring&mtm_medium=email"])
        XCTAssertTrue(model.didCopy)
        XCTAssertEqual(model.recent.map(\.name), ["spring"])
        XCTAssertEqual(model.recent.first?.createdAt, Self.now)

        // "Share Link" keeps the link and asks for the share sheet in one step; the same link twice is listed once.
        XCTAssertNil(model.shareRequest)
        model.share()
        XCTAssertEqual(model.shareRequest, copied.first)
        XCTAssertEqual(model.recent.count, 1)
        model.shareRequest = nil
        model.name = "autumn"
        model.style = .google
        model.page = "blog.example.com"
        XCTAssertNil(model.url)
        XCTAssertTrue(model.isPageInvalid)
        model.share()
        XCTAssertNil(model.shareRequest, "nothing to share without a link")
        XCTAssertEqual(model.recent.count, 1)
        model.page = "https://blog.example.com/sale?ref=1#buy"
        model.share()
        XCTAssertEqual(model.shareRequest?.absoluteString, "https://blog.example.com/sale?ref=1&utm_campaign=autumn&utm_medium=email#buy")
        XCTAssertEqual(model.recent.map(\.name), ["autumn", "spring"])
        XCTAssertEqual(model.recent.first?.url?.absoluteString, "https://blog.example.com/sale?ref=1&utm_campaign=autumn&utm_medium=email#buy")

        // The sheet opened again: the list is there, with the names used last; a tap fills the fields.
        let again = makeModel()
        XCTAssertEqual(again.recent, model.recent)
        XCTAssertEqual(again.style, .google)
        XCTAssertEqual(again.name, "")
        again.reuse(try XCTUnwrap(again.recent.last))
        XCTAssertEqual([again.page, again.name, again.medium, again.source], ["https://blog.example.com", "spring", "email", ""])
        XCTAssertEqual(again.style, .matomo)
        XCTAssertEqual(again.url, copied.first)
        again.remove(try XCTUnwrap(again.recent.first))
        XCTAssertEqual(again.recent.map(\.name), ["spring"])
        XCTAssertEqual(store.load().map(\.name), ["spring"])

        // The links are in the state's own folder, belong to no server, and never went anywhere.
        XCTAssertTrue(FileManager.default.fileExists(atPath: harness.folder.appendingPathComponent("campaign-links.json").path))
        try harness.appState.deleteProfile(server.id)
        XCTAssertEqual(store.load().map(\.name), ["spring"])
        XCTAssertEqual(requests.urls, [])
    }

    /// The screen in a window: "Share Link" is a button of the screen's own, and what it asks for is presented.
    @MainActor
    func testShareButtonKeepsTheLinkAndPresentsTheShareSheet() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ujelang-campaign-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CampaignLinkStore(containerURL: folder)
        let model = CampaignLinkBuilderModel(store: store, page: Self.site.mainURL, nowProvider: { Self.now }, writeToPasteboard: { _ in })
        model.name = "spring"

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        // Tall enough for the link's section to be on screen.
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 1_600)
        let host = UIHostingController(rootView: NavigationStack { CampaignLinkBuilderView(model: model) })
        window.rootViewController = host
        window.isHidden = false
        defer {
            host.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(host.presentedViewController)
        XCTAssertEqual(store.load(), [])

        model.share()
        XCTAssertEqual(store.load().map(\.name), ["spring"], "kept before the sheet is up")
        for _ in 0..<150 where !(host.presentedViewController is UIActivityViewController) {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(host.presentedViewController is UIActivityViewController, "\(String(describing: host.presentedViewController))")
        // Asking again while the sheet is up presents nothing more.
        model.share()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertNil(host.presentedViewController?.presentedViewController)
        XCTAssertEqual(store.load().count, 1)
    }

    /// The link is shown with break points of no width in place of the layout's hyphens, which are not in the link.
    @MainActor
    func testShownLinkBreaksAnywhereWithoutHyphens() {
        let link = "https://alpenblog.ch?mtm_campaign=Fr%C3%BChling%202027&mtm_source=newsletter"
        let shown = CampaignLinkBuilderView.breakable(link)
        XCTAssertEqual(shown.replacingOccurrences(of: "\u{200B}", with: ""), link)
        XCTAssertEqual(shown.unicodeScalars.filter { $0 == "\u{200B}" }.count, link.count - 1)
        XCTAssertFalse(shown.contains("\u{00AD}"), "no soft hyphen")
        for (index, scalar) in shown.unicodeScalars.enumerated() {
            XCTAssertEqual(scalar == "\u{200B}", index % 2 == 1, "a break after every character")
        }
        XCTAssertEqual(CampaignLinkBuilderView.breakable(""), "")
    }

    func testQRCodeIsDrawnOnTheDevice() throws {
        let code = try XCTUnwrap(CampaignQRCode.image(for: "https://blog.example.com?mtm_campaign=spring", scale: 4))
        XCTAssertEqual(code.width, code.height)
        XCTAssertEqual(code.width % 4, 0)
        XCTAssertGreaterThanOrEqual(code.width / 4, 21, "a QR code has at least 21 modules a side")
        let same = try XCTUnwrap(CampaignQRCode.image(for: "https://blog.example.com?mtm_campaign=spring", scale: 4))
        XCTAssertEqual(code.dataProvider?.data as Data?, same.dataProvider?.data as Data?)
        let other = try XCTUnwrap(CampaignQRCode.image(for: "https://blog.example.com?mtm_campaign=autumn", scale: 4))
        XCTAssertNotEqual(code.dataProvider?.data as Data?, other.dataProvider?.data as Data?)
        XCTAssertNil(CampaignQRCode.image(for: String(repeating: "a", count: 5_000)), "too long for a QR code")
    }
}
