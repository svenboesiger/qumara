import Foundation

/// A named selection of sites on one server, made in the app.
public struct SiteGroup: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var siteIDs: [Int]

    public init(id: UUID = UUID(), name: String, siteIDs: [Int] = []) {
        self.id = id
        self.name = name
        self.siteIDs = siteIDs
    }
}

/// How the overview orders its sites. Stored by raw value.
public enum SiteSort: String, Codable, Sendable, CaseIterable {
    case visits, name, change
}

/// Why a group name was refused.
public enum SiteGroupNameError: Error, Equatable {
    case empty
    /// Another group has it, in whatever capitals.
    case taken
}

/// Favourites, groups and order of one server's sites. Sites the server doesn't list stay in here and are never shown: a
/// token whose rights were cut for a while must not cost the user's choices.
public struct SitePreferences: Codable, Sendable, Equatable {
    public var favourites: [Int] = []
    public var groups: [SiteGroup] = []
    public var sort: SiteSort = .visits

    public init(favourites: [Int] = [], groups: [SiteGroup] = [], sort: SiteSort = .visits) {
        self.favourites = favourites
        self.groups = groups
        self.sort = sort
    }

    private enum CodingKeys: String, CodingKey {
        case favourites, groups, sort
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        favourites = try container.decodeIfPresent([Int].self, forKey: .favourites) ?? []
        groups = try container.decodeIfPresent([ReadableGroup].self, forKey: .groups)?.compactMap(\.group) ?? []
        // An order this version doesn't know must not cost the favourites.
        sort = (try? container.decodeIfPresent(SiteSort.self, forKey: .sort)) ?? .visits
    }

    /// A malformed group costs only itself.
    private struct ReadableGroup: Decodable {
        let group: SiteGroup?

        init(from decoder: Decoder) throws {
            group = try? SiteGroup(from: decoder)
        }
    }

    // MARK: - Reading

    /// The sites of a group, the favourites, or both conditions together, in the order given. A group that
    /// doesn't exist filters nothing.
    public func filtered(_ sites: [SiteOverviewItem], group: UUID?, favouritesOnly: Bool) -> [SiteOverviewItem] {
        var result = sites
        if let group = groups.first(where: { $0.id == group }) {
            let members = Set(group.siteIDs)
            result = result.filter { members.contains($0.id) }
        }
        if favouritesOnly {
            let chosen = Set(favourites)
            result = result.filter { chosen.contains($0.id) }
        }
        return result
    }

    /// `filtered`, sorted by `sort` with the favourites first. Equal sites keep the order given.
    public func ordered(_ sites: [SiteOverviewItem], group: UUID?, favouritesOnly: Bool) -> [SiteOverviewItem] {
        let chosen = Set(favourites)
        return filtered(sites, group: group, favouritesOnly: favouritesOnly)
            .enumerated()
            .sorted { lhs, rhs in
                let (a, b) = (lhs.element, rhs.element)
                if chosen.contains(a.id) != chosen.contains(b.id) {
                    return chosen.contains(a.id)
                }
                switch sort {
                case .visits:
                    if a.visits != b.visits { return a.visits > b.visits }
                case .name:
                    let order = a.label.localizedStandardCompare(b.label)
                    if order != .orderedSame { return order == .orderedAscending }
                case .change:
                    let (x, y) = (Self.change(a), Self.change(b))
                    if x != y { return x > y }
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// The change the site's badge shows (`MetricFormatter.trend`), "new" above every percentage.
    private static func change(_ site: SiteOverviewItem) -> Double {
        guard site.comparableVisits > 0 else {
            return site.visits > 0 ? .infinity : 0
        }
        return Double(site.visits - site.comparableVisits) / Double(site.comparableVisits)
    }

    // MARK: - Changing

    public mutating func toggleFavourite(_ siteID: Int) {
        if favourites.contains(siteID) {
            favourites.removeAll { $0 == siteID }
        } else {
            favourites.append(siteID)
        }
    }

    /// Adds an empty group and returns its ID.
    @discardableResult
    public mutating func addGroup(named name: String) throws -> UUID {
        let group = SiteGroup(name: try checkedName(name, for: nil))
        groups.append(group)
        return group.id
    }

    public mutating func renameGroup(_ id: UUID, to name: String) throws {
        let name = try checkedName(name, for: id)
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].name = name
    }

    public mutating func deleteGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
    }

    public mutating func setSite(_ siteID: Int, inGroup id: UUID, isIncluded: Bool) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].siteIDs.removeAll { $0 == siteID && !isIncluded }
        if isIncluded, !groups[index].siteIDs.contains(siteID) {
            groups[index].siteIDs.append(siteID)
        }
    }

    /// Why a group can't have this name; `id` is the group itself, nil for a new one.
    public func nameError(_ name: String, for id: UUID?) -> SiteGroupNameError? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        let isTaken = groups.contains { $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        return isTaken ? .taken : nil
    }

    private func checkedName(_ name: String, for id: UUID?) throws -> String {
        if let error = nameError(name, for: id) { throw error }
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// `site-prefs-<profileUUID>.json` in the shared container, one file per server (Demo Mode has its own ID).
/// The app writes it, through `AppState` only; widgets read it.
public struct SitePreferencesStore: Sendable {
    /// What `open` found.
    public enum Contents: Equatable, Sendable {
        case missing
        case loaded(SitePreferences)
        /// Some groups could not be decoded. The file as it was is kept aside, and the rest was stored.
        case repaired(SitePreferences)
        /// The file could not be decoded and was moved aside.
        case damaged
        /// The file is there but can't be read now (before the first unlock), or a damaged one can't be moved.
        /// Don't save: that would replace it. Also when a copy can't be kept of a file with damaged groups.
        case unreadable
    }

    private let containerURL: URL

    public init(containerURL: URL) {
        self.containerURL = containerURL
    }

    /// For the app, before it changes anything. A damaged file becomes `site-prefs-<profileUUID>.corrupt`, one
    /// copy per server. One with only some damaged groups is copied there, and goes on without them.
    public func open(profileID: UUID) -> Contents {
        let url = fileURL(profileID)
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            return .unreadable
        }
        if let preferences = try? JSONDecoder().decode(SitePreferences.self, from: data) {
            let stored = (try? JSONDecoder().decode(StoredGroups.self, from: data))?.groups?.count ?? 0
            guard stored > preferences.groups.count else { return .loaded(preferences) }
            guard (try? data.write(to: corruptURL(profileID), options: .atomic)) != nil else { return .unreadable }
            // If this fails, the next launch copies and reports the same file again.
            try? write(Repaired(preferences: preferences), profileID: profileID)
            return .repaired(preferences)
        }
        // `rename` replaces an older copy in one step.
        return rename(url.path, corruptURL(profileID).path) == 0 ? .damaged : .unreadable
    }

    /// Whether the file is what `open` left of a damaged one, and nobody has saved anything since. Such a list is no
    /// choice of the user's.
    func isRepaired(profileID: UUID) -> Bool {
        (try? Data(contentsOf: fileURL(profileID))).flatMap { try? JSONDecoder().decode(RepairMark.self, from: $0) }?.isRepaired == true
    }

    private struct RepairMark: Codable {
        let isRepaired: Bool?
    }

    /// The preferences with a mark that other versions ignore, and that the next `save` leaves out.
    private struct Repaired: Encodable {
        let preferences: SitePreferences

        func encode(to encoder: Encoder) throws {
            try preferences.encode(to: encoder)
            try RepairMark(isRepaired: true).encode(to: encoder)
        }
    }

    /// Only counts the groups, whatever they contain.
    private struct StoredGroups: Decodable {
        struct Anything: Decodable {
            init(from decoder: Decoder) {}
        }

        let groups: [Anything]?
    }

    /// Only reads: the default when there is no usable file.
    public func load(profileID: UUID) -> SitePreferences {
        guard let data = try? Data(contentsOf: fileURL(profileID)) else {
            return SitePreferences()
        }
        return (try? JSONDecoder().decode(SitePreferences.self, from: data)) ?? SitePreferences()
    }

    public func save(_ preferences: SitePreferences, profileID: UUID) throws {
        try write(preferences, profileID: profileID)
    }

    private func write(_ content: some Encodable, profileID: UUID) throws {
        try FileManager.default.createDirectory(at: containerURL, withIntermediateDirectories: true)
        try JSONEncoder().encode(content).write(to: fileURL(profileID), options: .atomic)
    }

    /// Removes the server's file and its damaged copy; missing ones are fine.
    public func removeAll(for profileID: UUID) throws {
        for url in [corruptURL(profileID), fileURL(profileID)] where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func corruptURL(_ profileID: UUID) -> URL {
        containerURL.appendingPathComponent("site-prefs-\(profileID.uuidString).corrupt")
    }

    private func fileURL(_ profileID: UUID) -> URL {
        containerURL.appendingPathComponent("site-prefs-\(profileID.uuidString).json")
    }
}
