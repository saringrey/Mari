import XCTest
@testable import MariCore

final class ProviderTests: XCTestCase {
    func testDescriptors() {
        XCTAssertTrue(ProviderDescriptor.venice.requiresAPIKey)
        XCTAssertTrue(ProviderDescriptor.openrouter.requiresAPIKey)
        XCTAssertFalse(ProviderDescriptor.ollama.requiresAPIKey)
        XCTAssertEqual(ProviderDescriptor.venice.defaultBaseURL.absoluteString, "https://api.venice.ai/api/v1")
        XCTAssertEqual(ProviderDescriptor.openrouter.defaultBaseURL.absoluteString, "https://openrouter.ai/api/v1")
        XCTAssertEqual(ProviderDescriptor.ollama.defaultBaseURL.absoluteString, "http://localhost:11434/v1")
        XCTAssertEqual(ProviderDescriptor.all.count, 3)
        XCTAssertEqual(ProviderDescriptor.all.map(\.id), ["venice", "openrouter", "ollama"])
    }

    func testOpenRouterModelMapping() throws {
        let json = """
        {"data":[
          {"id":"anthropic/claude-3.5-sonnet","name":"Claude 3.5 Sonnet","description":"Fast model","context_length":200000,"created":1700000000,"supported_parameters":["tools","temperature"],"architecture":{"input_modalities":["text","image"]}},
          {"id":"meta-llama/llama-3-8b","name":"Llama 3 8B","context_length":8192,"supported_parameters":["temperature"],"architecture":{"input_modalities":["text"]}}
        ]}
        """
        let models = try OpenRouterProvider.mapModels(Data(json.utf8))
        XCTAssertEqual(models.count, 2)
        XCTAssertEqual(models[0].id, "anthropic/claude-3.5-sonnet")
        XCTAssertEqual(models[0].displayName, "Claude 3.5 Sonnet")
        XCTAssertEqual(models[0].contextTokens, 200000)
        XCTAssertTrue(models[0].supportsTools)
        XCTAssertEqual(models[0].modelSpec?.capabilities?.supportsVision, true)
        XCTAssertEqual(models[1].displayName, "Llama 3 8B")
        XCTAssertFalse(models[1].supportsTools)
        XCTAssertEqual(models[1].modelSpec?.capabilities?.supportsVision, false)
    }

    func testOpenRouterMappingFallsBackToID() throws {
        let json = #"{"data":[{"id":"some/model"}]}"#
        let models = try OpenRouterProvider.mapModels(Data(json.utf8))
        XCTAssertEqual(models[0].displayName, "some/model")
        XCTAssertEqual(models[0].contextTokens, 0)
        XCTAssertFalse(models[0].supportsTools)
    }

    func testOpenRouterMappingRejectsGarbage() {
        XCTAssertThrowsError(try OpenRouterProvider.mapModels(Data("not json".utf8)))
    }

    func testStrippingVeniceParametersPreservesOtherFields() {
        let request = ChatRequest(
            model: "x",
            messages: [ChatMessage(role: .user, content: "hi")],
            stream: true,
            temperature: 0.5,
            veniceParameters: VeniceParameters(includeVeniceSystemPrompt: false)
        )
        let stripped = request.strippingVeniceParameters()
        XCTAssertNil(stripped.veniceParameters)
        XCTAssertEqual(stripped.model, "x")
        XCTAssertEqual(stripped.temperature, 0.5)
        XCTAssertEqual(stripped.messages.count, 1)
        XCTAssertTrue(stripped.stream)
        // Original is unchanged (value semantics).
        XCTAssertNotNil(request.veniceParameters)
    }

    func testProviderDescriptorsMatchAdapters() {
        XCTAssertEqual(VeniceProvider(apiKey: nil).descriptor.kind, .venice)
        XCTAssertEqual(OpenRouterProvider(apiKey: nil).descriptor.kind, .openrouter)
        XCTAssertEqual(OllamaProvider().descriptor.kind, .ollama)
    }
}