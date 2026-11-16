import XCTest
@testable import MariCore

final class PersistenceStoreTests: XCTestCase {
    var scratch: URL!
    var dbURL: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("PersistenceTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        dbURL = scratch.appendingPathComponent("mari.sqlite")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    func testChatSessionRoundtripAndMessageOrdering() async throws {
        let store = try PersistenceStore(url: dbURL)
        let id = UUID()
        let created = Date(timeIntervalSince1970: 1_000_000)
        try await store.saveChatSession(ChatSessionSnapshot(
            id: id, title: "Hello", createdAt: created, updatedAt: created,
            modelID: "llama", promptTokens: 10, completionTokens: 20, costUSD: 0.001))
        try await store.appendChatMessage(sessionID: id, message: ChatMessageSnapshot(
            id: UUID(), role: "user", text: "hi", createdAt: created))
        try await store.appendChatMessage(sessionID: id, message: ChatMessageSnapshot(
            id: UUID(), role: "assistant", text: "hello!", createdAt: created.addingTimeInterval(1)))

        let sessions = try await store.loadChatSessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].title, "Hello")
        XCTAssertEqual(sessions[0].modelID, "llama")
        XCTAssertEqual(sessions[0].promptTokens, 10)
        XCTAssertEqual(sessions[0].costUSD, 0.001, accuracy: 1e-9)

        let messages = try await store.loadChatMessages(sessionID: id)
        XCTAssertEqual(messages.map(\.role), ["user", "assistant"])
        XCTAssertEqual(messages.map(\.text), ["hi", "hello!"])
    }

    func testSaveIsUpsert() async throws {
        let store = try PersistenceStore(url: dbURL)
        let id = UUID()
        let date = Date()
        try await store.saveChatSession(ChatSessionSnapshot(id: id, title: "v1", createdAt: date, updatedAt: date))
        try await store.saveChatSession(ChatSessionSnapshot(id: id, title: "v2", createdAt: date, updatedAt: date, costUSD: 0.5))
        let sessions = try await store.loadChatSessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].title, "v2")
        XCTAssertEqual(sessions[0].costUSD, 0.5, accuracy: 1e-9)
    }

    func testThreadSnapshotRestoresEveryTurnInOrder() async throws {
        let store = try PersistenceStore(url: dbURL)
        let id = UUID()
        let date = Date(timeIntervalSince1970: 1_000_000)
        let session = ChatSessionSnapshot(id: id, title: "Thread", createdAt: date, updatedAt: date)
        let first = ChatMessageSnapshot(id: UUID(), role: "user", text: "Remember blue", createdAt: date)
        var reply = ChatMessageSnapshot(id: UUID(), role: "assistant", text: "", createdAt: date)
        try await store.saveChatSession(session, messages: [first, reply])
        reply.text = "I’ll remember blue."
        let followUp = ChatMessageSnapshot(id: UUID(), role: "user", text: "Which color?", createdAt: date)
        let expected = [first, reply, followUp]
        try await store.saveChatSession(session, messages: expected)

        let reopened = try PersistenceStore(url: dbURL)
        let restored = try await reopened.loadChatMessages(sessionID: id)
        XCTAssertEqual(restored, expected)
    }

    func testKnowledgeUpsertsAndRestoresFullTranscript() async throws {
        let store = try PersistenceStore(url: dbURL)
        let transcript = "user: Opening turn.\n" + String(repeating: "x", count: 15_000) + "\nassistant: Closing turn."
        try await store.saveKnowledge(.init(id: "chat/test", title: "First", transcript: "Old transcript"))
        let entry = ConversationKnowledge(id: "chat/test", title: "Updated", transcript: transcript,
                                          savedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try await store.saveKnowledge(entry)
        let reopened = try PersistenceStore(url: dbURL)
        let entries = try await reopened.loadKnowledge()
        XCTAssertEqual(entries, [entry])
        XCTAssertTrue(entry.agentContext.contains("Opening turn"))
        XCTAssertTrue(entry.agentContext.contains("Closing turn"))
        XCTAssertFalse(entry.agentContext.contains(transcript))
        try await reopened.deleteKnowledge(id: entry.id)
        let remaining = try await store.loadKnowledge()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testDeleteCascadesMessages() async throws {
        let store = try PersistenceStore(url: dbURL)
        let id = UUID()
        let date = Date()
        try await store.saveChatSession(ChatSessionSnapshot(id: id, title: "t", createdAt: date, updatedAt: date))
        try await store.appendChatMessage(sessionID: id, message: ChatMessageSnapshot(id: UUID(), role: "user", text: "x", createdAt: date))
        try await store.deleteChatSession(id: id)
        let messages = try await store.loadChatMessages(sessionID: id)
        XCTAssertTrue(messages.isEmpty)
        let sessions = try await store.loadChatSessions()
        XCTAssertTrue(sessions.isEmpty)
    }

    func testPersistenceSurvivesReopen() async throws {
        let id = UUID()
        let date = Date()
        do {
            let store = try PersistenceStore(url: dbURL)
            try await store.saveChatSession(ChatSessionSnapshot(id: id, title: "durable", createdAt: date, updatedAt: date))
            try await store.setSetting(key: "model", value: "llama-3.3")
        }
        let reopened = try PersistenceStore(url: dbURL)
        let sessions = try await reopened.loadChatSessions()
        XCTAssertEqual(sessions.map(\.title), ["durable"])
        let model = try await reopened.setting(key: "model")
        XCTAssertEqual(model, "llama-3.3")
    }

    func testSettingsUpsertAndDelete() async throws {
        let store = try PersistenceStore(url: dbURL)
        try await store.setSetting(key: "k", value: "a")
        try await store.setSetting(key: "k", value: "b")
        let value = try await store.setting(key: "k")
        XCTAssertEqual(value, "b")
        try await store.deleteSetting(key: "k")
        let gone = try await store.setting(key: "k")
        XCTAssertNil(gone)
    }

    func testAgentSessionAndMessageRoundtrip() async throws {
        let store = try PersistenceStore(url: dbURL)
        let date = Date()
        try await store.saveAgentSession(AgentSessionSnapshot(
            id: "ses_123", title: "Build feature", directory: "/tmp/proj",
            createdAt: date, updatedAt: date, modelID: "venice/glm", costUSD: 0.02))
        try await store.appendAgentMessage(sessionID: "ses_123", message: AgentMessageSnapshot(
            id: "msg_1", seq: 0, kind: "text", payload: "{\"text\":\"working\"}", createdAt: date))
        try await store.appendAgentMessage(sessionID: "ses_123", message: AgentMessageSnapshot(
            id: "tool_1", seq: 1, kind: "tool", payload: "{\"name\":\"bash\"}", createdAt: date))

        let sessions = try await store.loadAgentSessions()
        XCTAssertEqual(sessions.count, 1)
        XCTAssertEqual(sessions[0].id, "ses_123")
        XCTAssertEqual(sessions[0].directory, "/tmp/proj")
        let messages = try await store.loadAgentMessages(sessionID: "ses_123")
        XCTAssertEqual(messages.map(\.seq), [0, 1])
        XCTAssertEqual(messages.map(\.kind), ["text", "tool"])
    }

    func testExportImportRoundtripUnderNewID() async throws {
        let store = try PersistenceStore(url: dbURL)
        let id = UUID()
        let date = Date(timeIntervalSince1970: 2_000_000)
        try await store.saveChatSession(ChatSessionSnapshot(id: id, title: "export me", createdAt: date, updatedAt: date))
        try await store.appendChatMessage(sessionID: id, message: ChatMessageSnapshot(id: UUID(), role: "user", text: "q", createdAt: date))
        try await store.appendChatMessage(sessionID: id, message: ChatMessageSnapshot(id: UUID(), role: "assistant", text: "a", createdAt: date))

        let data = try await store.exportChatSession(id: id)
        let newID = try await store.importChatSession(data)
        XCTAssertNotEqual(newID, id)

        let sessions = try await store.loadChatSessions()
        XCTAssertEqual(sessions.count, 2)
        let imported = try await store.loadChatMessages(sessionID: newID)
        XCTAssertEqual(imported.map(\.text), ["q", "a"])
        let original = try await store.loadChatMessages(sessionID: id)
        XCTAssertEqual(original.count, 2)
    }

    func testImportRejectsGarbageAndWrongVersion() async throws {
        let store = try PersistenceStore(url: dbURL)
        do {
            _ = try await store.importChatSession(Data("not json".utf8))
            XCTFail("expected corruptExport")
        } catch let error as PersistenceError {
            guard case .corruptExport = error else { return XCTFail("wrong error: \(error)") }
        }
        let future = #"{"formatVersion":99,"session":{"id":"\#(UUID().uuidString)","title":"x","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","promptTokens":0,"completionTokens":0,"costUSD":0},"messages":[]}"#
        do {
            _ = try await store.importChatSession(Data(future.utf8))
            XCTFail("expected corruptExport for version")
        } catch let error as PersistenceError {
            guard case .corruptExport = error else { return XCTFail("wrong error: \(error)") }
        }
    }

    func testMigrationIsIdempotentAcrossReopen() async throws {
        do {
            let store = try PersistenceStore(url: dbURL)
            try await store.setSetting(key: "a", value: "1")
        }
        let again = try PersistenceStore(url: dbURL)
        let value = try await again.setting(key: "a")
        XCTAssertEqual(value, "1")
    }
}
