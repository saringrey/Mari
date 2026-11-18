import XCTest
@testable import MariCore

final class NativeAgentTests: XCTestCase {
    func testReadOnlySessionsAreOfferedNoToolThatChangesAnything() {
        let readOnly = NativeAgentTools.definitions(readOnly: true).map(\.function.name)
        XCTAssertEqual(readOnly, ["read_file", "list_files", "search"])
        let full = NativeAgentTools.definitions(readOnly: false).map(\.function.name)
        XCTAssertEqual(full, ["read_file", "list_files", "search", "write_file", "edit_file", "run_command"])
    }

    func testToolSchemasNameTheirRequiredArguments() throws {
        for tool in NativeAgentTools.definitions(readOnly: false) {
            let schema = try XCTUnwrap(tool.function.parameters?.objectValue)
            let properties = try XCTUnwrap(schema["properties"]?.objectValue)
            let required = schema["required"]?.arrayValue?.compactMap(\.stringValue) ?? []
            for name in required { XCTAssertNotNil(properties[name], "\(tool.function.name) requires \(name)") }
        }
    }

    func testCallsPrintedAsTextAreRecovered() {
        let reply = """
            I'll read it first.
            <tool_call>
            {"name": "read_file", "arguments": {"path": "calc.py"}}
            </tool_call>
            """
        let parsed = NativeAgentTools.callsWrittenAsText(in: reply)
        XCTAssertEqual(parsed.calls.count, 1)
        XCTAssertEqual(parsed.calls.first?.function.name, "read_file")
        XCTAssertEqual(parsed.calls.first?.function.arguments, #"{"path":"calc.py"}"#)
        XCTAssertEqual(parsed.remainder, "I'll read it first.")
    }

    func testPlainRepliesAreLeftAlone() {
        let parsed = NativeAgentTools.callsWrittenAsText(in: "Nothing to run here.")
        XCTAssertTrue(parsed.calls.isEmpty)
        XCTAssertEqual(parsed.remainder, "Nothing to run here.")
    }

    func testSystemPromptStatesTheModeAndCarriesAttachments() {
        let readOnly = NativeAgentTools.systemPrompt(base: "Brief.", directory: "/p", readOnly: true, attachments: ["Skill text", "  "])
        XCTAssertTrue(readOnly.contains("read-only"))
        XCTAssertTrue(readOnly.contains("Project folder: /p"))
        XCTAssertTrue(readOnly.hasSuffix("Skill text"))
        let build = NativeAgentTools.systemPrompt(base: "Brief.", directory: "/p", readOnly: false, attachments: [])
        XCTAssertFalse(build.contains("read-only"))
    }

    func testLocalModelsGetATextToolProtocolAndVeniceModelsDoNot() {
        let local = NativeAgentTools.systemPrompt(base: "Brief.", directory: "/p", readOnly: false,
                                                  attachments: [], dialect: .llamaCpp)
        XCTAssertTrue(local.contains("<tool_call>"), "local models need the text protocol to call tools")
        XCTAssertTrue(local.contains("edit_file"), "the protocol lists the tools so the model knows them")
        let venice = NativeAgentTools.systemPrompt(base: "Brief.", directory: "/p", readOnly: false,
                                                   attachments: [], dialect: .venice)
        XCTAssertFalse(venice.contains("<tool_call>"), "Venice models call functions natively")
    }

    func testTextToolProtocolHidesChangingToolsInReadOnly() {
        let readOnly = NativeAgentTools.textToolProtocol(readOnly: true)
        XCTAssertTrue(readOnly.contains("read_file"))
        XCTAssertFalse(readOnly.contains("write_file"))
        XCTAssertFalse(readOnly.contains("run_command"))
    }

    func testCanonicalPathAgreesForExistingAndNewFilesUnderASymlink() throws {
        let real = FileManager.default.temporaryDirectory.appendingPathComponent("mari-canon-\(UUID().uuidString)")
        let link = FileManager.default.temporaryDirectory.appendingPathComponent("mari-link-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        defer {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.removeItem(at: real)
        }
        try "x".write(to: real.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let root = NativeAgent.canonical(real).path
        XCTAssertEqual(NativeAgent.canonical(link.appendingPathComponent("a.txt")).path, root + "/a.txt")
        XCTAssertEqual(NativeAgent.canonical(link.appendingPathComponent("new/b.txt")).path, root + "/new/b.txt")
    }

    func testUnifiedDiffCountsOneChangedLine() {
        let patch = NativeAgent.unifiedDiff(old: "a\nb\n", new: "a\nc\n", name: "f.txt")
        XCTAssertTrue(patch.contains("--- a/f.txt"))
        XCTAssertTrue(patch.contains("-b"))
        XCTAssertTrue(patch.contains("+c"))
    }

    func testTokenEstimateGrowsWithToolArguments() {
        let plain = [ChatMessage(role: .user, content: String(repeating: "a", count: 350))]
        XCTAssertEqual(NativeAgent.estimatedTokens(plain), 100)
        let call = ToolCall(id: "1", function: .init(name: "write_file", arguments: String(repeating: "b", count: 340)))
        XCTAssertEqual(NativeAgent.estimatedTokens(plain + [ChatMessage(role: .assistant, toolCalls: [call])]), 200)
    }
}
