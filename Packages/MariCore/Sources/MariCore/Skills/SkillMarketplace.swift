import Foundation

/// One skill offered by a marketplace. Adding it copies the instructions into the
/// library, so a marketplace can change or disappear without touching what the user enabled.
public struct MarketplaceSkill: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var summary: String
    public var body: String
    public var category: AgentSkill.Category

    public init(id: String, title: String, summary: String, body: String,
                category: AgentSkill.Category = .custom) {
        self.id = id
        self.title = title
        self.summary = summary
        self.body = body
        self.category = category
    }

    private enum CodingKeys: String, CodingKey { case id, title, summary, body, category }

    /// Lenient on purpose: a catalog written by hand may omit the id, the summary or use a
    /// category Mari does not know. None of that should stop the rest of the catalog loading.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        title = try container.decode(String.self, forKey: .title)
        let rawID = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        id = rawID.isEmpty ? Self.slug(title) : rawID
        summary = try container.decodeIfPresent(String.self, forKey: .summary) ?? ""
        body = try container.decodeIfPresent(String.self, forKey: .body) ?? title
        let rawCategory = try container.decodeIfPresent(String.self, forKey: .category) ?? ""
        category = AgentSkill.Category(rawValue: rawCategory.lowercased()) ?? .custom
    }

    /// The id a copy of this skill gets in the library, so re-adding it is a no-op.
    public func installedID(in marketplaceID: String) -> String { "market.\(marketplaceID).\(id)" }

    public func agentSkill(marketplaceID: String) -> AgentSkill {
        AgentSkill(id: installedID(in: marketplaceID), title: title, summary: summary,
                   body: body, category: category, isBuiltIn: false, isEnabled: true)
    }

    static func slug(_ text: String) -> String {
        let lowered = text.lowercased()
        let mapped = lowered.map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        let collapsed = String(mapped).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return collapsed.isEmpty ? "skill" : collapsed
    }
}

/// A catalog of skills: the two standard ones Mari ships with, and any the user adds.
public struct SkillMarketplace: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var name: String
    public var publisher: String
    public var summary: String
    /// Where the catalog lives. `nil` for the marketplaces bundled with the app.
    public var sourceURL: String?
    public var isBuiltIn: Bool
    public var skills: [MarketplaceSkill]

    public init(id: String, name: String, publisher: String, summary: String,
                sourceURL: String? = nil, isBuiltIn: Bool = false,
                skills: [MarketplaceSkill] = []) {
        self.id = id
        self.name = name
        self.publisher = publisher
        self.summary = summary
        self.sourceURL = sourceURL
        self.isBuiltIn = isBuiltIn
        self.skills = skills
    }
}

/// The JSON a custom marketplace address must serve. Only `skills` is required.
public struct MarketplaceManifest: Codable, Sendable, Equatable {
    public var name: String?
    public var publisher: String?
    public var summary: String?
    public var skills: [MarketplaceSkill]

    public init(name: String? = nil, publisher: String? = nil, summary: String? = nil,
                skills: [MarketplaceSkill]) {
        self.name = name
        self.publisher = publisher
        self.summary = summary
        self.skills = skills
    }
}

public enum MarketplaceError: Error, Sendable, Equatable {
    case invalidURL
    case network(String)
    case badResponse(Int)
    case decoding
    case empty

    public var userMessage: String {
        switch self {
        case .invalidURL: return "Enter an http or https address for the marketplace catalog."
        case .network(let detail): return "Could not reach that marketplace. \(detail)"
        case .badResponse(let code): return "The marketplace returned an unexpected response (HTTP \(code))."
        case .decoding: return "The marketplace sent JSON Mari could not read."
        case .empty: return "That marketplace has no skills in it."
        }
    }
}

/// Reads a marketplace catalog from a URL. Read-only: installing a skill is `SkillStore`'s job.
public struct MarketplaceCatalog: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// The URL in `text`, or `nil` when it is not an http(s) address with a host.
    public static func manifestURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    public static func parse(_ data: Data) throws -> MarketplaceManifest {
        guard let manifest = try? JSONDecoder().decode(MarketplaceManifest.self, from: data) else {
            throw MarketplaceError.decoding
        }
        guard !manifest.skills.isEmpty else { throw MarketplaceError.empty }
        return manifest
    }

    public func fetch(from url: URL) async throws -> MarketplaceManifest {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw MarketplaceError.network(error.localizedDescription)
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw MarketplaceError.badResponse((response as? HTTPURLResponse)?.statusCode ?? 0)
        }
        return try Self.parse(data)
    }
}

/// The marketplaces Mari ships with. Anthropic's public skill set and OpenAI's Codex-style set.
/// Adding one copies the instructions into the user's library; nothing is fetched at runtime.
public enum BuiltInMarketplaces {
    public static let anthropic = SkillMarketplace(
        id: "anthropic",
        name: "Anthropic Skills",
        publisher: "Anthropic",
        summary: "The general-purpose skills Anthropic publishes — skill authoring, artifacts, documents and agent tooling.",
        sourceURL: "https://github.com/anthropics/skills",
        isBuiltIn: true,
        skills: [
            MarketplaceSkill(
                id: "skill-creator",
                title: "Skill Creator",
                summary: "Author a new skill: when to use it, what it does, and how to verify it.",
                body: """
                Write skills as a short, testable instruction block. State exactly when the skill \
                applies, the concrete steps it performs, and what a finished result looks like. \
                Keep the body procedural and specific; leave out background the model does not need. \
                Check the skill against a real example before calling it done.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "artifacts-builder",
                title: "Artifacts Builder",
                summary: "Build a self-contained interactive HTML artifact that runs in one file.",
                body: """
                Produce a single self-contained document: markup, styles and script together, no \
                external build step. Prefer native HTML elements and inline SVG over heavy libraries. \
                Match the requested density and palette, keep the layout responsive, and verify it \
                opens and works by reading the file back rather than assuming it renders.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "canvas-design",
                title: "Canvas Design",
                summary: "Compose layout, type and color for a visual piece with clear intent.",
                body: """
                Treat every visual piece as a composition: choose one dominant idea, one palette, and \
                a type scale, then make the spacing consistent. Favor generous negative space and a \
                single focal element over decorative noise. Describe the design system you used when \
                you explain the result.
                """,
                category: .writing),
            MarketplaceSkill(
                id: "webapp-testing",
                title: "Web App Testing",
                summary: "Drive a running web app, find the real failure, fix the cause.",
                body: """
                Test the app the way a user reaches it: start the server, load the page, exercise the \
                flow that matters, and read the console and network log for errors. Reproduce a failure \
                before changing code, fix its cause rather than the symptom, then repeat that one check. \
                Report what actually ran and what could not be run.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "mcp-builder",
                title: "MCP Server Builder",
                summary: "Build a Model Context Protocol server with tight, well-described tools.",
                body: """
                Implement MCP servers with a small, purpose-named tool set: each tool gets a precise \
                description, a typed input schema, and a structured result or a clean error. Validate \
                inputs before acting, keep side effects explicit, and never return secrets in output. \
                Test the handshake and one call per tool.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "docs",
                title: "Document Drafting",
                summary: "Draft and revise .docx-style documents with a clear outline and voice.",
                body: """
                Draft documents from an outline: purpose, sections in reading order, and a specific \
                closing. Use headings for structure, short paragraphs for argument, and one voice \
                throughout. When revising, preserve the author's meaning and cut filler rather than \
                adding new claims.
                """,
                category: .writing),
            MarketplaceSkill(
                id: "slides",
                title: "Slide Decks",
                summary: "Build presentation decks where each slide carries one message.",
                body: """
                Structure a deck around one claim per slide, with the evidence for it directly below. \
                Write slide titles as statements, not labels. Keep body text to a few lines, put detail \
                in speaker notes, and keep one visual language across every slide.
                """,
                category: .writing),
            MarketplaceSkill(
                id: "spreadsheets",
                title: "Spreadsheet Analysis",
                summary: "Read, transform and summarize tabular data without breaking formulas.",
                body: """
                Work with tabular data carefully: inspect the real headers and types first, then transform \
                with explicit column references rather than position. Preserve formulas and formatting the \
                user depends on, keep a raw copy of the input, and state the row counts before and after \
                any filter so a dropped row is visible.
                """,
                category: .research),
        ])

    public static let openAI = SkillMarketplace(
        id: "openai",
        name: "OpenAI Codex Skills",
        publisher: "OpenAI",
        summary: "The Codex-style working set — review, tests, refactors and CI triage for coding agents.",
        sourceURL: "https://github.com/openai/skills",
        isBuiltIn: true,
        skills: [
            MarketplaceSkill(
                id: "code-review",
                title: "Strict Code Review",
                summary: "Review a diff for defects first, style second, with file and line references.",
                body: """
                Review the change itself, not the whole repository: read the diff, then enough of the \
                surrounding code to judge it. Report correctness, security and data-integrity problems \
                first with file and line, then maintainability. Say plainly when the change is fine; do \
                not invent findings to fill a report.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "test-first",
                title: "Test-Driven Fix",
                summary: "Reproduce with a failing test, fix the cause, keep the test.",
                body: """
                Before changing behavior, write or find a check that fails for the reported reason. Make \
                the smallest change that fixes the cause, then run that check again. Do not weaken the \
                assertion, skip the test or swallow the error to get green. Report the exact command and \
                its result.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "safe-refactor",
                title: "Safe Refactor",
                summary: "Restructure code in reviewable steps without changing behavior.",
                body: """
                Refactor in small, behavior-preserving steps: extract, rename, then move, verifying after \
                each one. Keep the public interface stable unless the user asked to change it, and leave \
                unrelated formatting alone. If a refactor would require a behavior change, stop and say so \
                instead of folding it in silently.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "api-contract",
                title: "API Contract Design",
                summary: "Design endpoints with explicit inputs, errors and versioning.",
                body: """
                Specify an interface before implementing it: the exact request shape, the success payload, \
                every error case with its status, and what is guaranteed stable across versions. Name \
                fields for their meaning, validate at the boundary, and keep the same rules in client and \
                server code.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "docs-writer",
                title: "Reference Documentation",
                summary: "Document what the code does now, in the reader's order of need.",
                body: """
                Write documentation a new maintainer can act on: what the component is for, how to run it, \
                the interfaces with an example, and the failure modes worth knowing. Describe the code as \
                it is, not as it should be. Delete claims you cannot verify.
                """,
                category: .writing),
            MarketplaceSkill(
                id: "ci-triage",
                title: "CI Triage",
                summary: "Find the first real failure in a build log and fix that, not the noise.",
                body: """
                Read a failing build from the first error forward and identify the earliest real failure, \
                ignoring cascades and warnings that follow it. Reproduce it locally with the narrowest \
                command, fix the cause, and rerun the affected check only. State which failures were \
                environmental and were not fixed.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "sql-optimizer",
                title: "SQL Optimizer",
                summary: "Make a slow query fast with indexes and shape, not guesswork.",
                body: """
                Measure before changing: look at the query plan, row estimates and the indexes that exist. \
                Fix the shape of the query first (filters, join order, avoiding repeated work), then add the \
                narrowest index that serves it. Re-measure and report the before and after, rather than \
                claiming a speedup you did not observe.
                """,
                category: .engineering),
            MarketplaceSkill(
                id: "frontend-polish",
                title: "Frontend Polish",
                summary: "Tighten spacing, hierarchy and interaction states without restyling everything.",
                body: """
                Fix the interface in the order a user notices it: alignment and spacing on one grid, then \
                type hierarchy, then hover, focus and disabled states, then motion. Reuse the existing \
                tokens and components instead of introducing a second visual language, and change no more \
                than the task needs.
                """,
                category: .engineering),
        ])

    public static let all: [SkillMarketplace] = [anthropic, openAI]
}
