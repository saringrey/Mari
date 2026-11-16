import SwiftUI
import MariCore

/// Owns the agent skill library: built-in uncensored skills plus user-authored ones.
/// Enabled skills are injected into each agent session as named instruction entries.
@MainActor
@Observable
final class SkillStore {
    private(set) var skills: [AgentSkill] = BuiltInSkills.all
    var persistence: PersistenceStore?
    var error: String?

    var enabledSkills: [AgentSkill] { skills.filter(\.isEnabled) }
    var builtInSkills: [AgentSkill] { skills.filter(\.isBuiltIn) }
    var customSkills: [AgentSkill] { skills.filter { !$0.isBuiltIn } }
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