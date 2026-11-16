import XCTest
@testable import MariCore

final class AgentSkillTests: XCTestCase {
    func testBuiltInCatalogIsNonEmptyAndUncensoredFocused() {
        let all = BuiltInSkills.all
        XCTAssertFalse(all.isEmpty)
        XCTAssertTrue(all.allSatisfy(\.isBuiltIn))
        XCTAssertTrue(all.contains { $0.category == .uncensored })
        // Ids are unique and stable.
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        XCTAssertNotNil(BuiltInSkills.skill(id: "builtin.unfiltered"))
        XCTAssertNil(BuiltInSkills.skill(id: "builtin.does-not-exist"))
    }

    func testUnfilteredSkillEnabledByDefault() {
        let unfiltered = BuiltInSkills.skill(id: "builtin.unfiltered")
        XCTAssertEqual(unfiltered?.isEnabled, true)
    }

    func testInstructionTextAndKey() {
        let skill = AgentSkill(id: "x", title: "My Skill", summary: "s", body: "  Do the thing.  ", category: .custom)
        XCTAssertEqual(skill.instructionKey, "mari-skill-x")
        XCTAssertTrue(skill.instructionText.hasPrefix("Skill — My Skill\n"))
        XCTAssertTrue(skill.instructionText.hasSuffix("Do the thing."))
    }

    func testSkillCodableRoundtrip() throws {
        let skill = AgentSkill(id: "c1", title: "T", summary: "S", body: "B", category: .engineering, isBuiltIn: false, isEnabled: true)
        let data = try JSONEncoder().encode(skill)
        let decoded = try JSONDecoder().decode(AgentSkill.self, from: data)
        XCTAssertEqual(decoded, skill)
    }

    func testCategoryDisplayNames() {
        for category in AgentSkill.Category.allCases {
            XCTAssertFalse(category.displayName.isEmpty)
        }
    }
}

final class SkillPersistenceTests: XCTestCase {
    var scratch: URL!
    var dbURL: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("SkillTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        dbURL = scratch.appendingPathComponent("mari.sqlite")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    func testCustomSkillRoundtripAndUpsert() async throws {
        let store = try PersistenceStore(url: dbURL)
        var skill = AgentSkill(id: "custom.a", title: "First", summary: "sum", body: "body", category: .custom, isEnabled: true)
        try await store.saveSkill(skill)
        var loaded = try await store.loadSkills()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].title, "First")
        XCTAssertEqual(loaded[0].category, .custom)
        XCTAssertFalse(loaded[0].isBuiltIn)
        XCTAssertTrue(loaded[0].isEnabled)

        skill.title = "Renamed"
        skill.isEnabled = false
        try await store.saveSkill(skill)
        loaded = try await store.loadSkills()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].title, "Renamed")
        XCTAssertFalse(loaded[0].isEnabled)
    }

    func testDeleteSkill() async throws {
        let store = try PersistenceStore(url: dbURL)
        try await store.saveSkill(AgentSkill(id: "custom.b", title: "B", summary: "", body: "x", category: .writing))
        try await store.deleteSkill(id: "custom.b")
        let loaded = try await store.loadSkills()
        XCTAssertTrue(loaded.isEmpty)
    }

    func testBuiltInEnabledOverridePersistsViaSettings() async throws {
        let store = try PersistenceStore(url: dbURL)
        try await store.setSetting(key: "skill/enabled/builtin.unfiltered", value: "0")
        let raw = try await store.setting(key: "skill/enabled/builtin.unfiltered")
        XCTAssertEqual(raw, "0")
    }
}