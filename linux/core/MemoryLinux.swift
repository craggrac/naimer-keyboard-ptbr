// Memory figures for the log, for the keyboard and its decoder: Memory.swift's Linux side, from /proc.
import Foundation

enum Memory {
    struct Process {
        var footprintMB: Double
        var residentMB: Double
        var pageins: UInt64
        var notResidentMB: Double { max(0, footprintMB - residentMB) }
    }

    struct System {
        var swapUsedMB: Double
        var pressure: Int
        var swapins: UInt64
        var decompressions: UInt64
    }

    private static func read(_ path: String) -> String? { try? String(contentsOfFile: path, encoding: .utf8) }

    private static func statusKB(_ text: String, _ key: String) -> Double? {
        for line in text.split(separator: "\n") where line.hasPrefix(key + ":") {
            return Double(line.dropFirst(key.count + 1).split(separator: " ").first ?? "")
        }
        return nil
    }

    static func process(_ pid: Int32) -> Process? {
        guard let s = read("/proc/\(pid)/status"), let rss = statusKB(s, "VmRSS") else { return nil }
        let swap = statusKB(s, "VmSwap") ?? 0
        return Process(footprintMB: (rss + swap) / 1024, residentMB: rss / 1024, pageins: statField(pid, 9) ?? 0)
    }

    // field N (from 0) of /proc/PID/stat after the command name
    private static func statField(_ pid: Int32, _ n: Int) -> UInt64? {
        guard let stat = read("/proc/\(pid)/stat"), let close = stat.lastIndex(of: ")") else { return nil }
        let f: [Substring] = stat[stat.index(after: close)...].split(separator: " ")
        return f.count > n ? UInt64(f[n]) : nil
    }

    static func children(of pid: Int32) -> [(pid: Int32, start: UInt64)] {
        var out: [(pid: Int32, start: UInt64)] = []
        guard let tasks = try? FileManager.default.contentsOfDirectory(atPath: "/proc/\(pid)/task") else { return [] }
        for t in tasks {
            for c in (read("/proc/\(pid)/task/\(t)/children") ?? "").split(separator: " ") {
                if let p = Int32(c), let s = startTime(p) { out.append((p, s)) }
            }
        }
        return Array(out.prefix(64))
    }

    static func startTime(_ pid: Int32) -> UInt64? { statField(pid, 19) }

    static func system() -> System {
        let m = read("/proc/meminfo") ?? ""
        let total = statusKB(m, "SwapTotal") ?? 0, free = statusKB(m, "SwapFree") ?? 0
        let vm = read("/proc/vmstat") ?? ""
        var swapins: UInt64 = 0
        for line in vm.split(separator: "\n") where line.hasPrefix("pswpin ") { swapins = UInt64(line.dropFirst(7)) ?? 0 }
        return System(swapUsedMB: (total - free) / 1024, pressure: -1, swapins: swapins, decompressions: 0)
    }
}
