import SwiftUI
import MariCore

/// Owns the agent skill library: built-in uncensored skills plus user-authored ones.
/// Enabled skills are injected into each agent session as named instruction entries.
@MainActor
@Observable
final class SkillStore {
    private(set) var skills: [AgentSkill] = BuiltInSkills.all
    /// The two standard marketplaces, plus any the user added.
    private(set) var marketplaces: [SkillMarketplace] = BuiltInMarketplaces.all
    var persistence: PersistenceStore?
    var error: String?
    var marketplaceError: String?
    var isFetchingMarketplace = false

    private static let customMarketplacesKey = "skill/marketplaces/custom"

    var enabledSkills: [AgentSkill] { skills.filter(\.isEnabled) }
    var builtInSkills: [AgentSkill] { skills.filter(\.isBuiltIn) }
    var customSkills: [AgentSkill] { skills.filter { !$0.isBuiltIn } }
    var customMarketplaces: [SkillMarketplace] { marketplaces.filter { !$0.isBuiltIn } }
    var enabledCount: Int { enabledSkills.count }

    func restore() async {
        guard let persistence else { return }
        var merged = BuiltInSkills.all
        for index in merged.indices {
            if let raw = try? await persistence.setting(key: "skill/enabled/\(merged[index].id)") {
                merged[index].isEnabled = raw == "1"
            }
        }
        let custom = (try? await persistence.loadSkills()) ?? []
        skills = merged + custom
        if let raw = try? await persistence.setting(key: Self.customMarketplacesKey),
           let saved = try? JSONDecoder().decode([SkillMarketplace].self, from: Data(raw.utf8)) {
            marketplaces = BuiltInMarketplaces.all + saved.filter { !$0.isBuiltIn }
        }
    }

    // MARK: Marketplaces

    func isInstalled(_ skill: MarketplaceSkill, in marketplace: SkillMarketplace) -> Bool {
        skills.contains { $0.id == skill.installedID(in: marketplace.id) }
    }

    func installedCount(in marketplace: SkillMarketplace) -> Int {
        marketplace.skills.filter { isInstalled($0, in: marketplace) }.count
    }

    /// Copies a marketplace skill into the library. Install is idempotent: the copy keeps a
    /// marketplace-derived id, so adding it twice does not produce two entries.
    func install(_ skill: MarketplaceSkill, from marketplace: SkillMarketplace) {
        let installed = skill.agentSkill(marketplaceID: marketplace.id)
        guard !skills.contains(where: { $0.id == installed.id }) else { return }
        skills.append(installed)
        persist(installed)
    }

    /// Fetches a catalog from `source` and adds it as a custom marketplace.
    func addMarketplace(name: String, source: String) async {
        guard let url = MarketplaceCatalog.manifestURL(from: source) else {
            marketplaceError = MarketplaceError.invalidURL.userMessage
            return
        }
        isFetchingMarketplace = true
        marketplaceError = nil
        defer { isFetchingMarketplace = false }
        do {
            let manifest = try await MarketplaceCatalog().fetch(from: url)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            marketplaces.append(SkillMarketplace(
                id: "custom.\(UUID().uuidString.lowercased())",
                name: trimmed.isEmpty ? (manifest.name ?? url.host ?? "Custom marketplace") : trimmed,
                publisher: manifest.publisher ?? url.host ?? "Custom",
                summary: manifest.summary ?? "Added from \(url.absoluteString)",
                sourceURL: url.absoluteString, isBuiltIn: false, skills: manifest.skills))
            persistMarketplaces()
        } catch let error as MarketplaceError {
            marketplaceError = error.userMessage
        } catch {
            marketplaceError = error.localizedDescription
        }
    }

    /// Re-reads a custom marketplace's catalog, keeping skills already installed.
    func refresh(_ marketplace: SkillMarketplace) async {
        guard !marketplace.isBuiltIn, let source = marketplace.sourceURL,
              let url = MarketplaceCatalog.manifestURL(from: source) else { return }
        isFetchingMarketplace = true
        marketplaceError = nil
        defer { isFetchingMarketplace = false }
        do {
            let manifest = try await MarketplaceCatalog().fetch(from: url)
            guard let index = marketplaces.firstIndex(where: { $0.id == marketplace.id }) else { return }
            marketplaces[index].skills = manifest.skills
            if let summary = manifest.summary { marketplaces[index].summary = summary }
            persistMarketplaces()
        } catch let error as MarketplaceError {
            marketplaceError = error.userMessage
        } catch {
            marketplaceError = error.localizedDescription
        }
    }

    /// Removes a custom marketplace. Skills already copied from it stay in the library.
    func removeMarketplace(_ marketplace: SkillMarketplace) {
        guard !marketplace.isBuiltIn else { return }
        marketplaces.removeAll { $0.id == marketplace.id }
        persistMarketplaces()
    }

    private func persistMarketplaces() {
        guard let persistence, let data = try? JSONEncoder().encode(customMarketplaces) else { return }
        let raw = String(decoding: data, as: UTF8.self)
        Task { try? await persistence.setSetting(key: Self.customMarketplacesKey, value: raw) }
    }

    func skill(id: String) -> AgentSkill? {
        skills.first { $0.id == id }
    }

    func setEnabled(_ skill: AgentSkill, _ enabled: Bool) {
        guard let index = skills.firstIndex(where: { $0.id == skill.id }),
              skills[index].isEnabled != enabled else { return }
        skills[index].isEnabled = enabled
        persist(skills[index])
    }

    func toggle(_ skill: AgentSkill) {
        setEnabled(skill, !skill.isEnabled)
    }

    @discardableResult
    func addCustom(title: String, summary: String, body: String, category: AgentSkill.Category = .custom) -> AgentSkill {
        let skill = AgentSkill(
            id: "custom.\(UUID().uuidString)",
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            body: body, category: category, isBuiltIn: false, isEnabled: true)
        skills.append(skill)
        persist(skill)
        return skill
    }

    func update(_ skill: AgentSkill) {
        guard !skill.isBuiltIn, let index = skills.firstIndex(where: { $0.id == skill.id }) else { return }
        skills[index] = skill
        persist(skill)
    }

    func delete(_ skill: AgentSkill) {
        guard !skill.isBuiltIn else { return }
        skills.removeAll { $0.id == skill.id }
        guard let persistence else { return }
        Task { try? await persistence.deleteSkill(id: skill.id) }
    }

    private func persist(_ skill: AgentSkill) {
        guard let persistence else { return }
        Task {
            if skill.isBuiltIn {
                try? await persistence.setSetting(key: "skill/enabled/\(skill.id)", value: skill.isEnabled ? "1" : "0")
            } else {
                try? await persistence.saveSkill(skill)
            }
        }
    }
}