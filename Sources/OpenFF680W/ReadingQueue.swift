import Foundation

/// Text recognition (dates, notes on backs) runs here: on its own threads, two at a time. Vision blocks the
/// thread it runs on; run on Swift's shared threads, thirty photos' reads at once took every one of them while
/// Vision's one-time setup after an install waited for a free one, and the app stood still.
enum ReadingQueue {
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "Text recognition"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()

    static func run<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.addOperation { continuation.resume(returning: work()) }
        }
    }
}
