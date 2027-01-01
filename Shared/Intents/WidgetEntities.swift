import AppIntents
import Foundation
import UjelangCore

/// Selectable Matomo site entity (`"<profileUUID>:<siteID>"`) for single-site widget configuration.
struct SiteWidgetEntity: AppEntity, Sendable, Hashable {
    let id: String
    let profileID: UUID
    let siteID: Int
    let siteName: String
    let profileName: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Site")
    }

    static var defaultQuery: SiteWidgetEntityQuery {
        SiteWidgetEntityQuery()
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(siteName)", subtitle: "\(profileName)")
    }

    init(profileID: UUID, profileName: String, siteID: Int, siteName: String) {
        self.id = "\(profileID.uuidString):\(siteID)"
        self.profileID = profileID
        self.siteID = siteID
        self.siteName = siteName
        self.profileName = profileName
    }
}

/// Entity query surfacing all cached live sites alongside Demo Mode sites for App Review and offline selection.
struct SiteWidgetEntityQuery: EntityQuery, Sendable {
    func entities(for identifiers: [String]) async throws -> [SiteWidgetEntity] {
        let wanted = Set(identifiers)
        var byID: [String: SiteWidgetEntity] = [:]
        for entity in loadAllEntities() where wanted.contains(entity.id) {
            byID[entity.id] = entity
        }
        let missing = identifiers.filter { byID[$0] == nil }
        if !missing.isEmpty {
            // A pinned site missing from the cache (cleared cache, cache schema bump) keeps its widget
            // configured as long as its profile still exists; the timeline fills in the real name.
            let profiles = ProfileRegistry(containerURL: UjelangIdentifiers.sharedContainerURL()).load().profiles
            for identifier in missing {
                if let entity = Self.synthesizedEntity(for: identifier, profiles: profiles) {
                    byID[identifier] = entity
                }
            }
        }
        return identifiers.compactMap { byID[$0] }
    }

    /// `"<uuid>:<site id>"` of an existing profile → a placeholder entity named "Site N".
    static func synthesizedEntity(for identifier: String, profiles: [ServerProfile]) -> SiteWidgetEntity? {
        let parts = identifier.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let profileID = UUID(uuidString: String(parts[0])),
              let siteID = Int(parts[1]),
              siteID > 0,
              let profile = profiles.first(where: { $0.id == profileID })
        else {
            return nil
        }
        return SiteWidgetEntity(
            profileID: profile.id,
            profileName: profile.name,
            siteID: siteID,
            siteName: String(localized: "Site \(siteID)")
        )
    }

    func suggestedEntities() async throws -> [SiteWidgetEntity] {
        loadAllEntities()
    }

    private func loadAllEntities() -> [SiteWidgetEntity] {
        let containerURL = UjelangIdentifiers.sharedContainerURL()
        let registry = ProfileRegistry(containerURL: containerURL)
        let cache = SnapshotCache(containerURL: containerURL)
        let state = registry.load()

        var entities: [SiteWidgetEntity] = []
        var seenIDs = Set<String>()

        for profile in state.profiles {
            let cachedSites = cache.loadSites(for: profile.id)
            let sites: [MatomoSite]
            if !cachedSites.isEmpty {
                sites = cachedSites
            } else if let overview = cache.loadOverview(profileID: profile.id, period: .today)
                ?? cache.loadOverview(profileID: profile.id, period: .yesterday)
            {
                sites = overview.sites.map { MatomoSite(id: $0.id, name: $0.label, mainURL: $0.mainURL) }
            } else {
                sites = []
            }

            for site in sites {
                let entity = SiteWidgetEntity(
                    profileID: profile.id,
                    profileName: profile.name,
                    siteID: site.id,
                    siteName: site.name
                )
                if seenIDs.insert(entity.id).inserted {
                    entities.append(entity)
                }
            }
        }

        for site in DemoDataProvider.sites {
            let entity = SiteWidgetEntity(
                profileID: DemoDataProvider.demoProfileID,
                profileName: DemoDataProvider.demoProfile.name,
                siteID: site.id,
                siteName: site.name
            )
            if seenIDs.insert(entity.id).inserted {
                entities.append(entity)
            }
        }

        return entities
    }
}

/// Selectable Matomo server profile entity (`"<profileUUID>"`) for multi-site widget configuration.
struct ProfileWidgetEntity: AppEntity, Sendable, Hashable {
    let id: String
    let profileID: UUID
    let name: String
    let subtitle: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "Server")
    }

    static var defaultQuery: ProfileWidgetEntityQuery {
        ProfileWidgetEntityQuery()
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(subtitle)")
    }

    init(profile: ServerProfile) {
        self.id = profile.id.uuidString
        self.profileID = profile.id
        self.name = profile.name
        if profile.id == DemoDataProvider.demoProfileID {
            self.subtitle = String(localized: "Sample analytics data")
        } else {
            self.subtitle = profile.baseURL.host(percentEncoded: false) ?? profile.baseURL.absoluteString
        }
    }
}

/// Entity query surfacing all configured Matomo servers plus the offline Demo profile.
struct ProfileWidgetEntityQuery: EntityQuery, Sendable {
    func entities(for identifiers: [String]) async throws -> [ProfileWidgetEntity] {
        let wanted = Set(identifiers)
        var byID: [String: ProfileWidgetEntity] = [:]
        for entity in loadAllEntities() where wanted.contains(entity.id) {
            byID[entity.id] = entity
        }
        return identifiers.compactMap { byID[$0] }
    }

    func suggestedEntities() async throws -> [ProfileWidgetEntity] {
        loadAllEntities()
    }

    private func loadAllEntities() -> [ProfileWidgetEntity] {
        let containerURL = UjelangIdentifiers.sharedContainerURL()
        let state = ProfileRegistry(containerURL: containerURL).load()

        var entities = state.profiles.map(ProfileWidgetEntity.init(profile:))
        entities.append(ProfileWidgetEntity(profile: DemoDataProvider.demoProfile))
        return entities
    }
}
