import XCTest
@testable import MariCore

final class LocalModelScannerTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.appendingPathComponent("mari-scan-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: home)
    }

    private func write(_ relativePath: String, bytes: Int = 8, text: String? = nil) throws {
        let url = home.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (text.map { Data($0.utf8) } ?? Data(repeating: 1, count: bytes)).write(to: url)
    }

    private func scanner(extra: [URL] = []) -> LocalModelScanner {
        LocalModelScanner(home: home, environment: [:], extraFolders: extra)
    }

    func testEmptyHomeFindsNothing() {
        XCTAssertEqual(scanner().scan(), [])
    }

    func testOllamaManifests() throws {
        let manifest = #"{"layers":[{"mediaType":"application/vnd.ollama.image.model","size":4000},{"mediaType":"application/vnd.ollama.image.params","size":96}]}"#
        try write(".ollama/models/manifests/registry.ollama.ai/library/llama3.2/3b", text: manifest)
        try write(".ollama/models/manifests/registry.ollama.ai/someone/custom/latest", text: manifest)
        try write(".ollama/models/manifests/registry.ollama.ai/library/broken/latest", text: "not json")

        let models = scanner().scan()
        XCTAssertEqual(models.map(\.name), ["llama3.2:3b", "someone/custom:latest"])
        XCTAssertEqual(models[0].runtime, .ollama)
        XCTAssertEqual(models[0].ollamaName, "llama3.2:3b")
        XCTAssertEqual(models[0].sizeBytes, 4096)
        XCTAssertEqual(models[0].parameterSize, "3B")
        XCTAssertNil(models[0].path)
        XCTAssertEqual(models[1].publisher, "someone")
    }

    func testOllamaModelsEnvironmentOverride() throws {
        let manifest = #"{"layers":[{"mediaType":"application/vnd.ollama.image.model","size":10}]}"#
        try write("elsewhere/manifests/registry.ollama.ai/library/phi/latest", text: manifest)
        let scanner = LocalModelScanner(home: home, environment: ["OLLAMA_MODELS": home.appendingPathComponent("elsewhere").path])
        XCTAssertEqual(scanner.scan().map(\.name), ["phi:latest"])
    }

    func testHuggingFaceCacheFollowsSnapshotSymlinks() throws {
        // GGUF repo: weights are symlinks into blobs, with a vision projector alongside.
        let repo = ".cache/huggingface/hub/models--Org--Cool-7B-GGUF"
        try write("\(repo)/blobs/aaa", bytes: 5000)
        try write("\(repo)/blobs/bbb", bytes: 300)
        let snapshot = home.appendingPathComponent("\(repo)/snapshots/rev1")
        try FileManager.default.createDirectory(at: snapshot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: snapshot.appendingPathComponent("Cool-7B-Q4_K_M.gguf"),
            withDestinationURL: home.appendingPathComponent("\(repo)/blobs/aaa"))
        try FileManager.default.createSymbolicLink(
            at: snapshot.appendingPathComponent("mmproj-BF16.gguf"),
            withDestinationURL: home.appendingPathComponent("\(repo)/blobs/bbb"))

        // MLX repo.
        let mlx = ".cache/huggingface/hub/models--mlx-community--Tiny-1B-4bit/snapshots/rev9"
        try write("\(mlx)/config.json", text: #"{"model_type":"llama","quantization":{"group_size":64,"bits":4}}"#)
        try write("\(mlx)/model.safetensors", bytes: 900)
        try write("\(mlx)/tokenizer.json", text: "{}")

        // Not language models: no config, or a dataset.
        try write(".cache/huggingface/hub/models--adefossez--HTDemucs/snapshots/r/955717e8.safetensors", bytes: 10)
        try write(".cache/huggingface/hub/datasets--x--y/snapshots/r/data.gguf", bytes: 10)

        let models = scanner().scan()
        XCTAssertEqual(models.map(\.name), ["Cool-7B-Q4_K_M", "Tiny-1B-4bit"])

        let gguf = models[0]
        XCTAssertEqual(gguf.runtime, .llamaCpp)
        XCTAssertEqual(gguf.source, .huggingFace)
        XCTAssertEqual(gguf.publisher, "Org")
        XCTAssertEqual(gguf.sizeBytes, 5000)
        XCTAssertEqual(gguf.quantization, "Q4_K_M")
        XCTAssertEqual(gguf.parameterSize, "7B")
        XCTAssertTrue(gguf.projectorPath?.hasSuffix("mmproj-BF16.gguf") ?? false)
        XCTAssertEqual(gguf.location, "Hugging Face cache")

        let tiny = models[1]
        XCTAssertEqual(tiny.runtime, .mlx)
        XCTAssertEqual(tiny.publisher, "mlx-community")
        XCTAssertEqual(tiny.quantization, "4-bit")
        XCTAssertEqual(tiny.sizeBytes, 900)
        XCTAssertTrue(tiny.path?.hasSuffix("snapshots/rev9") ?? false)
    }

    func testPlainFolderFindsMLXFoldersAndGGUFFiles() throws {
        try write("Models/venice-24B-3bit/config.json", text: "{}")
        try write("Models/venice-24B-3bit/model-00001-of-00002.safetensors", bytes: 100)
        try write("Models/venice-24B-3bit/model-00002-of-00002.safetensors", bytes: 50)
        try write("Models/venice-24B-3bit/tokenizer_config.json", text: "{}")
        try write("Models/gguf/nested/small-Q8_0.gguf", bytes: 70)
        try write("Models/.hidden/secret.gguf", bytes: 70)
        try write("Models/notes.txt", text: "hello")

        let models = scanner().scan()
        XCTAssertEqual(models.map(\.name), ["small-Q8_0", "venice-24B-3bit"])
        XCTAssertEqual(models[1].sizeBytes, 150)
        XCTAssertEqual(models[1].quantization, "3-bit")
        XCTAssertEqual(models[1].parameterSize, "24B")
        XCTAssertEqual(models[1].location, "~/Models")
        XCTAssertEqual(models[0].quantization, "Q8_0")
    }

    func testSplitGGUFIsListedOnceWithCombinedSize() throws {
        try write("Models/big-00001-of-00003.gguf", bytes: 10)
        try write("Models/big-00002-of-00003.gguf", bytes: 20)
        try write("Models/big-00003-of-00003.gguf", bytes: 30)
        let models = scanner().scan()
        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models[0].name, "big")
        XCTAssertEqual(models[0].sizeBytes, 60)
        XCTAssertTrue(models[0].path?.hasSuffix("big-00001-of-00003.gguf") ?? false)
    }

    func testUserFoldersAndDeduplication() throws {
        try write("Downloads/weights/chat-Q5_K_M.gguf", bytes: 40)
        let folder = home.appendingPathComponent("Downloads/weights")
        // The same folder added twice must not list the model twice.
        let models = scanner(extra: [folder, folder]).scan()
        XCTAssertEqual(models.map(\.name), ["chat-Q5_K_M"])
        XCTAssertEqual(models[0].location, "~/Downloads/weights")
    }

    func testLMStudioFolder() throws {
        try write(".lmstudio/models/publisher/repo/model-Q4_0.gguf", bytes: 12)
        let models = scanner().scan()
        XCTAssertEqual(models.first?.source, .lmStudio)
        XCTAssertEqual(models.first?.location, "LM Studio")
    }

    func testMaxDepthStopsDescent() throws {
        try write("Models/a/b/c/d/e/deep.gguf", bytes: 5)
        XCTAssertEqual(scanner().scan().count, 0)
        try write("Models/a/b/shallow.gguf", bytes: 5)
        XCTAssertEqual(scanner().scan().map(\.name), ["shallow"])
    }

    func testRuntimeLocator() throws {
        try write("bin/llama-server", text: "#!/bin/sh\n")
        let binary = home.appendingPathComponent("bin/llama-server")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        let locator = LocalRuntimeLocator(searchDirectories: [home.appendingPathComponent("bin").path])
        XCTAssertEqual(locator.path(for: .llamaCpp), binary.path)
        XCTAssertNil(locator.path(for: .mlx))
        XCTAssertEqual(locator.locateAll().keys.map(\.rawValue), ["llamaCpp"])
    }
}

final class ModelNameParserTests: XCTestCase {
    func testQuantization() {
        XCTAssertEqual(ModelNameParser.quantization(in: "Qwen-27B-MAX-MTP-Q4_K_M"), "Q4_K_M")
        XCTAssertEqual(ModelNameParser.quantization(in: "model.IQ3_XS"), "IQ3_XS")
        XCTAssertEqual(ModelNameParser.quantization(in: "Meta-Llama-3-8B-Instruct-4bit"), "4-bit")
        XCTAssertEqual(ModelNameParser.quantization(in: "venice-draft-0.5B-8bit"), "8-bit")
        XCTAssertEqual(ModelNameParser.quantization(in: "mmproj-BF16"), "BF16")
        XCTAssertNil(ModelNameParser.quantization(in: "Dolphin-Mistral-Venice-Edition"))
    }

    func testParameterSize() {
        XCTAssertEqual(ModelNameParser.parameterSize(in: "Meta-Llama-3-8B-Instruct-4bit"), "8B")
        XCTAssertEqual(ModelNameParser.parameterSize(in: "venice-draft-0.5B-8bit"), "0.5B")
        XCTAssertEqual(ModelNameParser.parameterSize(in: "llama3.2:3b"), "3B")
        XCTAssertEqual(ModelNameParser.parameterSize(in: "smol-360M"), "360M")
        XCTAssertNil(ModelNameParser.parameterSize(in: "Mistral-Small-3.1"))
        XCTAssertNil(ModelNameParser.parameterSize(in: "model-8bit"))
    }

    func testMemoryWarning() {
        let model = LocalModel(id: "x", name: "x", runtime: .mlx, source: .folder, sizeBytes: 20_000_000_000, location: "")
        XCTAssertTrue(model.exceedsMemory(physicalMemory: 16_000_000_000))
        XCTAssertFalse(model.exceedsMemory(physicalMemory: 64_000_000_000))
    }
}

final class GenerationParametersTests: XCTestCase {
    private func baseRequest() -> ChatRequest {
        ChatRequest(model: "m", messages: [ChatMessage(role: .user, content: "hi")])
    }

    private func encoded(_ request: ChatRequest) throws -> [String: Any] {
        let data = try JSONEncoder().encode(request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testDefaultsSendMariSystemPromptWithoutSamplingOverrides() throws {
        let parameters = GenerationParameters(systemPrompt: "  \n")
        for dialect in ParameterDialect.allCases {
            var request = baseRequest()
            let history = request.messages
            parameters.apply(to: &request, dialect: dialect)
            let json = try encoded(request)
            XCTAssertEqual(Set(json.keys), ["model", "messages", "stream"])
            XCTAssertEqual(request.messages.first, ChatMessage(role: .system, content: GenerationParameters.defaultSystemPrompt))
            XCTAssertEqual(Array(request.messages.dropFirst()), history)
        }
        XCTAssertTrue(parameters.isDefault)
        XCTAssertEqual(parameters.overrideCount, 0)
    }

    private func fullParameters() -> GenerationParameters {
        var parameters = GenerationParameters()
        parameters[.temperature] = 0.4
        parameters[.topP] = 0.9
        parameters[.topK] = 40
        parameters[.minP] = 0.05
        parameters[.repeatPenalty] = 1.1
        parameters[.frequencyPenalty] = 0.2
        parameters[.presencePenalty] = 0.3
        parameters[.maxTokens] = 512
        parameters[.seed] = 7
        parameters.stop = ["</s>"]
        parameters.systemPrompt = "  Be brief.  "
        return parameters
    }

    func testVeniceDialect() throws {
        var request = baseRequest()
        fullParameters().apply(to: &request, dialect: .venice)
        let json = try encoded(request)
        XCTAssertEqual(json["temperature"] as? Double, 0.4)
        XCTAssertEqual(json["top_k"] as? Int, 40)
        XCTAssertEqual(json["min_p"] as? Double, 0.05)
        XCTAssertEqual(json["repetition_penalty"] as? Double, 1.1)
        XCTAssertNil(json["repeat_penalty"])
        XCTAssertEqual(json["max_completion_tokens"] as? Int, 512)
        XCTAssertNil(json["max_tokens"])
        XCTAssertEqual(json["seed"] as? Int, 7)
        XCTAssertEqual(json["stop"] as? [String], ["</s>"])
        XCTAssertEqual(request.messages.first, ChatMessage(role: .system, content: "Be brief."))
        XCTAssertEqual(request.messages.count, 2)
    }

    func testLlamaCppDialect() throws {
        var request = baseRequest()
        fullParameters().apply(to: &request, dialect: .llamaCpp)
        let json = try encoded(request)
        XCTAssertEqual(json["repeat_penalty"] as? Double, 1.1)
        XCTAssertNil(json["repetition_penalty"])
        XCTAssertEqual(json["max_tokens"] as? Int, 512)
        XCTAssertNil(json["max_completion_tokens"])
        XCTAssertEqual(json["frequency_penalty"] as? Double, 0.2)
    }

    func testMLXDialectDropsUnsupportedPenalties() throws {
        var request = baseRequest()
        fullParameters().apply(to: &request, dialect: .mlx)
        let json = try encoded(request)
        XCTAssertEqual(json["repetition_penalty"] as? Double, 1.1)
        XCTAssertNil(json["frequency_penalty"])
        XCTAssertNil(json["presence_penalty"])
        XCTAssertEqual(json["top_k"] as? Int, 40)
        XCTAssertEqual(json["max_tokens"] as? Int, 512)
    }

    func testOllamaDialectDropsUnsupportedSamplers() throws {
        var request = baseRequest()
        fullParameters().apply(to: &request, dialect: .ollama)
        let json = try encoded(request)
        XCTAssertNil(json["top_k"])
        XCTAssertNil(json["min_p"])
        XCTAssertNil(json["repetition_penalty"])
        XCTAssertNil(json["repeat_penalty"])
        XCTAssertEqual(json["temperature"] as? Double, 0.4)
        XCTAssertEqual(json["presence_penalty"] as? Double, 0.3)
    }

    func testSystemPromptNotDuplicated() {
        var request = ChatRequest(model: "m", messages: [ChatMessage(role: .system, content: "existing")])
        fullParameters().apply(to: &request, dialect: .venice)
        XCTAssertEqual(request.messages, [ChatMessage(role: .system, content: "existing")])
    }

    func testChatTemplatesThatRejectSystemRoleCanUseTheFirstUserTurn() throws {
        let history = [
            ChatMessage(role: .user, content: "First question"),
            ChatMessage(role: .assistant, content: "First answer"),
            ChatMessage(role: .user, content: "Second question")
        ]
        var request = ChatRequest(model: "m", messages: history)
        GenerationParameters().apply(to: &request, dialect: .mlx)
        let error = VeniceError.serverError(status: 404, message: "Conversation roles must alternate user/assistant/user/assistant/...")
        let fallback = try XCTUnwrap(request.foldingSystemPrompt(after: error))
        XCTAssertEqual(fallback.messages.first, ChatMessage(role: .user, content: GenerationParameters.defaultSystemPrompt + "\n\nFirst question"))
        XCTAssertEqual(Array(fallback.messages.dropFirst()), Array(history.dropFirst()))
        XCTAssertNil(fallback.foldingSystemPrompt(after: error))
        XCTAssertNil(request.foldingSystemPrompt(after: .serverError(status: 404, message: "Model not found")))
    }

    func testValuesAreClampedAndRounded() {
        var parameters = GenerationParameters()
        parameters[.temperature] = 9
        parameters[.topK] = 12.6
        XCTAssertEqual(parameters[.temperature], 2)
        XCTAssertEqual(parameters[.topK], 13)
        parameters[.temperature] = nil
        XCTAssertNil(parameters[.temperature])
        XCTAssertEqual(parameters.overrideCount, 1)
    }

    func testRoundTripsThroughJSON() throws {
        let parameters = fullParameters()
        let data = try JSONEncoder().encode(parameters)
        XCTAssertEqual(try JSONDecoder().decode(GenerationParameters.self, from: data), parameters)
    }

    func testEverySettingHasAHint() {
        for key in SamplingKey.allCases {
            let spec = ParameterCatalog.spec(for: key)
            XCTAssertGreaterThan(spec.hint.count, 40, "\(key) needs a real hint")
            XCTAssertTrue(spec.range.contains(spec.suggested), "\(key) suggested value out of range")
        }
        for key in LoadKey.allCases {
            let spec = ParameterCatalog.spec(for: key)
            XCTAssertGreaterThan(spec.hint.count, 40)
            XCTAssertTrue(spec.range.contains(spec.suggested))
        }
    }

    func testFormatting() {
        XCTAssertEqual(ParameterCatalog.spec(for: .temperature).format(0.7), "0.70")
        XCTAssertEqual(ParameterCatalog.spec(for: .topK).format(40), "40")
        XCTAssertEqual(ParameterCatalog.spec(for: .maxTokens).format(2048), "2048")
    }
}

final class LocalModelServerTests: XCTestCase {
    func testLlamaCppArguments() {
        let model = LocalModel(id: "a", name: "a", runtime: .llamaCpp, source: .folder,
                               path: "/m/a.gguf", projectorPath: "/m/mmproj.gguf", location: "")
        var options = LoadOptions()
        XCTAssertEqual(LocalModelServer.launchArguments(for: model, options: options, port: 5000),
                       ["-m", "/m/a.gguf", "--host", "127.0.0.1", "--port", "5000", "--jinja",
                        "-c", "32768", "--parallel", "1", "--mmproj", "/m/mmproj.gguf"])
        options[.contextLength] = 8192
        options[.gpuLayers] = 0
        let arguments = LocalModelServer.launchArguments(for: model, options: options, port: 5000)
        XCTAssertEqual(arguments[arguments.firstIndex(of: "-c")! + 1], "8192")
        XCTAssertFalse(arguments.contains("32768"))
        XCTAssertEqual(arguments[arguments.firstIndex(of: "--parallel")! + 1], "1")
        XCTAssertEqual(arguments[arguments.firstIndex(of: "-ngl")! + 1], "0")
    }

    func testMLXArgumentsIgnoreLlamaOptions() {
        let model = LocalModel(id: "b", name: "b", runtime: .mlx, source: .folder, path: "/m/b", location: "")
        var options = LoadOptions()
        options[.contextLength] = 4096
        XCTAssertEqual(LocalModelServer.launchArguments(for: model, options: options, port: 6000),
                       ["--model", "/m/b", "--host", "127.0.0.1", "--port", "6000"])
    }

    func testOllamaPreloadBody() {
        var options = LoadOptions()
        options[.contextLength] = 4096
        options[.keepAliveMinutes] = 10
        let load = LocalModelServer.ollamaPreloadBody(name: "llama3.2:3b", options: options)
        XCTAssertEqual(load["model"], .string("llama3.2:3b"))
        XCTAssertEqual(load["keep_alive"], .string("10m"))
        XCTAssertEqual(load["options"], .object(["num_ctx": .number(4096)]))
        let unload = LocalModelServer.ollamaPreloadBody(name: "llama3.2:3b", options: options, unload: true)
        XCTAssertEqual(unload["keep_alive"], .number(0))
        XCTAssertNil(unload["options"])
    }

    func testLoadKeyApplicability() {
        XCTAssertTrue(LoadKey.contextLength.applies(to: .llamaCpp))
        XCTAssertFalse(LoadKey.contextLength.applies(to: .mlx))
        XCTAssertTrue(LoadKey.keepAliveMinutes.applies(to: .ollama))
        XCTAssertFalse(LoadKey.gpuLayers.applies(to: .ollama))
    }

    func testMissingRuntimeFailsWithInstallHint() async {
        let server = LocalModelServer()
        let model = LocalModel(id: "c", name: "c", runtime: .mlx, source: .folder, path: "/nope", location: "")
        do {
            _ = try await server.load(model, options: LoadOptions(), executable: nil)
            XCTFail("expected failure")
        } catch {
            XCTAssertEqual(error as? LocalModelError, .runtimeMissing(.mlx))
        }
        let state = await server.state
        guard case .failed(let id, let message) = state else { return XCTFail("expected failed state") }
        XCTAssertEqual(id, "c")
        XCTAssertTrue(message.contains("pip install mlx-lm"))
    }

    func testProcessThatExitsReportsFailureAndUnloadResets() async {
        let server = LocalModelServer(loadTimeout: 10)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("mari-fake-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = LocalModel(id: "d", name: "d", runtime: .mlx, source: .folder, path: directory.path, location: "")
        // /usr/bin/false exits at once, standing in for a runtime that crashes on load.
        do {
            _ = try await server.load(model, options: LoadOptions(), executable: "/usr/bin/false")
            XCTFail("expected failure")
        } catch {
            guard case .exitedDuringLoad = error as? LocalModelError else { return XCTFail("got \(error)") }
        }
        await server.unload()
        let state = await server.state
        XCTAssertEqual(state, .idle)
    }
}
