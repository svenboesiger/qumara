import Foundation
import Testing
@testable import UjelangCore

@Suite("Spotlight entries")
struct SpotlightEntriesTests {
    private let profile = ServerProfile(
        id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!, name: "Studio",
        baseURL: URL(string: "https://matomo.example.net")!, authStyle: .postBody, allowInsecureHTTP: false,
        createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    @Test func entriesCarryNamesHostAndNoFigures() {
        let sites = [
            MatomoSite(id: 3, name: "Shop", mainURL: "https://shop.example.com/de", currency: "CHF", timezone: "Europe/Zurich", isEcommerce: true),
            MatomoSite(id: 12, name: "Blog", mainURL: ""),
            // The site's name is its address, and the server is named like it.
            MatomoSite(id: 4, name: "studio", mainURL: "http://studio"),
        ]
        let entries = SpotlightEntries.make(profile: profile, sites: sites)

        #expect(entries == [
            SpotlightEntry(
                id: "11111111-2222-3333-4444-555555555555:3", domain: "11111111-2222-3333-4444-555555555555",
                title: "Shop", subtitle: "Studio", keywords: ["Shop", "shop.example.com", "Studio"]
            ),
            SpotlightEntry(
                id: "11111111-2222-3333-4444-555555555555:12", domain: "11111111-2222-3333-4444-555555555555",
                title: "Blog", subtitle: "Studio", keywords: ["Blog", "Studio"]
            ),
            SpotlightEntry(
                id: "11111111-2222-3333-4444-555555555555:4", domain: "11111111-2222-3333-4444-555555555555",
                title: "studio", subtitle: "Studio", keywords: ["studio"]
            ),
        ])
        // Nothing but the two names and the site's host: no address of the server, no currency, no time zone.
        let text = entries.flatMap { [$0.title, $0.subtitle] + $0.keywords }.joined(separator: " ")
        for word in ["matomo.example.net", "CHF", "Zurich", "https", "/de"] {
            #expect(!text.contains(word))
        }
        #expect(SpotlightEntries.make(profile: profile, sites: []).isEmpty)
        // Every entry leads back to its site.
        #expect(entries.map { SpotlightEntries.route(forIdentifier: $0.id) } == [
            .site(profileID: profile.id, siteID: 3), .site(profileID: profile.id, siteID: 12), .site(profileID: profile.id, siteID: 4),
        ])
    }

    @Test func routeParsesIdentifierAndRejectsGarbage() {
        let id = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        #expect(SpotlightEntries.route(forIdentifier: "11111111-2222-3333-4444-555555555555:7") == .site(profileID: id, siteID: 7))
        #expect(SpotlightEntries.route(forIdentifier: "11111111-2222-3333-4444-555555555555:7")?.url
            == URL(string: "qumara://site/11111111-2222-3333-4444-555555555555/7"))
        for garbage in [
            "", ":", "7", "11111111-2222-3333-4444-555555555555", "11111111-2222-3333-4444-555555555555:",
            "11111111-2222-3333-4444-555555555555:x", "11111111-2222-3333-4444-555555555555:7:8",
            "11111111-2222-3333-4444-555555555555:-7", "11111111-2222-3333-4444-555555555555:0",
            "11111111-2222-3333-4444-555555555555: 7", "11111111-2222-3333-4444-555555555555:+7",
            "not-a-uuid:7", "qumara://site/11111111-2222-3333-4444-555555555555/7",
        ] {
            #expect(SpotlightEntries.route(forIdentifier: garbage) == nil, "\(garbage)")
        }
    }
}
