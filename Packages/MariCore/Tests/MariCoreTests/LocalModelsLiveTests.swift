import XCTest
@testable import MariCore

/// Set MARI_LOCAL_LIVE=1 to load the smallest installed MLX model, or set MARI_LOCAL_MODEL to its name.
final class LocalModelsLiveTests: XCTestCase {
    func testScanLoadChatUnload() async throws {
        guard ProcessInfo.processInfo.environment["MARI_LOCAL_LIVE"] == "1" else {
            throw XCTSkip("set MARI_LOCAL_LIVE=1 to load a real local model")
        }
        let models = LocalModelScanner().scan()
        for model in models {
            print("FOUND \(model.runtime.rawValue) | \(model.name) | \(model.sizeLabel) | \(model.quantization ?? "-") | \(model.parameterSize ?? "-") | \(model.location)")
        }
        let runtimes = LocalRuntimeLocator().locateAll()
        print("RUNTIMES \(runtimes)")
        let mlxModels = models.filter { $0.runtime == .mlx && $0.sizeBytes > 0 }
        let model: LocalModel
        if let name = ProcessInfo.processInfo.environment["MARI_LOCAL_MODEL"] {
            model = try XCTUnwrap(mlxModels.first { $0.name == name }, "MLX model not found: \(name)")
        } else {
            guard let smallest = mlxModels.min(by: { $0.sizeBytes < $1.sizeBytes }) else {
                throw XCTSkip("no MLX model on this machine")
            }
            model = smallest
        }
        guard let executable = runtimes[.mlx] else {
            throw XCTSkip("no MLX runtime on this machine")
        }
        let server = LocalModelServer(loadTimeout: 180)
        defer { server.emergencyStop() }
        let started = Date()
        let endpoint = try await server.load(model, options: LoadOptions(), executable: executable)
        print("LOADED \(model.name) in \(Date().timeIntervalSince(started))s at \(endpoint.baseURL)")

        var request = ChatRequest(model: endpoint.servedModelName, messages: [ChatMessage(role: .user, content: "Say hello in five words.")])
        var parameters = GenerationParameters()
        parameters[.temperature] = 0.2
        parameters[.maxTokens] = 24
        parameters[.topK] = 40
        let dialect = ParameterDialect(runtime: endpoint.runtime)
        parameters.apply(to: &request, dialect: dialect)
        let client = VeniceClient(configuration: .init(baseURL: endpoint.baseURL, apiKey: nil, requestTimeout: 120))
        var text = ""
        var finished = false
        for try await event in client.streamChat(request, localDialect: dialect) {
            switch event {
            case .delta(let delta): text += delta
            case .finished: finished = true
            case .usage(let usage): print("USAGE \(usage)")
            default: break
            }
        }
        print("REPLY \(text)")
        XCTAssertFalse(text.isEmpty)
        XCTAssertTrue(finished)

        await server.unload()
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let state = await server.state
        XCTAssertEqual(state, .idle)
        var probe = URLRequest(url: endpoint.baseURL.appendingPathComponent("models"))
        probe.timeoutInterval = 2
        let stillUp = (try? await URLSession.shared.data(for: probe)) != nil
        XCTAssertFalse(stillUp, "server should be gone after unload")
    }
}
