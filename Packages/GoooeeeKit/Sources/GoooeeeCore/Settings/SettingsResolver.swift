import Foundation

/// Where an effective value came from. Shown as a badge in the inspector.
public enum SettingSource: String, Codable, Sendable, Hashable, Comparable {
    case chat
    case workspace
    case connection
    case profile
    case server

    public var label: String {
        switch self {
        case .chat: "this chat"
        case .workspace: "workspace"
        case .connection: "connection"
        case .profile: "profile"
        case .server: "server"
        }
    }

    /// Values set by the user ("you" in the inspector).
    public var isUser: Bool {
        switch self {
        case .chat, .workspace, .connection: true
        default: false
        }
    }

    private var rank: Int {
        switch self {
        case .chat: 0
        case .workspace: 1
        case .connection: 2
        case .profile: 3
        case .server: 4
        }
    }

    public static func < (lhs: SettingSource, rhs: SettingSource) -> Bool { lhs.rank < rhs.rank }
}

public struct ResolvedValue: Sendable, Hashable {
    public var value: SamplingValue
    public var source: SettingSource
    /// The server's own default, when it reported one and it differs from `value`.
    public var serverValue: SamplingValue?
    /// Whether the value is included in requests. Server-sourced values are not sent (the server applies them itself).
    public var isSent: Bool { source != .server }

    public init(value: SamplingValue, source: SettingSource, serverValue: SamplingValue? = nil) {
        self.value = value
        self.source = source
        self.serverValue = serverValue
    }

    /// The profile's value differs from what the server would use on its own.
    public var disagreesWithServer: Bool {
        guard let serverValue else { return false }
        return serverValue != value
    }
}

/// Everything needed to build a request, with the source of each value.
public struct EffectiveSettings: Sendable, Hashable {
    public var sampling: [SamplingKey: ResolvedValue]
    public var thinking: ThinkingLevel
    public var thinkingSource: SettingSource?
    public var systemPrompt: String?
    public var systemPromptSource: SettingSource?
    public var extraBody: JSONValue?
    public var profile: ModelProfile
    /// Whether the profile's recommended sampling fills in unset values.
    public var usesProfileSampling: Bool
    /// The layer that switched profile sampling on or off; `nil` = the connection's profile choice.
    public var profileSamplingSource: SettingSource?
    /// Options for image models, with the defaults filled in.
    public var image: ImageOptions

    public init(
        sampling: [SamplingKey: ResolvedValue] = [:],
        thinking: ThinkingLevel = .default,
        thinkingSource: SettingSource? = nil,
        systemPrompt: String? = nil,
        systemPromptSource: SettingSource? = nil,
        extraBody: JSONValue? = nil,
        profile: ModelProfile = .generic,
        usesProfileSampling: Bool = false,
        profileSamplingSource: SettingSource? = nil,
        image: ImageOptions = .defaults
    ) {
        self.sampling = sampling
        self.thinking = thinking
        self.thinkingSource = thinkingSource
        self.systemPrompt = systemPrompt
        self.systemPromptSource = systemPromptSource
        self.extraBody = extraBody
        self.profile = profile
        self.usesProfileSampling = usesProfileSampling
        self.profileSamplingSource = profileSamplingSource
        self.image = image
    }

    /// Values that go into the request.
    public var sentSampling: SamplingSettings {
        SamplingSettings(sampling.filter { $0.value.isSent }.mapValues(\.value))
    }

    public subscript(key: SamplingKey) -> ResolvedValue? { sampling[key] }
}

extension EffectiveSettings {
    /// What a request to `engine` carries for thinking and sampling, as `name value` lines, using the
    /// same translation as the request builders. Shown in the inspector.
    public func sentFields(engine: EngineKind) -> (thinking: [String], sampling: [String]) {
        let capabilities = engine.capabilities
        let translation = ThinkingTranslator.translate(level: thinking, profile: profile, engine: engine)
        var thinkingFields: [String] = []
        for (key, value) in translation.body.sorted(by: { $0.key < $1.key }) {
            if case .object(let nested) = value {
                for (inner, innerValue) in nested.sorted(by: { $0.key < $1.key }) {
                    thinkingFields.append("\(key).\(inner) \(innerValue.encodedString())")
                }
            } else {
                thinkingFields.append("\(key) \(value.encodedString())")
            }
        }
        if let suffix = translation.systemPromptSuffix { thinkingFields.append("system prompt + \(suffix)") }

        let sent = sentSampling
        let samplingFields = SamplingKey.displayOrder.compactMap { key -> String? in
            guard capabilities.samplingKeys.contains(key), let value = sent[key] else { return nil }
            if key == .maxTokens, case .int(let count) = value.normalized(for: key), count <= 0 { return nil }
            return "\(capabilities.wireName(for: key)) \(value.displayString)"
        }
        return (thinkingFields, samplingFields)
    }
}

public enum SettingsError: Error, LocalizedError, Equatable {
    case invalidExtraJSON(SettingSource, String)

    public var errorDescription: String? {
        switch self {
        case .invalidExtraJSON(let source, let message): "Extra JSON (\(source.label)) is not valid JSON: \(message)"
        }
    }
}

/// Merges connection, workspace and chat settings with the model profile and server defaults.
public struct SettingsResolver: Sendable {
    public var connection: ServerConnection
    public var workspace: SettingsOverrides
    public var chat: SettingsOverrides
    public var profile: ModelProfile
    /// The workspace's profile choice, which takes the place of the connection's.
    public var workspaceProfileID: String?
    public var serverDefaults: SamplingSettings

    public init(
        connection: ServerConnection,
        workspace: SettingsOverrides = SettingsOverrides(),
        chat: SettingsOverrides = SettingsOverrides(),
        profile: ModelProfile,
        workspaceProfileID: String? = nil,
        serverDefaults: SamplingSettings = SamplingSettings()
    ) {
        self.connection = connection
        self.workspace = workspace
        self.chat = chat
        self.profile = profile
        self.workspaceProfileID = workspaceProfileID
        self.serverDefaults = serverDefaults
    }

    public func resolve() throws -> EffectiveSettings {
        var result = EffectiveSettings(profile: profile)

        // Thinking: chat → workspace → connection.
        if let level = chat.thinking, level != .default {
            result.thinking = level
            result.thinkingSource = .chat
        } else if let level = workspace.thinking, level != .default {
            result.thinking = level
            result.thinkingSource = .workspace
        } else if connection.thinking.level != .default {
            result.thinking = connection.thinking.level
            result.thinkingSource = .connection
        }

        // Profile sampling: chat → workspace → on only when the workspace or connection picked this profile.
        // An auto-detected profile still sets the reasoning format, but its sampling is a guess
        // from the model name, so it isn't sent unless switched on.
        if let enabled = chat.profileSampling {
            result.usesProfileSampling = enabled
            result.profileSamplingSource = .chat
        } else if let enabled = workspace.profileSampling {
            result.usesProfileSampling = enabled
            result.profileSamplingSource = .workspace
        } else {
            result.usesProfileSampling = (workspaceProfileID ?? connection.profileID) == profile.id
        }

        // Sampling.
        let profileValues = result.usesProfileSampling ? profile.sampling.settings(thinking: result.thinking) : SamplingSettings()
        let userLayers: [(SettingSource, SamplingSettings)] = [
            (.chat, chat.sampling),
            (.workspace, workspace.sampling),
            (.connection, connection.sampling),
        ]
        let fallbackLayers: [(SettingSource, SamplingSettings)] =
            connection.defaultsPolicy == .profileFirst
            ? [(.profile, profileValues), (.server, serverDefaults)]
            : [(.server, serverDefaults), (.profile, profileValues)]

        for key in SamplingKey.allCases {
            let serverValue = serverDefaults[key]
            for (source, layer) in userLayers + fallbackLayers {
                if let value = layer[key] {
                    result.sampling[key] = ResolvedValue(
                        value: value,
                        source: source,
                        serverValue: source == .server ? nil : serverValue
                    )
                    break
                }
            }
        }

        // System prompt: chat → workspace → connection. An empty string at a level clears it.
        for (source, prompt) in [(SettingSource.chat, chat.systemPrompt), (.workspace, workspace.systemPrompt), (.connection, connection.systemPrompt)] {
            if let prompt {
                let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                result.systemPrompt = trimmed.isEmpty ? nil : prompt
                result.systemPromptSource = source
                break
            }
        }

        // Extra JSON: connection, then workspace, then chat merged on top.
        var extra: JSONValue?
        for (source, json) in [(SettingSource.connection, connection.extraBodyJSON), (.workspace, workspace.extraBodyJSON), (.chat, chat.extraBodyJSON)] {
            guard let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            do {
                let parsed = try JSONValue.parse(json)
                extra = extra.map { $0.merging(parsed) } ?? parsed
            } catch {
                throw SettingsError.invalidExtraJSON(source, String(describing: error))
            }
        }
        result.extraBody = extra

        // Image options: chat → workspace → defaults, field by field.
        result.image = (chat.image ?? ImageOptions()).merged(over: (workspace.image ?? ImageOptions()).merged(over: .defaults))
        return result
    }
}
