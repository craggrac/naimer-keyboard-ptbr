// naimer.bin, mapped read-only: the header, the section table and the JSON metadata (format: tiny/py/export.py).

import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

enum TinyError: Error, CustomStringConvertible {
    case cannotOpen(String)
    case badFormat(String)

    var description: String {
        switch self {
        case .cannotOpen(let s): return "naimer.bin: cannot open \(s)"
        case .badFormat(let s): return "naimer.bin: \(s)"
        }
    }
}

final class TinyFile {
    let base: UnsafeRawPointer
    let size: Int
    let meta: [String: Any]
    private let sections: [String: (offset: Int, size: Int)]

    init(url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw TinyError.cannotOpen(url.path) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0 else { throw TinyError.cannotOpen(url.path) }
        size = Int(st.st_size)
        guard size >= 16, let p = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0),
              p != UnsafeMutableRawPointer(bitPattern: -1) else { throw TinyError.cannotOpen(url.path) }
        let base = UnsafeRawPointer(p), size = self.size
        self.base = base
        var ok = false
        defer { if !ok { munmap(p, size) } }
        guard memcmp(base, "NAIMRTNY", 8) == 0 else { throw TinyError.badFormat("not a naimer.bin") }
        let version = base.loadUnaligned(fromByteOffset: 8, as: UInt32.self)
        guard version == 1 else { throw TinyError.badFormat("version \(version)") }
        let count = Int(base.loadUnaligned(fromByteOffset: 12, as: UInt32.self))
        var secs: [String: (offset: Int, size: Int)] = [:]
        guard 16 + 24 * count <= size else { throw TinyError.badFormat("truncated header") }
        for i in 0..<count {
            let e = 16 + 24 * i
            var tag = ""
            for j in 0..<8 {
                let c = base.load(fromByteOffset: e + j, as: UInt8.self)
                if c != 0 { tag.unicodeScalars.append(Unicode.Scalar(c)) }
            }
            let off = Int(base.loadUnaligned(fromByteOffset: e + 8, as: UInt64.self))
            let len = Int(base.loadUnaligned(fromByteOffset: e + 16, as: UInt64.self))
            guard off % 16 == 0, off + len <= size else { throw TinyError.badFormat("section \(tag) out of the file") }
            secs[tag] = (off, len)
        }
        sections = secs
        guard let m = secs["meta"],
              let json = try? JSONSerialization.jsonObject(with: Data(bytes: base + m.offset, count: m.size)),
              let dict = json as? [String: Any] else { throw TinyError.badFormat("bad metadata") }
        meta = dict
        ok = true
    }

    deinit {
        munmap(UnsafeMutableRawPointer(mutating: base), size)
    }

    func bytes(_ tag: String) throws -> UnsafeRawBufferPointer {
        guard let s = sections[tag] else { throw TinyError.badFormat("no section \(tag)") }
        return UnsafeRawBufferPointer(start: base + s.offset, count: s.size)
    }

    func array<T>(_ tag: String, _ type: T.Type) throws -> UnsafeBufferPointer<T> {
        let b = try bytes(tag)
        guard b.count % MemoryLayout<T>.stride == 0 else { throw TinyError.badFormat("section \(tag) size") }
        return UnsafeBufferPointer(start: b.baseAddress!.assumingMemoryBound(to: T.self),
                                   count: b.count / MemoryLayout<T>.stride)
    }

    func int(_ key: String) throws -> Int {
        guard let v = meta[key] as? NSNumber else { throw TinyError.badFormat("meta \(key)") }
        return v.intValue
    }

    func double(_ key: String) throws -> Double {
        guard let v = meta[key] as? NSNumber else { throw TinyError.badFormat("meta \(key)") }
        return v.doubleValue
    }

    func string(_ key: String) throws -> String {
        guard let v = meta[key] as? String else { throw TinyError.badFormat("meta \(key)") }
        return v
    }
}
