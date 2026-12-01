import AppKit
import GoooeeeCore
import GoooeeeTranscript

// MARK: - Generated images

/// Images an image model made, side by side at their aspect ratio. Clicking one opens it;
/// right-clicking offers copy and save.
final class GeneratedImagesCell: TranscriptCellView {
    private var tiles: [AttachmentTileView] = []

    private static let verticalPadding: CGFloat = 6
    private static let gap: CGFloat = 8
    private static let maxHeight: CGFloat = 512

    /// Frames of the images in a column of `width`, top-left at the origin.
    static func frames(for images: [AttachmentSummary], width: CGFloat) -> [CGRect] {
        guard !images.isEmpty else { return [] }
        let available = (width - gap * CGFloat(images.count - 1)) / CGFloat(images.count)
        var x: CGFloat = 0
        return images.map { image in
            let pixels = image.pixelSize.map { CGSize(width: $0.width, height: $0.height) } ?? CGSize(width: 1024, height: 1024)
            let aspect = pixels.width / max(1, pixels.height)
            // Never wider than the column share, taller than maxHeight, or larger than the image itself.
            let imageWidth = min(available, maxHeight * aspect, pixels.width).rounded(.down)
            let frame = CGRect(x: x, y: 0, width: max(1, imageWidth), height: max(1, (imageWidth / aspect).rounded(.down)))
            x += frame.width + gap
            return frame
        }
    }

    static func height(for row: TranscriptRow, width: CGFloat, context: TranscriptContext) -> CGFloat {
        guard case .images(let content) = row.kind else { return 1 }
        let tallest = frames(for: content.images, width: context.column(for: width).width).map(\.height).max() ?? 0
        return verticalPadding * 2 + tallest
    }

    override func configure(_ row: TranscriptRow, context: TranscriptContext) {
        super.configure(row, context: context)
        guard case .images(let content) = row.kind else { return }
        let messageID = row.messageID
        let message = context.message(messageID)
        while tiles.count < content.images.count {
            let tile = AttachmentTileView(frame: .zero)
            tiles.append(tile)
            addSubview(tile)
        }
        for (index, tile) in tiles.enumerated() {
            guard index < content.images.count else {
                tile.isHidden = true
                continue
            }
            let summary = content.images[index]
            let full = message?.attachments.first { $0.id == summary.id }
            tile.isHidden = false
            tile.configure(summary: summary, thumbnail: full.flatMap { context.displayImage(for: $0) }, icon: "photo")
            tile.onClick = { [weak context] in context?.openAttachment(messageID: messageID, attachmentID: summary.id) }
            tile.menuItems = { [weak context] in context?.attachmentMenuItems(messageID: messageID, attachmentID: summary.id) ?? [] }
        }
    }

    override func layout() {
        super.layout()
        guard let row, case .images(let content) = row.kind else { return }
        let column = self.column
        for (tile, frame) in zip(tiles, Self.frames(for: content.images, width: column.width)) {
            tile.frame = frame.offsetBy(dx: column.x, dy: Self.verticalPadding)
        }
    }
}
