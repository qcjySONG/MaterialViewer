import Foundation

/// 限流闸门：限制并发数，等待可被任务取消打断。
///
/// `acquire()` 返回 `false` 表示等待期间任务已被取消，调用方不持有许可，不得调用 `release()`。
final class LoadGate: @unchecked Sendable {
    private let lock = NSLock()
    private var available: Int
    private var waiters: [(id: Int, cont: CheckedContinuation<Bool, Never>)] = []
    private var cancelledIDs: Set<Int> = []
    private var nextID = 0

    init(_ capacity: Int) {
        available = max(1, capacity)
    }

    func acquire() async -> Bool {
        let id = lock.withLock { nextID += 1; return nextID }

        let granted = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
                lock.lock()
                if cancelledIDs.remove(id) != nil {
                    lock.unlock()
                    cont.resume(returning: false)
                } else if available > 0 {
                    available -= 1
                    lock.unlock()
                    cont.resume(returning: true)
                } else {
                    waiters.append((id, cont))
                    lock.unlock()
                }
            }
        } onCancel: {
            lock.lock()
            if let i = waiters.firstIndex(where: { $0.id == id }) {
                let w = waiters.remove(at: i)
                lock.unlock()
                w.cont.resume(returning: false)
            } else {
                cancelledIDs.insert(id)
                lock.unlock()
            }
        }

        // 已被授予但随后取消：调用方看到 true 后会自行检查 Task.isCancelled 并释放。
        lock.withLock { _ = cancelledIDs.remove(id) }
        return granted
    }

    func release() {
        lock.lock()
        if waiters.isEmpty {
            available += 1
            lock.unlock()
        } else {
            let w = waiters.removeFirst()
            lock.unlock()
            w.cont.resume(returning: true)
        }
    }
}
