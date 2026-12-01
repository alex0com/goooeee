import Foundation

/// Builds an image model's request from the conversation: the last user message is the prompt;
/// its images are edited, or, when it has none, the last image earlier in the conversation.
public enum ImagePromptBuilder {
    public static func request(path: [Message], model: String?, options: ImageOptions, support: ImageModelSupport) throws -> ImageRequest {
        guard let user = path.last, user.role == .user else {
            throw InferenceError.invalidRequest("Send a message describing the image.")
        }
        let prompt = user.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else {
            throw InferenceError.invalidRequest("Describe the image in your message: image models need a text prompt.")
        }
        var images = inputs(of: user)
        if !images.isEmpty, !support.canEdit {
            let name = model.map(ModelNameFormatter.shortName) ?? "This model"
            throw InferenceError.invalidRequest("\(name) makes new images but can't edit them. Remove the attached image to make one from the prompt.")
        }
        if images.isEmpty, support.canEdit, options.editsPrevious ?? true {
            for message in path.dropLast().reversed() {
                if let last = inputs(of: message).last {
                    images = [last]
                    break
                }
            }
        }
        return ImageRequest(model: model, prompt: prompt, images: images, options: options)
    }

    static func inputs(of message: Message) -> [ImageInput] {
        guard message.role == .user || message.role == .assistant else { return [] }
        return message.attachments.compactMap { attachment in
            let isImage = attachment.kind == .image || (attachment.kind == .mcpResource && attachment.mimeType.hasPrefix("image/"))
            guard isImage, let data = attachment.data else { return nil }
            let mimeType = ImageFormat.mimeType(of: data) ?? attachment.mimeType
            let ext = ImageFormat.fileExtension(for: mimeType)
            let name = attachment.name.lowercased().hasSuffix("." + ext) ? attachment.name : attachment.name + "." + ext
            return ImageInput(data: data, mimeType: mimeType, name: name)
        }
    }
}

/// File names for generated images, from the prompt: `a-red-cube-on-a.png`, `…-2.png`.
public enum ImageFileName {
    public static func make(prompt: String, index: Int, count: Int, mimeType: String) -> String {
        let words = prompt.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        var stem = ""
        for word in words {
            let next = stem.isEmpty ? word : stem + "-" + word
            if next.count > 40 { break }
            stem = next
        }
        if stem.isEmpty { stem = "image" }
        if count > 1 { stem += "-\(index + 1)" }
        return stem + "." + ImageFormat.fileExtension(for: mimeType)
    }
}

extension GenerationRun {
    /// One request to an image model; the images become the reply's attachments.
    func runImageGeneration(_ support: ImageModelSupport) async -> InferenceError? {
        guard case .reply(let parentID) = request.mode else {
            return .invalidRequest("Image models can't continue a message. Regenerate it instead.")
        }
        var tree = MessageTree(request.messages)
        var conversation = request.conversation
        let workspaceID = request.workspaceID
        let path = tree.path(to: parentID)
        let imageRequest: ImageRequest
        do {
            imageRequest = try ImagePromptBuilder.request(path: path, model: request.modelID, options: request.settings.image, support: support)
        } catch {
            return InferenceError.from(error)
        }

        var assistant = Message(conversationID: conversation.id, parentID: parentID, role: .assistant, state: .streaming, modelID: request.modelID)
        tree.upsert(assistant)
        conversation.currentLeafID = assistant.id
        try? await store.save(assistant, workspaceID: workspaceID, indexText: false)
        emit(.messageAdded(assistant))
        emit(.conversationUpdated(conversation))

        let started = MonotonicClock.now()
        var failure: InferenceError?
        do {
            let images = try await imageClient.generate(imageRequest)
            assistant.attachments = images.enumerated().map { index, image in
                Attachment(
                    kind: .image,
                    name: ImageFileName.make(prompt: imageRequest.prompt, index: index, count: images.count, mimeType: image.mimeType),
                    mimeType: image.mimeType,
                    data: image.data,
                    pixelWidth: image.pixelWidth,
                    pixelHeight: image.pixelHeight
                )
            }
            let revised = images.first?.revisedPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !revised.isEmpty, revised.caseInsensitiveCompare(imageRequest.prompt) != .orderedSame {
                assistant.blocks = [.text("Revised prompt: \(revised)")]
            }
            assistant.state = .complete
        } catch {
            failure = InferenceError.from(error)
        }
        let cancelled = Task.isCancelled || failure == .cancelled
        if let failure {
            assistant.state = cancelled ? .stopped : .failed(failure.localizedDescription)
        }
        assistant.metrics = GenerationMetrics(totalMs: (MonotonicClock.now() - started) * 1000)
        tree.upsert(assistant)
        try? await store.save(assistant, workspaceID: workspaceID, indexText: true)
        emit(.messageUpdated(assistant))

        conversation.updatedAt = Date()
        conversation.preview = assistant.preview.isEmpty ? conversation.preview : assistant.preview
        // Titles come from the prompt: the model can't write one.
        if failure == nil, conversation.title == Conversation.untitled, request.options.titleMode != nil {
            conversation.title = ConversationTitle.fromFirstLine(imageRequest.prompt)
        }
        try? await store.save(conversation)
        emit(.conversationUpdated(conversation))
        return cancelled ? nil : failure
    }
}
