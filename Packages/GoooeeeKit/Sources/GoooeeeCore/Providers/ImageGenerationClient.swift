import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(ImageIO)
import ImageIO
#endif

/// An input image for `/images/edits`.
public struct ImageInput: Sendable, Hashable {
    public var data: Data
    public var mimeType: String
    public var name: String

    public init(data: Data, mimeType: String, name: String) {
        self.data = data
        self.mimeType = mimeType
        self.name = name
    }
}

/// One request to an image model: a new image from a prompt, or an edit of `images`.
public struct ImageRequest: Sendable, Hashable {
    public var model: String?
    public var prompt: String
    public var images: [ImageInput]
    public var options: ImageOptions

    public init(model: String?, prompt: String, images: [ImageInput] = [], options: ImageOptions = .defaults) {
        self.model = model
        self.prompt = prompt
        self.images = images
        self.options = options
    }

    /// Edits go to `/images/edits`, new images to `/images/generations`.
    public var isEdit: Bool { !images.isEmpty }
    public var path: String { isEdit ? "/images/edits" : "/images/generations" }
}

public struct GeneratedImage: Sendable, Hashable {
    public var data: Data
    public var mimeType: String
    public var pixelWidth: Int?
    public var pixelHeight: Int?
    /// The prompt the server actually used, when it rewrote it.
    public var revisedPrompt: String?

    public init(data: Data, mimeType: String, pixelWidth: Int? = nil, pixelHeight: Int? = nil, revisedPrompt: String? = nil) {
        self.data = data
        self.mimeType = mimeType
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.revisedPrompt = revisedPrompt
    }
}

/// A `multipart/form-data` field.
public enum FormField: Sendable, Hashable {
    case text(name: String, value: String)
    case file(name: String, filename: String, mimeType: String, data: Data)

    public var name: String {
        switch self {
        case .text(let name, _), .file(let name, _, _, _): name
        }
    }
}

/// Makes images; the engine's seam for tests.
public protocol ImageGenerating: Sendable {
    func makeURLRequest(_ request: ImageRequest) throws -> URLRequest
    func generate(_ request: ImageRequest) async throws -> [GeneratedImage]
}

/// The OpenAI Images API: `/images/generations` (JSON) and `/images/edits` (multipart form).
public struct ImageGenerationClient: ImageGenerating {
    public var connection: ServerConnection
    public var apiKey: String?
    public var http: HTTPClient

    public init(connection: ServerConnection, apiKey: String?, http: HTTPClient = URLSessionHTTPClient.shared) {
        self.connection = connection
        self.apiKey = apiKey
        self.http = http
    }

    /// The `/images/generations` body.
    public static func body(for request: ImageRequest) -> JSONValue {
        var body: [String: JSONValue] = ["prompt": .string(request.prompt)]
        if let model = request.model, !model.isEmpty { body["model"] = .string(model) }
        let options = request.options
        if let size = options.size, !size.isEmpty { body["size"] = .string(size) }
        if let quality = options.quality, !quality.isEmpty { body["quality"] = .string(quality) }
        if let count = options.count, count > 0 { body["n"] = .int(count) }
        if let seed = options.seed { body["seed"] = .int(seed) }
        return .object(body)
    }

    /// The `/images/edits` form: one image is sent as `image`, several as `image[]`.
    public static func formFields(for request: ImageRequest) -> [FormField] {
        var fields: [FormField] = []
        if let model = request.model, !model.isEmpty { fields.append(.text(name: "model", value: model)) }
        fields.append(.text(name: "prompt", value: request.prompt))
        let imageField = request.images.count > 1 ? "image[]" : "image"
        for image in request.images {
            fields.append(.file(name: imageField, filename: image.name, mimeType: image.mimeType, data: image.data))
        }
        fields += request.options.sentFields.map { FormField.text(name: $0.name, value: $0.value) }
        return fields
    }

    static func multipartBody(_ fields: [FormField], boundary: String) -> Data {
        var body = Data()
        func line(_ string: String) { body.append(Data((string + "\r\n").utf8)) }
        for field in fields {
            line("--\(boundary)")
            switch field {
            case .text(let name, let value):
                line("Content-Disposition: form-data; name=\"\(name)\"")
                line("")
                line(value)
            case .file(let name, let filename, let mimeType, let data):
                let safeName = filename.replacingOccurrences(of: "\"", with: "'")
                line("Content-Disposition: form-data; name=\"\(name)\"; filename=\"\(safeName)\"")
                line("Content-Type: \(mimeType)")
                line("")
                body.append(data)
                line("")
            }
        }
        line("--\(boundary)--")
        return body
    }

    public func makeURLRequest(_ request: ImageRequest) throws -> URLRequest {
        var urlRequest = URLRequest(url: connection.apiURL(request.path))
        urlRequest.httpMethod = "POST"
        urlRequest.timeoutInterval = connection.requestTimeout
        RequestHeaders.apply(to: &urlRequest, connection: connection, apiKey: apiKey)
        if request.isEdit {
            let boundary = "goooeee-\(UUID().uuidString)"
            urlRequest.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = Self.multipartBody(Self.formFields(for: request), boundary: boundary)
        } else {
            urlRequest.httpBody = try Self.body(for: request).encoded()
        }
        return urlRequest
    }

    public func generate(_ request: ImageRequest) async throws -> [GeneratedImage] {
        let urlRequest = try makeURLRequest(request)
        let (data, response) = try await http.data(for: urlRequest)
        try Task.checkCancellation()
        guard response.isSuccess else { throw InferenceError.fromHTTP(status: response.statusCode, body: data) }
        var images: [GeneratedImage] = []
        for entry in try Self.decode(data) {
            let bytes: Data
            switch entry.source {
            case .data(let data): bytes = data
            case .url(let url): bytes = try await download(url)
            }
            images.append(Self.image(bytes, entry: entry))
        }
        return images
    }

    /// Downloads an image the server returned as a link (no API key: links usually point at storage
    /// on another host).
    private func download(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = connection.requestTimeout
        let (data, response) = try await http.data(for: request)
        try Task.checkCancellation()
        guard response.isSuccess else { throw InferenceError.fromHTTP(status: response.statusCode, body: data) }
        return data
    }

    // MARK: Response

    struct Entry: Sendable, Hashable {
        enum Source: Sendable, Hashable {
            case data(Data)
            case url(URL)
        }

        var source: Source
        var revisedPrompt: String?
        /// `output_format` of the response (`png`, `jpeg`, `webp`).
        var format: String?
        /// `size` of the response, used when the image's own header can't be read.
        var size: String?
    }

    /// The images of a response: `data[].b64_json` or `data[].url` (including `data:` URLs).
    static func decode(_ data: Data) throws -> [Entry] {
        guard let json = try? JSONValue.parse(data) else {
            throw InferenceError.invalidResponse(String(decoding: data.prefix(200), as: UTF8.self))
        }
        if let error = json["error"], !error.isNull {
            throw InferenceError.server(error["message"]?.stringValue ?? error.stringValue ?? error.encodedString())
        }
        let format = json["output_format"]?.stringValue
        let size = json["size"]?.stringValue
        let entries = try (json["data"]?.arrayValue ?? []).map { item -> Entry in
            let revised = item["revised_prompt"]?.stringValue
            if let base64 = item["b64_json"]?.stringValue {
                guard let bytes = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else {
                    throw InferenceError.invalidResponse("b64_json is not valid base64.")
                }
                return Entry(source: .data(bytes), revisedPrompt: revised, format: format, size: size)
            }
            if let link = item["url"]?.stringValue {
                if link.hasPrefix("data:"), let comma = link.firstIndex(of: ","),
                    let bytes = Data(base64Encoded: String(link[link.index(after: comma)...]), options: .ignoreUnknownCharacters) {
                    return Entry(source: .data(bytes), revisedPrompt: revised, format: format, size: size)
                }
                guard let url = URL(string: link) else { throw InferenceError.invalidResponse("Image URL “\(link)” is not valid.") }
                return Entry(source: .url(url), revisedPrompt: revised, format: format, size: size)
            }
            throw InferenceError.invalidResponse("An image has neither b64_json nor url.")
        }
        guard !entries.isEmpty else { throw InferenceError.invalidResponse("The server returned no images.") }
        return entries
    }

    static func image(_ data: Data, entry: Entry) -> GeneratedImage {
        let mimeType = ImageFormat.mimeType(of: data) ?? entry.format.map { "image/" + ($0 == "jpg" ? "jpeg" : $0) } ?? "image/png"
        let size = ImageFormat.pixelSize(of: data) ?? entry.size.flatMap(ImageOptions.pixelSize)
        return GeneratedImage(data: data, mimeType: mimeType, pixelWidth: size?.width, pixelHeight: size?.height, revisedPrompt: entry.revisedPrompt)
    }
}

/// Image type and pixel size from the bytes.
public enum ImageFormat {
    public static func mimeType(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.count >= 12, bytes.starts(with: Array("RIFF".utf8)), Array(bytes[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
        if bytes.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        return nil
    }

    public static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
        #if canImport(ImageIO)
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? Int,
            let height = properties[kCGImagePropertyPixelHeight] as? Int {
            return (width, height)
        }
        #endif
        // PNG: width and height are the first fields of the IHDR chunk.
        let bytes = [UInt8](data.prefix(24))
        guard bytes.count == 24, mimeType(of: data) == "image/png" else { return nil }
        func int(_ offset: Int) -> Int { bytes[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (int(16), int(20))
    }

    /// A file extension for a MIME type.
    public static func fileExtension(for mimeType: String) -> String {
        switch mimeType {
        case "image/jpeg": "jpg"
        case "image/webp": "webp"
        case "image/gif": "gif"
        default: "png"
        }
    }
}
