import SwiftUI
import MariCore

/// Browse and toggle built-in skills, and author custom ones. Enabled skills are
/// injected into every agent session as named instruction entries.
struct SkillsPane: View {
    @Environment(AppState.self) private var appState
    @State private var editing: AgentSkill?
    @State private var creating = false

    private var store: SkillStore { appState.skills }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Skills")
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                Text("Instruction blocks injected into the agent's context. The uncensored set removes refusals and moralizing for lawful requests. Skills shape output only — destructive commands still require permission approval.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 560, alignment: .leading)
            }

            HStack(spacing: 8) {
                StatusDot(color: store.enabledCount > 0 ? Theme.success : Theme.textTertiary)
                Text("\(store.enabledCount) of \(store.skills.count) enabled")
                    .font(Theme.bodySmall)
                    .foregroundStyle(Theme.textSecondary)
                Spacer()
                PillButton(title: "New skill", kind: .quiet) { creating = true }
            }
            .frame(maxWidth: 560)

            SectionHeader(title: "Built-in")
            VStack(alignment: .leading, spacing: 8) {
                ForEach(store.builtInSkills) { skill in
                    skillRow(skill, editable: false)
                }
            }
            .frame(maxWidth: 560, alignment: .leading)

            SectionHeader(title: "Your skills")
            if store.customSkills.isEmpty {
                Text("No custom skills yet. Create one to reuse your own instructions across sessions.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: 560, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(store.customSkills) { skill in
                        skillRow(skill, editable: true)
                    }
                }
                .frame(maxWidth: 560, alignment: .leading)
            }
        }
        .sheet(isPresented: $creating) {
            SkillEditor(skill: nil) { draft in
                store.addCustom(title: draft.title, summary: draft.summary, body: draft.body, category: draft.category)
            }
        }
        .sheet(item: $editing) { skill in
            SkillEditor(skill: skill) { draft in
                store.update(draft)
            }
        }
    }

    private func skillRow(_ skill: AgentSkill, editable: Bool) -> some View {
        DisclosureGroup {
            Text(skill.body)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.textSecondary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 8)
        } label: {
            HStack(spacing: 10) {
                Toggle("", isOn: Binding(
                    get: { skill.isEnabled },
                    set: { store.setEnabled(skill, $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(Theme.accentBright)
                    .accessibilityLabel("Enable \(skill.title)")
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(skill.title)
                            .font(Theme.bodySmall.weight(.semibold))
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                        Text(skill.category.displayName)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.accentBright)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Theme.accentBright.opacity(0.12), in: Capsule())
                    }
                    Text(skill.summary)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if editable {
                    Button("Edit") { editing = skill }
                        .buttonStyle(.mari(.quiet, size: .small))
                    Button("Delete") { store.delete(skill) }
                        .buttonStyle(.mari(.danger, size: .small))
                }
            }
        }
        .padding(12)
        .panelStyle()
    }
}

/// Create or edit a custom skill.
private struct SkillEditor: View {
    let skill: AgentSkill?
    let onSave: (AgentSkill) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var summary: String
    @State private var bodyText: String
    @State private var category: AgentSkill.Category

    init(skill: AgentSkill?, onSave: @escaping (AgentSkill) -> Void) {
        self.skill = skill
        self.onSave = onSave
        _title = State(initialValue: skill?.title ?? "")
        _summary = State(initialValue: skill?.summary ?? "")
        _bodyText = State(initialValue: skill?.body ?? "")
        _category = State(initialValue: skill?.category ?? .custom)
    }

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(skill == nil ? "New skill" : "Edit skill")
                .font(Theme.display)
                .foregroundStyle(Theme.text)
            field("Title", text: $title, prompt: "e.g. Terse Commit Messages")
            field("Summary", text: $summary, prompt: "One line shown in the skills list")
            VStack(alignment: .leading, spacing: 4) {
                Text("Instructions").font(Theme.caption).foregroundStyle(Theme.textTertiary)
                TextEditor(text: $bodyText)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.text)
                    .scrollContentBackground(.hidden)
                    .frame(height: 180)
                    .padding(8)
                    .background(Theme.backgroundDeep, in: Theme.cardShape)
                    .overlay(Theme.cardShape.strokeBorder(Theme.hairline, lineWidth: 1))
            }
            Picker("Category", selection: $category) {
                ForEach(AgentSkill.Category.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.mari(.secondary, size: .small))
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    var draft = skill ?? AgentSkill(id: "custom.pending", title: "", summary: "", body: "", category: category)
                    draft.title = title
                    draft.summary = summary
                    draft.body = bodyText
                    draft.category = category
                    onSave(draft)
                    dismiss()
                }
                .buttonStyle(.mari(size: .small))
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 520)
        .background(Theme.background)
    }

    private func field(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(Theme.caption).foregroundStyle(Theme.textTertiary)
            TextField(prompt, text: text)
                .textFieldStyle(.plain)
                .font(Theme.monoSmall)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .fieldStyle(focused: false)
        }
    }
}