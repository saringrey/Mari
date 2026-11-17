import SwiftUI
import MariCore

/// Browse and toggle built-in skills, and author custom ones. Enabled skills are
/// injected into every agent session as named instruction entries.
struct SkillsPane: View {
    @Environment(AppState.self) private var appState
    @State private var editing: AgentSkill?
    @State private var creating = false
    @State private var showingMarketplaces = false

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
                PillButton(title: "Marketplaces", kind: .quiet) { showingMarketplaces = true }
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
        .sheet(isPresented: $showingMarketplaces) {
            MarketplaceBrowser(showsCloseButton: true)
                .environment(appState)
                .frame(width: 680, height: 660)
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

/// The standard Anthropic and OpenAI catalogs, plus any marketplace the user adds.
/// Adding a skill copies it into the library, where it can be edited, toggled or deleted.
struct MarketplaceBrowser: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    /// The Settings pane sits inside its own scroll view, so it turns this off.
    var scrolling = true
    var showsCloseButton = false

    @State private var name = ""
    @State private var source = ""

    private var store: SkillStore { appState.skills }

    private var canAdd: Bool {
        MarketplaceCatalog.manifestURL(from: source) != nil && !store.isFetchingMarketplace
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, scrolling ? 20 : 0)
                .padding(.top, scrolling ? 18 : 0)
                .padding(.bottom, scrolling ? 6 : 16)
            if scrolling {
                ScrollView {
                    content
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                }
            } else {
                content
            }
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .tint(Theme.accentBright)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Marketplaces")
                    .font(Theme.display)
                    .foregroundStyle(Theme.text)
                Text("Standard skill catalogs from Anthropic and OpenAI. Add a skill to copy it into your library, where it is yours to edit, toggle or delete. Custom marketplaces load a JSON catalog from a URL you control.")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 520, alignment: .leading)
            }
            Spacer(minLength: 8)
            if showsCloseButton {
                IconButton(systemName: "xmark", label: "Close marketplaces", size: 26) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(store.marketplaces) { marketplace in
                marketplaceCard(marketplace)
            }
            addForm
        }
        .frame(maxWidth: 620, alignment: .leading)
    }

    private func marketplaceCard(_ marketplace: SkillMarketplace) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(marketplace.name)
                            .font(Theme.bodySmall.weight(.semibold))
                            .foregroundStyle(Theme.text)
                        Text(marketplace.publisher)
                            .font(Theme.caption)
                            .foregroundStyle(Theme.accentBright)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Theme.accentBright.opacity(0.12), in: Capsule())
                    }
                    Text(marketplace.summary)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if !marketplace.isBuiltIn {
                    Button("Refresh") { Task { await store.refresh(marketplace) } }
                        .buttonStyle(.mari(.quiet, size: .small))
                        .disabled(store.isFetchingMarketplace)
                    Button("Remove") { store.removeMarketplace(marketplace) }
                        .buttonStyle(.mari(.danger, size: .small))
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(marketplace.skills.enumerated()), id: \.element.id) { index, skill in
                    skillRow(skill, in: marketplace)
                    if index < marketplace.skills.count - 1 { Hairline().padding(.leading, 12) }
                }
            }
            .panelStyle()
        }
    }

    private func skillRow(_ skill: MarketplaceSkill, in marketplace: SkillMarketplace) -> some View {
        let installed = store.isInstalled(skill, in: marketplace)
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(skill.title)
                        .font(Theme.bodySmall.weight(.medium))
                        .foregroundStyle(Theme.text)
                    Text(skill.category.displayName)
                        .font(Theme.caption)
                        .foregroundStyle(Theme.textTertiary)
                }
                Text(skill.summary)
                    .font(Theme.caption)
                    .foregroundStyle(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if installed {
                Label("Added", systemImage: "checkmark")
                    .font(Theme.caption)
                    .foregroundStyle(Theme.success)
            } else {
                PillButton(title: "Add", kind: .quiet) { store.install(skill, from: marketplace) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var addForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Add a marketplace")
            Text("Serves JSON at an http(s) address: { \"name\": \"…\", \"publisher\": \"…\", \"skills\": [ { \"title\": \"…\", \"summary\": \"…\", \"body\": \"…\", \"category\": \"engineering\" } ] }")
                .font(Theme.caption)
                .foregroundStyle(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("Name (optional)", text: $name)
                    .textFieldStyle(.plain)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .fieldStyle(focused: false)
                    .frame(width: 180)
                    .accessibilityLabel("Marketplace name")
                TextField("https://example.com/skills.json", text: $source)
                    .textFieldStyle(.plain)
                    .font(Theme.monoSmall)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .fieldStyle(focused: false)
                    .accessibilityLabel("Marketplace catalog address")
                    .onSubmit { if canAdd { add() } }
                Button(store.isFetchingMarketplace ? "Adding…" : "Add") { add() }
                    .buttonStyle(.mari(size: .small))
                    .disabled(!canAdd)
            }
            if let error = store.marketplaceError { NoticeRow(text: error) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .panelStyle()
    }

    private func add() {
        let enteredName = name
        let enteredSource = source
        Task {
            await store.addMarketplace(name: enteredName, source: enteredSource)
            if store.marketplaceError == nil {
                name = ""
                source = ""
            }
        }
    }
}