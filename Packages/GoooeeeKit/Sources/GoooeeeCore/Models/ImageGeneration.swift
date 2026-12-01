import Foundation

/// Request options for image models (the OpenAI Images API). Layered workspace → chat like the
/// other settings; a `nil` field inherits.
public struct ImageOptions: Codable, Sendable, Hashable {
    /// `WIDTHxHEIGHT` or `auto`.
    public var size: String?
    /// `auto`, `low`, `medium`, `high` (OpenAI); other servers may ignore it.
    public var quality: String?
    /// Images per request (`n`).
    public var count: Int?
    /// Fixed seed. Not part of OpenAI's API; servers that don't know it ignore it.
    public var seed: Int?
    /// A follow-up prompt without an attached image edits the last image in the conversation.
    public var editsPrevious: Bool?

    public init(size: String? = nil, quality: String? = nil, count: Int? = nil, seed: Int? = nil, editsPrevious: Bool? = nil) {
        self.size = size
        self.quality = quality
        self.count = count
        self.seed = seed
        self.editsPrevious = editsPrevious
    }

    public var isEmpty: Bool {
        size == nil && quality == nil && count == nil && seed == nil && editsPrevious == nil
    }

    /// This layer's values, with `base` filling the ones it doesn't set.
    public func merged(over base: ImageOptions) -> ImageOptions {
        ImageOptions(
            size: size ?? base.size,
            quality: quality ?? base.quality,
            count: count ?? base.count,
            seed: seed ?? base.seed,
            editsPrevious: editsPrevious ?? base.editsPrevious
        )
    }

    /// What applies when no layer sets a value. Servers default to their largest size when none is
    /// sent (2048×2048 on some), which is slow, so a size is always sent.
    public static let defaults = ImageOptions(size: defaultSize, editsPrevious: true)
    public static let defaultSize = "1024x1024"

    /// Sizes offered in menus; any `WIDTHxHEIGHT` can be typed.
    public static let sizePresets = ["512x512", "768x768", "1024x1024", "1024x1536", "1536x1024", "2048x2048", "auto"]
    public static let qualities = ["auto", "low", "medium", "high"]

    /// Whether `size` is `auto` or `WIDTHxHEIGHT` with positive numbers.
    public static func isValidSize(_ size: String) -> Bool {
        if size == "auto" { return true }
        return pixelSize(size) != nil
    }

    /// `1024x768` → (1024, 768). Accepts `×` too.
    public static func pixelSize(_ size: String) -> (width: Int, height: Int)? {
        let parts = size.lowercased().replacingOccurrences(of: "×", with: "x").split(separator: "x")
        guard parts.count == 2,
            let width = Int(parts[0].trimmingCharacters(in: .whitespaces)),
            let height = Int(parts[1].trimmingCharacters(in: .whitespaces)),
            width > 0, height > 0
        else { return nil }
        return (width, height)
    }

    /// The request fields these options produce, as `name value` pairs in a fixed order.
    public var sentFields: [(name: String, value: String)] {
        var fields: [(String, String)] = []
        if let size, !size.isEmpty { fields.append(("size", size)) }
        if let quality, !quality.isEmpty { fields.append(("quality", quality)) }
        if let count, count > 0 { fields.append(("n", String(count))) }
        if let seed { fields.append(("seed", String(seed))) }
        return fields
    }
}

/// An image model's abilities, for models served through `/images/generations` and `/images/edits`.
public struct ImageModelSupport: Sendable, Hashable {
    /// The model accepts input images (`/images/edits`).
    public var canEdit: Bool

    public init(canEdit: Bool = true) {
        self.canEdit = canEdit
    }

    /// Whether a model is an image model: what the server reports, else the profile's switch (for
    /// servers that report nothing, or list unloaded models without capabilities). `nil` for chat models.
    public static func resolve(model: RemoteModel?, profile: ModelProfile) -> ImageModelSupport? {
        let generates = model?.usesImagesAPI ?? profile.imageGeneration ?? false
        guard generates else { return nil }
        return ImageModelSupport(canEdit: model?.editsImages ?? true)
    }
}
