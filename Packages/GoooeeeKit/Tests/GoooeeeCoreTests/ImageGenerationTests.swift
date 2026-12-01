import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import GoooeeeCore

/// A 3×2 red PNG.
let redPNG = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAMAAAACCAIAAAASFvFNAAAAEElEQVR4nGP4z8AAQQxwFgBB0gX7h/C5SAAAAABJRU5ErkJggg==")!

@Suite("Image models")
struct ImageModelTests {
    @Test func detectsImageModelsFromTheModelList() throws {
        let json = """
        {"data": [
          {"id": "qwen-image", "capabilities": {"chat": false, "image_generation": true, "image_edit": true}},
          {"id": "qwen3.8-27b", "capabilities": {"chat": true, "image_generation": false}},
          {"id": "cold-model", "state": "cold"},
          {"id": "or/flash-image", "architecture": {"input_modalities": ["text", "image"], "output_modalities": ["image", "text"]}},
          {"id": "or/pure-image", "architecture": {"output_modalities": ["image"]}},
          {"id": "gen-only", "capabilities": {"chat": false, "image_generation": true, "image_edit": false}}
        ]}
        """
        let models = Dictionary(uniqueKeysWithValues: try ModelListParser.parse(Data(json.utf8)).map { ($0.id, $0) })
        #expect(models["qwen-image"]?.usesImagesAPI == true)
        #expect(models["qwen-image"]?.editsImages == true)
        #expect(models["qwen3.8-27b"]?.usesImagesAPI == false)
        #expect(models["cold-model"]?.usesImagesAPI == nil)
        // Makes images inside chat replies: stays on chat.
        #expect(models["or/flash-image"]?.usesImagesAPI == false)
        #expect(models["or/pure-image"]?.usesImagesAPI == true)
        #expect(models["gen-only"]?.editsImages == false)
    }

    @Test func serverReportWinsAndProfileFillsIn() {
        let registry = ProfileRegistry.bundled()
        let imageProfile = registry.resolve(modelID: "qwen-image", explicitID: nil)
        #expect(imageProfile.id == "image-models")
        #expect(registry.resolve(modelID: "gpt-image-1", explicitID: nil).imageGeneration == true)
        #expect(registry.resolve(modelID: "qwen3.8-27b", explicitID: nil).imageGeneration == nil)

        // Unloaded models list no capabilities: the profile decides.
        #expect(ImageModelSupport.resolve(model: RemoteModel(id: "qwen-image"), profile: imageProfile) == ImageModelSupport(canEdit: true))
        // The server says it chats: the name doesn't matter.
        let chatting = RemoteModel(id: "qwen-image", supportsChat: true, generatesImages: false)
        #expect(ImageModelSupport.resolve(model: chatting, profile: imageProfile) == nil)
        let generateOnly = RemoteModel(id: "x", supportsChat: false, generatesImages: true, editsImages: false)
        #expect(ImageModelSupport.resolve(model: generateOnly, profile: .generic) == ImageModelSupport(canEdit: false))
        #expect(ImageModelSupport.resolve(model: RemoteModel(id: "llama"), profile: .generic) == nil)
    }

    @Test func optionsLayerByField() throws {
        var workspace = SettingsOverrides()
        workspace.image = ImageOptions(size: "512x512", quality: "high")
        var chat = SettingsOverrides()
        chat.image = ImageOptions(quality: "low", seed: 7, editsPrevious: false)
        let settings = try SettingsResolver(connection: .preset(.openAI), workspace: workspace, chat: chat, profile: .generic).resolve()
        #expect(settings.image == ImageOptions(size: "512x512", quality: "low", seed: 7, editsPrevious: false))
        let defaults = try SettingsResolver(connection: .preset(.openAI), profile: .generic).resolve()
        #expect(defaults.image == ImageOptions.defaults)
        #expect(defaults.image.size == "1024x1024")
        #expect(!SettingsOverrides(image: ImageOptions(seed: 1)).isEmpty)
        #expect(SettingsOverrides(image: ImageOptions()).isEmpty)
    }

    @Test func sizesParse() {
        #expect(ImageOptions.pixelSize("1024x768")! == (1024, 768))
        #expect(ImageOptions.pixelSize("512 × 512")! == (512, 512))
        #expect(ImageOptions.pixelSize("big") == nil)
        #expect(ImageOptions.isValidSize("auto"))
        #expect(!ImageOptions.isValidSize("0x10"))
    }
}

@Suite("Image requests")
struct ImageRequestTests {
    let connection: ServerConnection = {
        var connection = ServerConnection.preset(.openAI)
        connection.baseURL = URL(string: "http://image.test:8000")!
        return connection
    }()

    @Test func generationIsJSON() throws {
        let request = ImageRequest(model: "qwen-image", prompt: "a cube", options: ImageOptions(size: "512x512", quality: "high", count: 2, seed: 42))
        let urlRequest = try ImageGenerationClient(connection: connection, apiKey: "12345").makeURLRequest(request)
        #expect(urlRequest.url?.path == "/v1/images/generations")
        #expect(urlRequest.value(forHTTPHeaderField: "Authorization") == "Bearer 12345")
        #expect(urlRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try JSONValue.parse(try #require(urlRequest.httpBody))
        #expect(body == ["model": "qwen-image", "prompt": "a cube", "size": "512x512", "quality": "high", "n": 2, "seed": 42])
    }

    @Test func defaultsSendOnlyTheSize() {
        let body = ImageGenerationClient.body(for: ImageRequest(model: nil, prompt: "p"))
        #expect(body == ["prompt": "p", "size": "1024x1024"])
    }

    @Test func editIsMultipart() throws {
        let input = ImageInput(data: redPNG, mimeType: "image/png", name: "cube.png")
        let request = ImageRequest(model: "qwen-image", prompt: "make it blue", images: [input], options: ImageOptions(size: "auto"))
        let urlRequest = try ImageGenerationClient(connection: connection, apiKey: nil).makeURLRequest(request)
        #expect(urlRequest.url?.path == "/v1/images/edits")
        let contentType = try #require(urlRequest.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/form-data; boundary="))
        let boundary = String(contentType.dropFirst("multipart/form-data; boundary=".count))
        let body = try #require(urlRequest.httpBody)
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.hasPrefix("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\nqwen-image\r\n"))
        #expect(text.contains("name=\"prompt\"\r\n\r\nmake it blue\r\n"))
        #expect(text.contains("name=\"image\"; filename=\"cube.png\"\r\nContent-Type: image/png\r\n\r\n"))
        #expect(text.contains("name=\"size\"\r\n\r\nauto\r\n"))
        #expect(text.hasSuffix("--\(boundary)--\r\n"))
        #expect(body.range(of: redPNG) != nil)

        let two = ImageRequest(model: nil, prompt: "merge", images: [input, input])
        #expect(ImageGenerationClient.formFields(for: two).filter { $0.name == "image[]" }.count == 2)
    }

    @Test func editRendersAsCurlForm() throws {
        let input = ImageInput(data: redPNG, mimeType: "image/png", name: "image.png")
        let request = ImageRequest(model: "m", prompt: "it's blue", images: [input])
        let client = ImageGenerationClient(connection: connection, apiKey: "secret")
        let command = CurlRenderer.render(try client.makeURLRequest(request), form: ImageGenerationClient.formFields(for: request))
        #expect(command.contains("-F 'image=@image.png;type=image/png'"))
        #expect(command.contains("-F 'prompt=it'\\''s blue'"))
        #expect(command.contains("Bearer $GOOOEEE_API_KEY"))
        #expect(!command.contains("Content-Type"))
        #expect(!command.contains("secret"))

        let examples = CurlRenderer.examples(connection: connection, apiKey: nil, model: "m", settings: EffectiveSettings())
        #expect(examples.contains { $0.id == "image-generate" && $0.command.contains("/v1/images/generations") })
        #expect(examples.contains { $0.id == "image-edit" && $0.command.contains("-F 'image=@image.png") })
    }

    @Test func decodesBase64DataURLsAndLinks() async throws {
        let http = StubHTTPClient()
        http.set("/v1/images/generations", json: """
        {"created": 1, "data": [
          {"b64_json": "\(redPNG.base64EncodedString())", "revised_prompt": "a red cube", "seed": "123"},
          {"url": "data:image/png;base64,\(redPNG.base64EncodedString())"},
          {"url": "http://cdn.test/out.png"}
        ], "output_format": "png", "size": "1024x1024"}
        """)
        http.set("/out.png", body: redPNG, chunkSize: 1 << 20)
        let images = try await ImageGenerationClient(connection: connection, apiKey: "k", http: http).generate(ImageRequest(model: "m", prompt: "cube"))
        #expect(images.count == 3)
        #expect(images.allSatisfy { $0.data == redPNG && $0.mimeType == "image/png" })
        // The image's own header wins over the response's `size`.
        #expect(images[0].pixelWidth == 3 && images[0].pixelHeight == 2)
        #expect(images[0].revisedPrompt == "a red cube")
        // The download carries no API key.
        let download = try #require(http.requests.last)
        #expect(download.url?.host == "cdn.test")
        #expect(download.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func reportsServerErrors() async {
        let http = StubHTTPClient()
        http.set("/v1/images/generations", status: 400, json: #"{"error": {"message": "size must be a multiple of 16"}}"#)
        let client = ImageGenerationClient(connection: connection, apiKey: nil, http: http)
        await #expect(throws: InferenceError.http(status: 400, message: "size must be a multiple of 16")) {
            _ = try await client.generate(ImageRequest(model: "m", prompt: "p"))
        }
        http.set("/v1/images/generations", json: #"{"data": []}"#)
        await #expect(throws: InferenceError.invalidResponse("The server returned no images.")) {
            _ = try await client.generate(ImageRequest(model: "m", prompt: "p"))
        }
    }

    @Test func fileNamesComeFromThePrompt() {
        #expect(ImageFileName.make(prompt: "A small red cube, on a white table!", index: 0, count: 1, mimeType: "image/png") == "a-small-red-cube-on-a-white-table.png")
        #expect(ImageFileName.make(prompt: "cube", index: 1, count: 2, mimeType: "image/jpeg") == "cube-2.jpg")
        #expect(ImageFileName.make(prompt: "…", index: 0, count: 1, mimeType: "image/webp") == "image.webp")
    }
}

@Suite("Image prompts")
struct ImagePromptBuilderTests {
    let conversation = UUID()

    func image(_ name: String) -> GoooeeeCore.Attachment {
        Attachment(kind: .image, name: name, mimeType: "image/png", data: redPNG)
    }

    @Test func attachedImagesAreEdited() throws {
        let user = Message(conversationID: conversation, parentID: nil, role: .user, blocks: [.text(" make it blue ")], attachments: [image("photo")])
        let request = try ImagePromptBuilder.request(path: [user], model: "m", options: .defaults, support: ImageModelSupport())
        #expect(request.prompt == "make it blue")
        #expect(request.images.map(\.name) == ["photo.png"])
        #expect(request.isEdit)
    }

    @Test func followUpsEditTheLastImage() throws {
        let first = Message(conversationID: conversation, parentID: nil, role: .user, blocks: [.text("a cube")], attachments: [image("old.png")])
        let reply = Message(conversationID: conversation, parentID: first.id, role: .assistant, attachments: [image("cube-1.png"), image("cube-2.png")])
        let followUp = Message(conversationID: conversation, parentID: reply.id, role: .user, blocks: [.text("now blue")])
        let path = [first, reply, followUp]
        let edit = try ImagePromptBuilder.request(path: path, model: "m", options: .defaults, support: ImageModelSupport())
        #expect(edit.images.map(\.name) == ["cube-2.png"])

        var fresh = ImageOptions.defaults
        fresh.editsPrevious = false
        #expect(try ImagePromptBuilder.request(path: path, model: "m", options: fresh, support: ImageModelSupport()).images.isEmpty)
        #expect(try ImagePromptBuilder.request(path: path, model: "m", options: .defaults, support: ImageModelSupport(canEdit: false)).images.isEmpty)
    }

    @Test func refusesWhatTheModelCantDo() {
        let attached = Message(conversationID: conversation, parentID: nil, role: .user, blocks: [.text("blue")], attachments: [image("a.png")])
        #expect(throws: InferenceError.self) {
            try ImagePromptBuilder.request(path: [attached], model: "gen-only", options: .defaults, support: ImageModelSupport(canEdit: false))
        }
        let empty = Message(conversationID: conversation, parentID: nil, role: .user, blocks: [])
        #expect(throws: InferenceError.self) {
            try ImagePromptBuilder.request(path: [empty], model: "m", options: .defaults, support: ImageModelSupport())
        }
    }

    @Test func chatModelsSeeGeneratedImagesByName() {
        let user = Message(conversationID: conversation, parentID: nil, role: .user, blocks: [.text("a cube")])
        let reply = Message(conversationID: conversation, parentID: user.id, role: .assistant, attachments: [image("a-cube.png")])
        let messages = PromptAssembler.messages(path: [user, reply], options: PromptAssembler.Options())
        #expect(messages.last?.text == "[Generated image “a-cube.png”]")
    }
}

@Suite("Image generation in the engine")
struct ImageEngineTests {
    func makeRequest(_ messages: [Message], parent: UUID, conversation: Conversation, options: ImageOptions = .defaults) -> GenerationRequest {
        var connection = ServerConnection.preset(.openAI)
        connection.baseURL = URL(string: "http://image.test:8000")!
        var settings = EffectiveSettings()
        settings.image = options
        return GenerationRequest(
            mode: .reply(parentID: parent),
            workspaceID: conversation.workspaceID,
            conversation: conversation,
            messages: messages,
            connection: connection,
            apiKey: "12345",
            modelID: "qwen-image",
            settings: settings,
            supportsVision: true,
            options: GenerationOptions(titleMode: .llm),
            imageModel: ImageModelSupport()
        )
    }

    func run(_ engine: ChatEngine, _ request: GenerationRequest) async -> InferenceError?? {
        var result: InferenceError??
        for await event in await engine.start(request) {
            if case .finished(let error) = event { result = .some(error) }
        }
        return result
    }

    @Test func generatesThenEditsTheResult() async throws {
        let http = StubHTTPClient()
        http.set("/v1/images/generations", json: #"{"data": [{"b64_json": "\#(redPNG.base64EncodedString())"}]}"#)
        http.set("/v1/images/edits", json: #"{"data": [{"b64_json": "\#(redPNG.base64EncodedString())"}]}"#)
        let store = RecordingStore()
        let engine = ChatEngine(
            store: store,
            delegate: ScriptedDelegate(),
            makeProvider: { _, _ in ScriptedProvider(toolName: nil) },
            makeImageClient: { ImageGenerationClient(connection: $0, apiKey: $1, http: http) }
        )
        let conversation = Conversation(workspaceID: UUID())
        let user = Message(conversationID: conversation.id, parentID: nil, role: .user, blocks: [.text("A red cube")])
        let first = await run(engine, makeRequest([user], parent: user.id, conversation: conversation))
        #expect(first == .some(nil))
        let reply = try #require(store.messages.values.first { $0.role == .assistant })
        #expect(reply.state == .complete)
        #expect(reply.attachments.map(\.name) == ["a-red-cube.png"])
        #expect(reply.attachments.first?.pixelWidth == 3)
        #expect(reply.metrics?.totalMs != nil)
        #expect(reply.text.isEmpty)
        // Titled from the prompt, without asking the image model for a title.
        #expect(store.conversations[conversation.id]?.title == "A red cube")
        #expect(store.conversations[conversation.id]?.currentLeafID == reply.id)
        #expect(http.requests.map(\.url?.path) == ["/v1/images/generations"])

        let followUp = Message(conversationID: conversation.id, parentID: reply.id, role: .user, blocks: [.text("Now blue")])
        _ = await run(engine, makeRequest([user, reply, followUp], parent: followUp.id, conversation: conversation))
        #expect(http.requests.last?.url?.path == "/v1/images/edits")
        #expect(http.requests.last.flatMap(\.httpBody).map { $0.range(of: redPNG) != nil } == true)
    }

    @Test func failuresAreShownOnTheReply() async throws {
        let http = StubHTTPClient()
        http.set("/v1/images/generations", status: 501, json: #"{"error": {"message": "not today"}}"#)
        let store = RecordingStore()
        let engine = ChatEngine(store: store, delegate: ScriptedDelegate(), makeImageClient: { ImageGenerationClient(connection: $0, apiKey: $1, http: http) })
        let conversation = Conversation(workspaceID: UUID())
        let user = Message(conversationID: conversation.id, parentID: nil, role: .user, blocks: [.text("A red cube")])
        let error = await run(engine, makeRequest([user], parent: user.id, conversation: conversation))
        #expect(error == .some(.http(status: 501, message: "not today")))
        let reply = try #require(store.messages.values.first { $0.role == .assistant })
        #expect(reply.state == .failed("HTTP 501: not today"))
        #expect(store.conversations[conversation.id]?.title == Conversation.untitled)
    }

    @Test func continuingIsRefused() async {
        let engine = ChatEngine(store: RecordingStore(), delegate: ScriptedDelegate())
        let conversation = Conversation(workspaceID: UUID())
        let reply = Message(conversationID: conversation.id, parentID: nil, role: .assistant)
        var request = makeRequest([reply], parent: reply.id, conversation: conversation)
        request.mode = .continueMessage(reply.id)
        let error = await run(engine, request)
        #expect(error == .some(.invalidRequest("Image models can't continue a message. Regenerate it instead.")))
    }
}
