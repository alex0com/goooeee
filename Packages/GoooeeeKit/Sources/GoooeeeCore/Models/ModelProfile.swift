import Foundation

/// How a model marks its reasoning in plain text output.
public enum ReasoningFormat: Codable, Sendable, Hashable {
    /// Detect common tags automatically.
    case auto
    /// No reasoning.
    case none
    /// Open/close tags such as `<think>`…`</think>`. `mayStartInside` is for templates that open the
    /// tag in the prompt, so the output contains only the closing tag.
    case tags(open: String, close: String, mayStartInside: Bool)
    /// OpenAI Harmony channels (`<|channel|>analysis<|message|>…`).
    case harmony

    private enum CodingKeys: String, CodingKey { case format, open, close, mayStartInside }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .format) {
        case "none": self = .none
        case "harmony": self = .harmony
        case "tags":
            self = .tags(
                open: try container.decode(String.self, forKey: .open),
                close: try container.decode(String.self, forKey: .close),
                mayStartInside: try container.decodeIfPresent(Bool.self, forKey: .mayStartInside) ?? false
            )
        default: self = .auto
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .auto: try container.encode("auto", forKey: .format)
        case .none: try container.encode("none", forKey: .format)
        case .harmony: try container.encode("harmony", forKey: .format)
        case .tags(let open, let close, let mayStartInside):
            try container.encode("tags", forKey: .format)
            try container.encode(open, forKey: .open)
            try container.encode(close, forKey: .close)
            try container.encode(mayStartInside, forKey: .mayStartInside)
        }
    }
}

/// How the model's chat template expects thinking to be switched.
public struct ThinkingControl: Codable, Sendable, Hashable {
    /// `chat_template_kwargs` key, usually `enable_thinking`.
    public var chatTemplateKwarg: String?
    /// Values sent for `chatTemplateKwarg` instead of `true`/`false`, keyed by thinking level
    /// (`off`, `low`, `medium`, `high`, `max`) with `on` covering any enabled level without its own
    /// entry, e.g. `{"off": "no_think", "on": "high"}` for a template that reads `reasoning_effort`.
    /// A level with no value sends nothing.
    public var chatTemplateValues: [String: JSONValue]?
    /// Soft-switch strings appended to the system prompt: `[on, off]`, e.g. `["/think", "/no_think"]`.
    public var softSwitch: [String]?
    /// Model understands `reasoning_effort` (gpt-oss, DeepSeek V4).
    public var reasoningEffort: Bool
    /// Model can't turn thinking off (always thinks).
    public var alwaysThinks: Bool
    /// Off is still sent, but the template only lowers the effort, so the model writes a short thought
    /// (e.g. Inkling's `reasoning_effort: "none"` becomes "Thinking effort level: 0"). Only changes labels.
    public var offIsMinimal: Bool

    public init(
        chatTemplateKwarg: String? = nil,
        chatTemplateValues: [String: JSONValue]? = nil,
        softSwitch: [String]? = nil,
        reasoningEffort: Bool = false,
        alwaysThinks: Bool = false,
        offIsMinimal: Bool = false
    ) {
        self.chatTemplateKwarg = chatTemplateKwarg
        self.chatTemplateValues = chatTemplateValues
        self.softSwitch = softSwitch
        self.reasoningEffort = reasoningEffort
        self.alwaysThinks = alwaysThinks
        self.offIsMinimal = offIsMinimal
    }

    private enum CodingKeys: String, CodingKey {
        case chatTemplateKwarg, chatTemplateValues, softSwitch, reasoningEffort, alwaysThinks, offIsMinimal
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        chatTemplateKwarg = try container.decodeIfPresent(String.self, forKey: .chatTemplateKwarg)
        chatTemplateValues = try container.decodeIfPresent([String: JSONValue].self, forKey: .chatTemplateValues)
        softSwitch = try container.decodeIfPresent([String].self, forKey: .softSwitch)
        reasoningEffort = try container.decodeIfPresent(Bool.self, forKey: .reasoningEffort) ?? false
        alwaysThinks = try container.decodeIfPresent(Bool.self, forKey: .alwaysThinks) ?? false
        offIsMinimal = try container.decodeIfPresent(Bool.self, forKey: .offIsMinimal) ?? false
    }

    /// The level's name in menus: "Off (minimal)" when the model can't fully stop thinking.
    public func label(for level: ThinkingLevel) -> String {
        level == .off && offIsMinimal ? "Off (minimal)" : level.label
    }

    /// Keys accepted in `chatTemplateValues`.
    public static let templateValueKeys = ["on"] + ThinkingLevel.allCases.filter { $0 != .default }.map(\.rawValue)

    /// `chatTemplateValues` keys that aren't a thinking level or `on`, which would never be used.
    public var unknownTemplateValueKeys: [String] {
        (chatTemplateValues ?? [:]).keys.filter { !Self.templateValueKeys.contains($0) }.sorted()
    }

    /// The value sent for `chatTemplateKwarg` at an explicit level: the mapped value, or a plain
    /// `true`/`false` when there's no map. `nil` means send nothing.
    public func templateValue(for level: ThinkingLevel) -> JSONValue? {
        guard let enabled = level.isEnabled else { return nil }
        guard let values = chatTemplateValues else { return .bool(enabled) }
        return values[level.rawValue] ?? (enabled ? values["on"] : nil)
    }
}

public struct ProfileSampling: Codable, Sendable, Hashable {
    /// Used when thinking is on, or when the model has no separate presets.
    public var thinking: SamplingSettings?
    /// Used when thinking is off.
    public var nonThinking: SamplingSettings?
    /// Used when the model has a single recommendation.
    public var standard: SamplingSettings?

    public init(thinking: SamplingSettings? = nil, nonThinking: SamplingSettings? = nil, standard: SamplingSettings? = nil) {
        self.thinking = thinking
        self.nonThinking = nonThinking
        self.standard = standard
    }

    /// Sampling key names in a profile's JSON that goooeee doesn't know, which decoding would drop.
    public static func unknownKeys(inProfileJSON data: Data) -> [String] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let sampling = object["sampling"] as? [String: Any]
        else { return [] }
        let names = sampling.values.compactMap { $0 as? [String: Any] }.flatMap(\.keys)
        return Set(names.filter { SamplingKey(name: $0) == nil }).sorted()
    }

    public func settings(thinking level: ThinkingLevel) -> SamplingSettings {
        switch level.isEnabled {
        case .some(false): nonThinking ?? standard ?? thinking ?? SamplingSettings()
        case .some(true): thinking ?? standard ?? nonThinking ?? SamplingSettings()
        case .none: thinking ?? standard ?? nonThinking ?? SamplingSettings()
        }
    }
}

/// Curated knowledge about a model family: recommended sampling, reasoning format, capabilities.
public struct ModelProfile: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var displayName: String
    /// Case-insensitive regular expressions matched against the model ID.
    public var match: [String]
    public var reasoning: ReasoningFormat
    public var thinkingControl: ThinkingControl
    public var sampling: ProfileSampling
    public var vision: Bool?
    public var tools: Bool?
    /// An image model served through `/images/generations` and `/images/edits` instead of chat. Used
    /// when the server doesn't say.
    public var imageGeneration: Bool?
    /// Whether the template expects earlier reasoning to be sent back (e.g. MiniMax M2 interleaved thinking).
    public var keepReasoningInContext: Bool
    public var source: String?
    public var isCustom: Bool

    public init(
        id: String,
        displayName: String,
        match: [String],
        reasoning: ReasoningFormat = .auto,
        thinkingControl: ThinkingControl = ThinkingControl(),
        sampling: ProfileSampling = ProfileSampling(),
        vision: Bool? = nil,
        tools: Bool? = nil,
        imageGeneration: Bool? = nil,
        keepReasoningInContext: Bool = false,
        source: String? = nil,
        isCustom: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.match = match
        self.reasoning = reasoning
        self.thinkingControl = thinkingControl
        self.sampling = sampling
        self.vision = vision
        self.tools = tools
        self.imageGeneration = imageGeneration
        self.keepReasoningInContext = keepReasoningInContext
        self.source = source
        self.isCustom = isCustom
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, match, reasoning, thinkingControl, sampling, vision, tools, imageGeneration, keepReasoningInContext, source, isCustom
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        displayName = try container.decodeIfPresent(String.self, forKey: .displayName) ?? id
        match = try container.decodeIfPresent([String].self, forKey: .match) ?? []
        reasoning = try container.decodeIfPresent(ReasoningFormat.self, forKey: .reasoning) ?? .auto
        thinkingControl = try container.decodeIfPresent(ThinkingControl.self, forKey: .thinkingControl) ?? ThinkingControl()
        sampling = try container.decodeIfPresent(ProfileSampling.self, forKey: .sampling) ?? ProfileSampling()
        vision = try container.decodeIfPresent(Bool.self, forKey: .vision)
        tools = try container.decodeIfPresent(Bool.self, forKey: .tools)
        imageGeneration = try container.decodeIfPresent(Bool.self, forKey: .imageGeneration)
        keepReasoningInContext = try container.decodeIfPresent(Bool.self, forKey: .keepReasoningInContext) ?? false
        source = try container.decodeIfPresent(String.self, forKey: .source)
        isCustom = try container.decodeIfPresent(Bool.self, forKey: .isCustom) ?? false
    }

    /// Profile used when nothing matches: detect reasoning tags, send no sampling values.
    public static let generic = ModelProfile(id: "generic", displayName: "Generic", match: [], reasoning: .auto)

    /// No profile at all: plain OpenAI-style requests with no sampling values, so the server uses its own defaults.
    public static let serverDefaults = ModelProfile(
        id: "server-defaults",
        displayName: "Server defaults",
        match: [],
        reasoning: .auto,
        source: "Sends no sampling values; the server applies its own defaults."
    )

    /// Whether the profile recommends any sampling values.
    public var hasSampling: Bool {
        [sampling.thinking, sampling.nonThinking, sampling.standard].contains { !($0?.isEmpty ?? true) }
    }

    public func matches(_ modelID: String) -> Bool {
        for pattern in match {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(modelID.startIndex..., in: modelID)
            if regex.firstMatch(in: modelID, range: range) != nil { return true }
        }
        return false
    }
}

/// Why profile JSON couldn't be read, in terms the profile editor can show.
public enum ProfileJSONError: Error, LocalizedError, Equatable {
    case curlyQuote(line: Int, column: Int)
    case invalidJSON(String)
    case invalidProfile(String)

    public var errorDescription: String? {
        switch self {
        case .curlyQuote(let line, let column):
            "Curly quote (“ or ”) at line \(line), column \(column). JSON needs straight quotes (\")."
        case .invalidJSON(let message): "Not valid JSON: \(message)"
        case .invalidProfile(let message): "Not a valid profile: \(message)"
        }
    }
}

extension ModelProfile {
    /// Decodes one profile from editor text, with an error that points at the problem.
    public static func decode(json text: String) throws -> ModelProfile {
        let data = Data(text.utf8)
        do {
            _ = try JSONSerialization.jsonObject(with: data)
        } catch {
            if let index = text.firstIndex(where: { $0 == "\u{201C}" || $0 == "\u{201D}" }) {
                let before = text[..<index]
                let line = before.filter(\.isNewline).count + 1
                let column = before.distance(from: before.lastIndex(where: \.isNewline).map { before.index(after: $0) } ?? before.startIndex, to: before.endIndex) + 1
                throw ProfileJSONError.curlyQuote(line: line, column: column)
            }
            throw ProfileJSONError.invalidJSON((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription)
        }
        do {
            return try JSONDecoder().decode(ModelProfile.self, from: data)
        } catch let error as DecodingError {
            throw ProfileJSONError.invalidProfile(describe(error))
        }
    }

    private static func describe(_ error: DecodingError) -> String {
        func path(_ context: DecodingError.Context) -> String {
            let keys = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
            return keys.isEmpty ? "the top level" : keys.joined(separator: ".")
        }
        switch error {
        case .keyNotFound(let key, let context): return "“\(key.stringValue)” is missing at \(path(context))."
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            return "\(path(context)): \(context.debugDescription)"
        @unknown default: return error.localizedDescription
        }
    }
}

/// Built-in profiles (bundled JSON) plus the user's custom profiles. Custom profiles win; a custom
/// profile with a built-in's id replaces it, and built-ins the user deleted are hidden until restored.
public struct ProfileRegistry: Sendable {
    public private(set) var builtIn: [ModelProfile]
    public private(set) var custom: [ModelProfile]
    public private(set) var hiddenBuiltInIDs: Set<String>

    public init(builtIn: [ModelProfile], custom: [ModelProfile] = [], hiddenBuiltInIDs: Set<String> = []) {
        self.builtIn = builtIn
        self.custom = []
        self.hiddenBuiltInIDs = hiddenBuiltInIDs
        setCustom(custom)
    }

    /// Loads the bundled `model-profiles.json`.
    public static func bundled(custom: [ModelProfile] = [], hiddenBuiltInIDs: Set<String> = []) -> ProfileRegistry {
        ProfileRegistry(builtIn: loadBundledProfiles(), custom: custom, hiddenBuiltInIDs: hiddenBuiltInIDs)
    }

    public static func loadBundledProfiles() -> [ModelProfile] {
        guard let url = Bundle.module.url(forResource: "model-profiles", withExtension: "json"),
            let data = try? Data(contentsOf: url)
        else { return [] }
        return (try? decodeProfiles(data)) ?? []
    }

    public static func decodeProfiles(_ data: Data) throws -> [ModelProfile] {
        struct File: Decodable { var profiles: [ModelProfile] }
        return try JSONDecoder().decode(File.self, from: data).profiles
    }

    public static func encodeProfiles(_ profiles: [ModelProfile]) throws -> Data {
        struct File: Encodable { var profiles: [ModelProfile] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(File(profiles: profiles))
    }

    /// Built-in profiles that are neither replaced by a custom profile nor deleted.
    public var visibleBuiltIn: [ModelProfile] {
        let replaced = Set(custom.map(\.id))
        return builtIn.filter { !replaced.contains($0.id) && !hiddenBuiltInIDs.contains($0.id) }
    }

    /// The profiles in effect: custom ones, then the built-ins they don't replace.
    public var all: [ModelProfile] { custom + visibleBuiltIn }

    /// Built-ins the user deleted.
    public var hiddenBuiltIn: [ModelProfile] {
        builtIn.filter { hiddenBuiltInIDs.contains($0.id) }
    }

    /// Whether a custom profile replaces a built-in with the same id.
    public func replacesBuiltIn(_ id: String) -> Bool {
        builtIn.contains { $0.id == id }
    }

    /// A profile in effect by id, including the Server defaults pseudo-profile.
    public func profile(id: String) -> ModelProfile? {
        id == ModelProfile.serverDefaults.id ? .serverDefaults : all.first { $0.id == id }
    }

    /// First profile whose patterns match the model ID; custom profiles are checked first.
    public func match(modelID: String) -> ModelProfile? {
        all.first { $0.matches(modelID) }
    }

    /// Explicit choice, else a match, else the generic profile.
    public func resolve(modelID: String?, explicitID: String?) -> ModelProfile {
        if let explicitID, let profile = profile(id: explicitID) { return profile }
        if let modelID, let profile = match(modelID: modelID) { return profile }
        return .generic
    }

    public mutating func setCustom(_ profiles: [ModelProfile]) {
        custom = profiles.map {
            var profile = $0
            profile.isCustom = true
            return profile
        }
    }

    public mutating func setHiddenBuiltInIDs(_ ids: Set<String>) {
        hiddenBuiltInIDs = ids
    }
}
