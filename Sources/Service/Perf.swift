import Foundation

/// 性能探针：只在环境变量 MV_PERF=1 时向 /tmp/mv_perf.log 追加时间戳。
/// 正常使用不启用，不写任何文件。
enum Perf {
    static let enabled = ProcessInfo.processInfo.environment["MV_PERF"] == "1"
    private static let start = Date()

    static func mark(_ label: @autoclosure () -> String) {
        guard enabled else { return }
        let line = String(format: "%.0fms %@\n", Date().timeIntervalSince(start) * 1000, label())
        let url = URL(fileURLWithPath: "/tmp/mv_perf.log")
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line.data(using: .utf8)!)
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}
