import AppKit
import GoooeeeCore
import GoooeeeMCP
import SwiftUI

/// The right column: model, sampling, thinking, system prompt, tools and statistics.
///
/// Settings edit one layer at a time: this chat or the whole workspace. Values that aren't set
/// show what they inherit and where it comes from (connection, model profile or server).
struct InspectorView: View {
    var model: WorkspaceModel
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @AppStorage("goooeee.inspector.scope") private var scope: Scope = .chat

    enum Scope: String, CaseIterable, Identifiable {
        case chat
        case workspace

        var id: String { rawValue }
        var label: String { self == .chat ? "This Chat" : "Workspace" }
    }

    private var conversation: Conversation? {
        model.selectedConversationID.flatMap { model.conversation($0) }
    }

    /// Chat scope falls back to workspace scope when no chat is selected.
    private var effectiveScope: Scope { conversation == nil ? .workspace : scope }

    private var effective: EffectiveSettings? {
        try? model.effectiveSettings(for: effectiveScope == .chat ? conversation : nil)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ModelSection(model: model)
                Divider()
                scopePicker
                if let imageModel = model.imageModel {
                    imageSection(imageModel)
                } else {
                    samplingSection
                    thinkingSection
                    systemPromptSection
                    Divider()
                    ToolsSection(model: model, conversation: effectiveScope == .chat ? conversation : nil)
                }
                Divider()
                if let controller = model.selectedController {
                    StatsSection(controller: controller, model: model)
                    Divider()
                }
                WorkspaceSection(model: model)
            }
            .padding(16)
        }
        .scrollIndicators(.automatic)
    }

    // MARK: Scope

    private var scopePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Applies to", selection: $scope) {
                ForEach(Scope.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(conversation == nil)
            Text(effectiveScope == .chat
                 ? "Changes apply to this chat only."
                 : "Changes apply to every chat in this workspace that doesn't set its own.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// The overrides of the layer being edited.
    private var overrides: Binding<SettingsOverrides> {
        Binding(
            get: {
                effectiveScope == .chat ? (conversation?.overrides ?? SettingsOverrides()) : model.workspace.overrides
            },
            set: { newValue in
                if effectiveScope == .chat, var conversation {
                    conversation.overrides = newValue
                    model.save(conversation)
                } else {
                    model.updateWorkspace { $0.overrides = newValue }
                }
            }
        )
    }

    // MARK: Sampling

    private var samplingSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sampling").sectionHeader()
            profileSamplingRow
            Text(sentSummary)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            SamplingEditor(
                values: overrides.sampling,
                effective: effective,
                supportedKeys: model.connection.engine.capabilities.samplingKeys
            )
        }
    }

    /// Switches the profile's recommended values on or off for the layer being edited.
    @ViewBuilder
    private var profileSamplingRow: some View {
        let profile = model.profile
        HStack {
            if profile.hasSampling {
                Toggle("\(profile.displayName) sampling", isOn: Binding(
                    get: { effective?.usesProfileSampling ?? false },
                    set: { overrides.wrappedValue.profileSampling = $0 }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .help("Send the sampling the model profile recommends for values not set below. Off: the server's own defaults apply. The profile's thinking switch and reasoning format apply either way.")
            } else {
                Text("\(profile.displayName) has no sampling values")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .help("This profile recommends no sampling values; the server's own defaults apply.")
            }
            Spacer()
            if overrides.wrappedValue.profileSampling != nil {
                Button("Inherit") { overrides.wrappedValue.profileSampling = nil }
                    .controlSize(.small)
                    .help("Use the setting from \(effectiveScope == .chat ? "the workspace or connection" : "the connection")")
            } else if profile.hasSampling, let effective, effective.profileSamplingSource != nil || effective.usesProfileSampling {
                SourceBadge(source: effective.profileSamplingSource ?? (model.workspace.profileID != nil ? .workspace : .connection))
            }
        }
    }

    /// The thinking and sampling fields the request carries, by their wire names.
    private var sentSummary: String {
        guard let effective else { return "" }
        let fields = effective.sentFields(engine: model.connection.engine)
        let sampling = fields.sampling.isEmpty
            ? "no sampling values (server defaults)"
            : fields.sampling.joined(separator: ", ")
        return "Sends " + (fields.thinking + [sampling]).joined(separator: "; ")
    }

    // MARK: Image

    private func imageSection(_ support: ImageModelSupport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Image").sectionHeader()
                Spacer()
                if overrides.wrappedValue.image != nil {
                    Button("Inherit All") { overrides.wrappedValue.image = nil }
                        .controlSize(.small)
                        .help("Use the image settings from \(effectiveScope == .chat ? "the workspace" : "goooeee's defaults")")
                }
            }
            Text(imageSummary(support))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            ImageOptionsEditor(
                options: overrides.image,
                workspace: effectiveScope == .chat ? model.workspace.overrides.image : nil,
                canEdit: support.canEdit
            )
        }
    }

    /// The fields an image request carries and where it goes.
    private func imageSummary(_ support: ImageModelSupport) -> String {
        let options = effective?.image ?? .defaults
        let fields = options.sentFields.map { "\($0.name) \($0.value)" }
        var text = "Sends " + (fields.isEmpty ? "the prompt only" : fields.joined(separator: ", ")) + " to /images/generations"
        if support.canEdit {
            text += (options.editsPrevious ?? true)
                ? "; attached images, or the last image in the chat, go to /images/edits"
                : "; attached images go to /images/edits"
        }
        return text
    }

    // MARK: Thinking

    private var thinkingSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Thinking").sectionHeader()
            HStack {
                ThinkingPicker(level: overrides.thinking, inherited: inheritedThinking, control: model.profile.thinkingControl)
                Spacer()
                if let source = effective?.thinkingSource {
                    SourceBadge(source: source)
                }
            }
            if model.profile.thinkingControl.offIsMinimal {
                Text("\(model.profile.displayName) can't turn thinking off: Off asks for the lowest effort, and the model still writes a short thought.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.canStopReasoning {
                Text("While the model thinks, Stop Thinking in the chat ends the reasoning and moves on to the answer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// What applies to this layer when it doesn't set a level.
    private var inheritedThinking: ThinkingLevel {
        if effectiveScope == .chat, let level = model.workspace.overrides.thinking, level != .default { return level }
        return model.connection.thinking.level
    }

    // MARK: System prompt

    private var systemPromptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("System Prompt").sectionHeader()
                Spacer()
                if overrides.wrappedValue.systemPrompt != nil {
                    Button("Inherit") { overrides.wrappedValue.systemPrompt = nil }
                        .controlSize(.small)
                        .help("Use the system prompt from \(effectiveScope == .chat ? "the workspace or connection" : "the connection")")
                } else if let source = effective?.systemPromptSource {
                    SourceBadge(source: source)
                }
            }
            SystemPromptEditor(
                text: overrides.systemPrompt,
                inherited: inheritedSystemPrompt,
                font: app.settingsStore.nsFont(for: .input)
            )
        }
    }

    private var inheritedSystemPrompt: String? {
        if effectiveScope == .chat, let prompt = model.workspace.overrides.systemPrompt { return prompt }
        return model.connection.systemPrompt
    }
}

// MARK: - Model

private struct ModelSection: View {
    var model: WorkspaceModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Model").sectionHeader()
            ModelSearchPicker(
                models: models,
                selectedID: model.workspace.modelID,
                nameStyle: .shortName,
                emptyMessage: model.status.isOnline ? "The server lists no models." : model.status.label
            ) { model.setModel($0) }
            HStack(spacing: 6) {
                StatusDot(status: model.status)
                Text(model.status.label).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Refresh") { Task { await model.refreshStatus() } }
                    .controlSize(.small)
            }
            capabilityRow
            profilePicker
            HStack {
                Text(model.connection.name)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button("Connection…") {
                    model.app.pendingConnectionSelection = model.connection.id
                    openWindow(id: WindowID.connections)
                }
                    .controlSize(.small)
            }
        }
    }

    /// Server models plus the current one if the server doesn't list it.
    private var models: [RemoteModel] {
        var list = model.capabilities.models
        if let current = model.workspace.modelID, !list.contains(where: { $0.id == current }) {
            list.append(RemoteModel(id: current))
        }
        return list
    }

    /// The workspace's model profile: the connection's choice, Server defaults, or any profile.
    private var profilePicker: some View {
        Picker("Profile", selection: Binding(
            get: { model.workspace.profileID.flatMap { model.app.profiles.profile(id: $0)?.id } },
            set: { id in model.updateWorkspace { $0.profileID = id } }
        )) {
            Text(connectionDefaultLabel).tag(String?.none)
            Text(ModelProfile.serverDefaults.displayName).tag(Optional(ModelProfile.serverDefaults.id))
            Divider()
            ForEach(model.app.profiles.all) { profile in
                Text(profile.displayName + (profile.isCustom ? " (custom)" : "")).tag(Optional(profile.id))
            }
        }
        .controlSize(.small)
        .help("Reasoning format, thinking switch and recommended sampling for this workspace. Picking a profile here sends its sampling; Server defaults sends none.")
    }

    private var connectionDefaultLabel: String {
        let name = model.connectionProfile.displayName
        return model.connection.profileID == nil ? "Auto-detect (\(name))" : "Connection (\(name))"
    }

    private var capabilityRow: some View {
        HStack(spacing: 6) {
            if let imageModel = model.imageModel {
                badge("Makes images", on: true)
                badge("Edits", on: imageModel.canEdit)
            } else {
                badge("Vision", on: model.supportsVision)
                badge("Tools", on: model.supportsTools)
            }
            if let context = model.contextLength {
                Text("\(MetricsFormatter.compactTokens(context)) ctx")
                    .font(.caption2.weight(.medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.quaternary, in: Capsule())
            }
        }
    }

    private func badge(_ title: String, on: Bool) -> some View {
        Label(title, systemImage: on ? "checkmark" : "xmark")
            .font(.caption2.weight(.medium))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(on ? Color.green.opacity(0.15) : Color.secondary.opacity(0.1), in: Capsule())
            .foregroundStyle(on ? .primary : .secondary)
    }
}

// MARK: - Image options

/// Image model options for one layer: set values with controls, or what's inherited with a Set button.
private struct ImageOptionsEditor: View {
    @Binding var options: ImageOptions?
    /// The workspace's options when editing a chat; `nil` when editing the workspace.
    var workspace: ImageOptions?
    var canEdit: Bool

    private var current: ImageOptions { options ?? ImageOptions() }
    /// What applies when this layer doesn't set a field.
    private var inherited: ImageOptions { (workspace ?? ImageOptions()).merged(over: .defaults) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            row("Size", help: "WIDTHxHEIGHT in pixels, or auto. Models have sizes they support; others may be rejected or rounded.",
                isSet: current.size != nil, inherited: inherited.size, fromWorkspace: workspace?.size != nil,
                set: { update { $0.size = inherited.size ?? ImageOptions.defaultSize } }, clear: { update { $0.size = nil } }) {
                HStack(spacing: 2) {
                    TextField("1024x1024", text: Binding(get: { current.size ?? "" }, set: { text in update { $0.size = text } }))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 96)
                        .monospacedDigit()
                    Menu {
                        ForEach(ImageOptions.sizePresets, id: \.self) { size in
                            Button(size) { update { $0.size = size } }
                        }
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            if let size = current.size, !ImageOptions.isValidSize(size) {
                Text("Use WIDTHxHEIGHT, e.g. 1024x768, or auto.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            row("Quality", help: "auto, low, medium or high (OpenAI). Servers that don't know it ignore it.",
                isSet: current.quality != nil, inherited: inherited.quality, fromWorkspace: workspace?.quality != nil,
                set: { update { $0.quality = inherited.quality ?? "auto" } }, clear: { update { $0.quality = nil } }) {
                Picker("", selection: Binding(get: { current.quality ?? "auto" }, set: { value in update { $0.quality = value } })) {
                    ForEach(ImageOptions.qualities, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            row("Images", help: "How many images each request makes (n).",
                isSet: current.count != nil, inherited: inherited.count.map(String.init), fromWorkspace: workspace?.count != nil,
                set: { update { $0.count = inherited.count ?? 1 } }, clear: { update { $0.count = nil } }) {
                Stepper(value: Binding(get: { current.count ?? 1 }, set: { value in update { $0.count = value } }), in: 1...8) {
                    Text("\(current.count ?? 1)").monospacedDigit()
                }
                .fixedSize()
            }
            row("Seed", help: "The same seed and prompt make the same image on servers that support seeds. Not sent: a new image every time.",
                isSet: current.seed != nil, inherited: inherited.seed.map(String.init), fromWorkspace: workspace?.seed != nil,
                set: { update { $0.seed = inherited.seed ?? Int.random(in: 0..<Int(Int32.max)) } }, clear: { update { $0.seed = nil } }) {
                HStack(spacing: 2) {
                    TextField("", value: Binding(get: { current.seed ?? 0 }, set: { value in update { $0.seed = value } }), format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 96)
                        .monospacedDigit()
                    Button {
                        update { $0.seed = Int.random(in: 0..<Int(Int32.max)) }
                    } label: {
                        Image(systemName: "dice")
                    }
                    .buttonStyle(.borderless)
                    .help("New random seed")
                }
            }
            if canEdit {
                HStack {
                    Toggle("Follow-ups edit the last image", isOn: Binding(
                        get: { current.editsPrevious ?? inherited.editsPrevious ?? true },
                        set: { value in update { $0.editsPrevious = value } }
                    ))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("On: a message without an attached image edits the last image in the chat. Off: every message makes a new image; attach an image to edit it.")
                    Spacer()
                    if current.editsPrevious != nil {
                        revertButton { update { $0.editsPrevious = nil } }
                    } else if workspace?.editsPrevious != nil {
                        SourceBadge(source: .workspace)
                    }
                }
            }
        }
    }

    private func update(_ change: (inout ImageOptions) -> Void) {
        var value = current
        change(&value)
        options = value.isEmpty ? nil : value
    }

    private func row<Editor: View>(
        _ title: String,
        help: String,
        isSet: Bool,
        inherited: String?,
        fromWorkspace: Bool,
        set: @escaping () -> Void,
        clear: @escaping () -> Void,
        @ViewBuilder editor: () -> Editor
    ) -> some View {
        HStack(spacing: 6) {
            Text(title).help(help)
            Spacer(minLength: 4)
            if isSet {
                editor()
                revertButton(clear)
            } else {
                if let inherited {
                    Text(inherited).foregroundStyle(.secondary).monospacedDigit()
                    if fromWorkspace { SourceBadge(source: .workspace) }
                } else {
                    Text("not sent").foregroundStyle(.tertiary)
                }
                Button("Set", action: set).controlSize(.small)
            }
        }
    }

    private func revertButton(_ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "arrow.uturn.backward.circle")
        }
        .buttonStyle(.borderless)
        .help("Use the inherited value")
    }
}

// MARK: - System prompt editor

/// `nil` = inherited (shown greyed); an empty string turns the system prompt off for this layer.
private struct SystemPromptEditor: View {
    @Binding var text: String?
    var inherited: String?
    var font: NSFont

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: Binding(
                get: { text ?? "" },
                set: { text = $0 }
            ))
            .font(Font(font as CTFont))
            .scrollContentBackground(.hidden)
            .frame(minHeight: 70, maxHeight: 180)
            .padding(4)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.25)))
            if text == nil || text?.isEmpty == true {
                Text(placeholder)
                    .font(Font(font as CTFont))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .lineLimit(4)
                    .allowsHitTesting(false)
            }
        }
    }

    private var placeholder: String {
        if text != nil { return "No system prompt" }
        if let inherited, !inherited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return inherited }
        return "No system prompt"
    }
}

// MARK: - Tools

private struct ToolsSection: View {
    var model: WorkspaceModel
    /// `nil` edits the workspace's tools.
    var conversation: Conversation?
    @Environment(AppModel.self) private var app
    @Environment(\.openWindow) private var openWindow
    @State private var showTools = false

    private var selection: ToolSelection { model.toolSelection(for: conversation) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Tools").sectionHeader()
                Spacer()
                Button("MCP Servers…") { openWindow(id: WindowID.mcpServers) }
                    .controlSize(.small)
            }
            if !model.supportsTools {
                Text("This connection is set to not use tools.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                if model.capabilities.serverToolsAvailable {
                    Toggle("Server tools (llama.cpp)", isOn: binding(\.serverToolsEnabled))
                        .help("Tools built into llama-server (--tools); they run in the workspace folder.")
                }
                if app.mcpServers.isEmpty {
                    Text("Add MCP servers to give the model tools.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(app.mcpServers) { server in
                    serverToggle(server)
                }
                if conversation?.tools != nil {
                    Button("Use Workspace Tools") {
                        guard var conversation else { return }
                        conversation.tools = nil
                        model.save(conversation)
                    }
                    .controlSize(.small)
                }
                if !model.availableTools.isEmpty {
                    DisclosureGroup("Individual tools (\(model.availableTools.count))", isExpanded: $showTools) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(model.availableTools) { tool in
                                Toggle(isOn: toolBinding(tool)) {
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(tool.title ?? tool.originalName).lineLimit(1)
                                        Text(tool.sourceName).font(.caption2).foregroundStyle(.secondary)
                                    }
                                }
                                .help(tool.description ?? "")
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.callout)
                }
                GrantsList(model: model)
            }
        }
        .task(id: selection) { await model.refreshAvailableTools() }
    }

    private func serverToggle(_ server: MCPServerConfig) -> some View {
        let state = app.mcpStates[server.id]
        return HStack(spacing: 6) {
            Circle()
                .fill(color(for: state?.phase))
                .frame(width: 7, height: 7)
            Toggle(isOn: Binding(
                get: { selection.mcpServerIDs.contains(server.id) },
                set: { on in update { if on { $0.mcpServerIDs.insert(server.id) } else { $0.mcpServerIDs.remove(server.id) } } }
            )) {
                HStack {
                    Text(server.name).lineLimit(1)
                    Spacer()
                    if let state, state.isConnected {
                        Text("\(state.tools.count)").font(.caption).foregroundStyle(.secondary)
                    } else if let state, state.phase == .failed {
                        Text("failed").font(.caption).foregroundStyle(.red)
                    }
                }
            }
            .disabled(!server.isEnabled)
        }
        .help(state?.error ?? state?.phase.label ?? "")
    }

    private func color(for phase: MCPConnectionPhase?) -> Color {
        switch phase {
        case .connected: .green
        case .failed: .red
        case .some(let phase) where phase.isBusy: .orange
        default: .gray
        }
    }

    private func binding(_ keyPath: WritableKeyPath<ToolSelection, Bool>) -> Binding<Bool> {
        Binding(get: { selection[keyPath: keyPath] }, set: { value in update { $0[keyPath: keyPath] = value } })
    }

    private func toolBinding(_ tool: ToolDefinition) -> Binding<Bool> {
        Binding(
            get: { !selection.disabledToolKeys.contains(tool.key) },
            set: { on in update { if on { $0.disabledToolKeys.remove(tool.key) } else { $0.disabledToolKeys.insert(tool.key) } } }
        )
    }

    private func update(_ change: (inout ToolSelection) -> Void) {
        var tools = selection
        change(&tools)
        if var conversation {
            conversation.tools = tools
            model.save(conversation)
        } else {
            model.updateWorkspace { $0.tools = tools }
        }
        Task { await app.mcpHost.ensureConnected(tools.mcpServerIDs) }
    }
}

/// "Always allow" decisions for this workspace.
private struct GrantsList: View {
    var model: WorkspaceModel

    var body: some View {
        if !model.grants.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Always allowed").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(model.grants) { grant in
                    HStack {
                        Image(systemName: grant.scope == .server ? "server.rack" : "wrench")
                            .foregroundStyle(.secondary)
                        Text(grant.label).lineLimit(1)
                        Spacer()
                        Button {
                            model.revokeGrant(grant)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Ask again before running")
                    }
                    .font(.callout)
                }
            }
            .padding(.top, 4)
        }
    }
}

// MARK: - Statistics

private struct StatsSection: View {
    var controller: ChatController
    var model: WorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("This Chat").sectionHeader()
            contextMeter
            let averages = controller.averages
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                if let live = controller.liveMetrics, controller.isGenerating {
                    row("Now", live.generationSpeed.map { "\(MetricsFormatter.speed($0.value)) tok/s" } ?? "—")
                }
                row("Generation", averages.generation.map { "\(MetricsFormatter.speed($0)) tok/s avg" } ?? "—")
                row("Prompt", averages.prompt.map { "\(MetricsFormatter.speed($0)) tok/s avg" } ?? "—")
                row("Generated", "\(MetricsFormatter.tokens(averages.tokens)) tokens")
                row("Messages", "\(controller.pathMessageCount)")
            }
            .font(.callout)
        }
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }
    }

    @ViewBuilder
    private var contextMeter: some View {
        let usage = controller.contextUsage
        if let total = usage.total, let fraction = usage.fraction {
            VStack(alignment: .leading, spacing: 3) {
                ProgressView(value: min(1, fraction))
                    .tint(fraction > 0.9 ? Color.orange : Color.accentColor)
                Text("≈ \(MetricsFormatter.tokens(usage.used)) of \(MetricsFormatter.tokens(total)) context tokens")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if usage.used > 0 {
            Text("≈ \(MetricsFormatter.tokens(usage.used)) context tokens")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Workspace

private struct WorkspaceSection: View {
    var model: WorkspaceModel
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Workspace").sectionHeader()
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(saveName)
                .onAppear { name = model.workspace.name }
                .onChange(of: model.workspace.name) { _, newValue in name = newValue }
            HStack {
                Image(systemName: "folder").foregroundStyle(.secondary)
                Text(directoryLabel)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .font(.callout)
                    .help("Working directory for the terminal, launch command, server tools and MCP roots")
                Spacer()
                Button("Choose…", action: chooseDirectory)
                    .controlSize(.small)
            }
        }
    }

    private var directoryLabel: String {
        guard let path = model.workspace.workingDirectory else { return "Home folder" }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private func saveName() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != model.workspace.name else { return }
        model.updateWorkspace { $0.name = trimmed }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = model.workspace.workingDirectory.map { URL(fileURLWithPath: $0) }
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                model.updateWorkspace { $0.workingDirectory = url.path }
                model.terminal.setWorkingDirectory(url.path)
                await model.app.mcpHost.rootsChanged()
            }
        }
    }
}
