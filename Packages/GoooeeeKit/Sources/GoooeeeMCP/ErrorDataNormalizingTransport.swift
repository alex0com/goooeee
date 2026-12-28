import Foundation
import Logging
import MCP

/// Wraps a transport and rewrites JSON-RPC error responses whose `data` isn't an object.
///
/// JSON-RPC allows `error.data` to be any value, but the SDK (0.12.1) decodes it as an object.
/// Any other value fails the whole response, which the client then drops as an unexpected
/// message, leaving the request waiting forever. Home Assistant answers unknown methods with
/// `"data": "<method>"`, which stalled connecting at `resources/templates/list`.
/// A string becomes `{"detail": ...}` (the SDK shows it as the error text); other values are dropped.
actor ErrorDataNormalizingTransport: Transport {
    let inner: any Transport
    nonisolated let logger = Logger(label: "goooeee.mcp.transport")

    init(wrapping inner: any Transport) {
        self.inner = inner
    }

    func connect() async throws { try await inner.connect() }
    func disconnect() async { await inner.disconnect() }
    func send(_ data: Data) async throws { try await inner.send(data) }

    func receive() -> AsyncThrowingStream<Data, Swift.Error> {
        let (stream, continuation) = AsyncThrowingStream<Data, Swift.Error>.makeStream()
        let inner = self.inner
        let task = Task {
            do {
                for try await data in await inner.receive() {
                    continuation.yield(Self.normalized(data))
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    static func normalized(_ data: Data) -> Data {
        // Cheap check first: most messages aren't errors.
        guard data.range(of: Data("\"error\"".utf8)) != nil,
              let json = try? JSONSerialization.jsonObject(with: data) else { return data }
        if var message = json as? [String: Any] {
            guard normalize(&message) else { return data }
            return (try? JSONSerialization.data(withJSONObject: message)) ?? data
        }
        if var batch = json as? [[String: Any]] {
            var changed = false
            for index in batch.indices where normalize(&batch[index]) { changed = true }
            guard changed else { return data }
            return (try? JSONSerialization.data(withJSONObject: batch)) ?? data
        }
        return data
    }

    /// Returns whether `message` was changed.
    private static func normalize(_ message: inout [String: Any]) -> Bool {
        guard var error = message["error"] as? [String: Any],
              let value = error["data"], !(value is [String: Any]) else { return false }
        if let text = value as? String {
            error["data"] = ["detail": text]
        } else {
            error["data"] = nil
        }
        message["error"] = error
        return true
    }
}
