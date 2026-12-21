// One JSON request a line on stdin, one answer a line on the protocol's descriptor, as decoder/homerow/server.py serves
// them: what came in together is answered together, and a reading asked for before a newer one in the same batch is
// skipped (only the newest keys matter), unless it ends a line.
import Foundation

final class NKServe {
    let bridge: NKBridge
    let out: Int32

    init(bridge: NKBridge, out: Int32) {
        self.bridge = bridge
        self.out = out
    }

    static func say(_ obj: [String: Any], to fd: Int32) {
        guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        d.append(0x0A)
        d.withUnsafeBytes { p in
            var off = 0
            while off < p.count {
                let n = write(fd, p.baseAddress! + off, p.count - off)
                if n < 0 && errno == EINTR { continue }
                if n <= 0 { return }
                off += n
            }
        }
    }

    func run(from fd: Int32 = 0) {
        var buf = [UInt8](repeating: 0, count: 1 << 16)
        var pending = Data()
        var eof = false
        while !eof {
            let n = read(fd, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            pending.append(contentsOf: buf[0..<n])
            var p = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            while poll(&p, 1, 0) > 0 {
                let m = read(fd, &buf, buf.count)
                if m < 0 && errno == EINTR { continue }
                if m <= 0 { eof = true; break }
                pending.append(contentsOf: buf[0..<m])
            }
            var lines: [Data] = []
            while let nl = pending.firstIndex(of: 0x0A) {
                lines.append(pending[pending.startIndex..<nl])
                pending.removeSubrange(pending.startIndex...nl)
            }
            for a in answer(lines) { Self.say(a, to: out) }
        }
    }

    func answer(_ lines: [Data]) -> [[String: Any]] {
        let reqs: [[String: Any]] = lines.compactMap { line in
            guard line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] ?? ["op": "bad"]
        }
        let lastDecode = reqs.lastIndex { $0["op"] as? String == "decode" } ?? -1
        return reqs.enumerated().map { i, r in
            let op = r["op"] as? String
            if op == "bad" { return ["id": NSNull(), "error": "BadRequest"] }
            if op == "decode" && i < lastDecode && !((r["typed"] as? String)?.hasSuffix("\n") ?? false) {
                return ["id": r["id"] ?? NSNull(), "skipped": true]
            }
            return bridge.handle(r)
        }
    }
}
