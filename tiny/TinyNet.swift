// The column encoder of naimer.bin: a pre-LN transformer over the typed positions (research/tiny/net.py), int8 weights
// with one scale per output row, computed in Float32. Matrix products go to Accelerate on Apple platforms and to a
// packed SIMD kernel elsewhere (or with TINY_NO_ACCELERATE), split over a few threads when they are large.
// Accelerate: the weights are expanded to Float32 once (fast, 4 bytes per weight in memory) or, with expand false, left
// int8 in the mapped file and expanded per matrix product into one scratch buffer (for the iPhone's memory limit).
// SIMD kernels: the weights are repacked once into int8 panels (1 byte per weight) whatever expand says; each panel is
// converted to Float32 once per product, and each output is s[n] * sum_k x[k] q[n][k] + b[n].
// x86-64 Linux: build.sh also compiles the SIMD kernels (TinyKernels, at the end) alone with TINY_KERNEL_ONLY as module
// TinyNetV3 for x86-64-v3 (AVX2, sums by fused multiply-add), linked in with TINY_X86_64_V3; they run only where
// TinyMath.simd says the loader found every x86-64-v3 feature usable, else the portable ones (SSE2).

#if !TINY_KERNEL_ONLY
import Foundation
import Dispatch
#if canImport(Accelerate) && !TINY_NO_ACCELERATE
import Accelerate
#endif
#if TINY_X86_64_V3
import TinyNetV3
#endif

/// y = x W^T + b for a torch Linear: q int8 [N][K] (in the mapped file) times one scale per row n; w the Float32
/// weights [N][K] for Accelerate, nil when not expanded; p the int8 panels [N/8][K][8] of the SIMD kernels
struct TinyLinear {
    let K: Int
    let N: Int
    let q: UnsafePointer<Int8>
    let s: UnsafePointer<Float>
    let w: UnsafeMutablePointer<Float>?
    let b: UnsafePointer<Float>?
    var p: UnsafeMutablePointer<Int8>? = nil
}

enum TinyMath {
    #if canImport(Accelerate) && !TINY_NO_ACCELERATE
    static let accelerate = true
    #else
    static let accelerate = false
    #endif

    /// width of the weight panels of the SIMD kernel (8 floats: one AVX or two SSE / NEON registers)
    static let W = 8

    /// the SIMD kernels that run: "x86-64-v3" (TinyNetV3) or "portable"; TINY_SIMD=portable forces the portable ones
    static let simd: String = {
        #if TINY_X86_64_V3
        if ProcessInfo.processInfo.environment["TINY_SIMD"] != "portable" && loaderHasX86_64V3() { return "x86-64-v3" }
        #endif
        return "portable"
    }()
    static let v3 = simd == "x86-64-v3"

    #if TINY_X86_64_V3
    /// every feature of x86-64-v2 and -v3 usable, in the CPU features of glibc's loader (the ones it chooses its
    /// glibc-hwcaps/x86-64-v3 libraries by: CPUID, what the kernel enabled in XCR0, GLIBC_TUNABLES); false without them
    /// (glibc before 2.33, another libc)
    static func loaderHasX86_64V3() -> Bool {
        typealias Leaf = @convention(c) (UInt32) -> UnsafeRawPointer?
        guard let h = dlopen(nil, RTLD_NOW) else { return false }
        defer { dlclose(h) }
        guard let f = dlsym(h, "__x86_get_cpuid_feature_leaf") else { return false }
        let leaf = unsafeBitCast(f, to: Leaf.self)
        // (CPUID_INDEX_*, register 0 eax 1 ebx 2 ecx 3 edx, bit) as in glibc's <bits/platform/x86.h>
        let need: [(UInt32, Int, Int)] = [
            (0, 2, 0), (0, 2, 9), (0, 2, 13), (0, 2, 19), (0, 2, 20), (0, 2, 23),  // SSE3 SSSE3 CX16 SSE4.1 SSE4.2 POPCNT
            (2, 2, 0),                                                             // LAHF/SAHF
            (0, 2, 12), (0, 2, 22), (0, 2, 28), (0, 2, 29),                        // FMA MOVBE AVX F16C
            (1, 1, 3), (1, 1, 5), (1, 1, 8), (2, 2, 5),                            // BMI1 AVX2 BMI2 LZCNT
        ]
        return need.allSatisfy { l, r, b in
            // struct cpuid_feature { unsigned int cpuid_array[4]; unsigned int active_array[4]; }
            guard let p = leaf(l) else { return false }
            return p.load(fromByteOffset: 16 + 4 * r, as: UInt32.self) & (1 << UInt32(b)) != 0
        }
    }
    #endif

    /// the Float32 weights of l for Accelerate, written to w (N * K floats, [N][K])
    static func expand(_ l: TinyLinear, into w: UnsafeMutablePointer<Float>) {
        let N = l.N, K = l.K
        for n in 0..<N {
            let s = l.s[n], src = l.q + n * K, dst = w + n * K
            var k = 0
            while k + 16 <= K {
                let v = UnsafeRawPointer(src + k).loadUnaligned(as: SIMD16<Int8>.self)
                UnsafeMutableRawPointer(dst + k).storeBytes(of: SIMD16<Float>(v) * s, as: SIMD16<Float>.self)
                k += 16
            }
            while k < K { dst[k] = Float(src[k]) * s; k += 1 }
        }
    }

    /// the int8 panels [N/W][K][W] of l for the SIMD kernels, written to p (N * K bytes)
    static func pack(_ l: TinyLinear, into p: UnsafeMutablePointer<Int8>) {
        let N = l.N, K = l.K
        precondition(N % W == 0)
        for n in 0..<N {
            let src = l.q + n * K, dst = p + (n / W) * K * W + n % W
            for k in 0..<K { dst[k * W] = src[k] }
        }
    }

    /// y[M][N] = x[M][K] W^T + b; scratch (N * K floats) holds the weights when l is not expanded (Accelerate)
    static func linear(_ x: UnsafePointer<Float>, ldx: Int, M: Int, _ l: TinyLinear, _ y: UnsafeMutablePointer<Float>,
                       ldy: Int, threads: Int, scratch: UnsafeMutablePointer<Float>?) {
        #if canImport(Accelerate) && !TINY_NO_ACCELERATE
        let w: UnsafeMutablePointer<Float>
        if let e = l.w {
            w = e
        } else {
            w = scratch!
            expand(l, into: w)
        }
        if let b = l.b {
            for i in 0..<M { (y + i * ldy).initialize(from: b, count: l.N) }
        }
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(M), Int32(l.N), Int32(l.K), 1, x, Int32(ldx),
                    w, Int32(l.K), l.b == nil ? 0 : 1, y, Int32(ldy))
        #else
        packedI8(x, ldx: ldx, M: M, l, y, ldy: ldy, threads: threads)
        #endif
    }

    /// y[M][N] = s * (x[M][K] Q) + b, Q the int8 panels of l
    static func packedI8(_ x: UnsafePointer<Float>, ldx: Int, M: Int, _ l: TinyLinear, _ y: UnsafeMutablePointer<Float>,
                         ldy: Int, threads: Int) {
        let K = l.K, np = l.N / W, q = UnsafePointer(l.p!)
        let run = { (lo: Int, hi: Int) in
            // the Float32 copy of the panels being read (two at a time in the x86-64-v3 kernel)
            withUnsafeTemporaryAllocation(of: Float.self, capacity: 2 * K * W) { tile in
                #if TINY_X86_64_V3
                if v3 {
                    TinyNetV3.TinyKernels.i8(x, ldx, M, K, q, lo, hi, y, ldy, l.s, l.b, tile.baseAddress!)
                    return
                }
                #endif
                TinyKernels.i8(x, ldx, M, K, q, lo, hi, y, ldy, l.s, l.b, tile.baseAddress!)
            }
        }
        let nt = (threads > 1 && M * K * l.N >= 1 << 19) ? min(threads, np) : 1
        if nt == 1 {
            run(0, np)
            return
        }
        let per = ((np + nt - 1) / nt + 1) & ~1
        DispatchQueue.concurrentPerform(iterations: nt) { t in
            let lo = t * per, hi = min(np, lo + per)
            if lo < hi { run(lo, hi) }
        }
    }

    /// y[M][N] = x[M][K] * P + bias, P in panels [N/W][K][W]
    static func packed(_ x: UnsafePointer<Float>, ldx: Int, M: Int, K: Int, panels: UnsafePointer<Float>, N: Int,
                       _ y: UnsafeMutablePointer<Float>, ldy: Int, bias: UnsafePointer<Float>?, threads: Int) {
        let np = N / W
        let nt = (threads > 1 && M * K * N >= 1 << 19) ? min(threads, np) : 1
        if nt == 1 {
            panelRange(x, ldx, M, K, panels, 0, np, y, ldy, bias)
            return
        }
        // an even number of panels each: the x86-64-v3 kernel takes them two at a time
        let per = ((np + nt - 1) / nt + 1) & ~1
        DispatchQueue.concurrentPerform(iterations: nt) { t in
            let lo = t * per, hi = min(np, lo + per)
            if lo < hi { panelRange(x, ldx, M, K, panels, lo, hi, y, ldy, bias) }
        }
    }

    @inline(__always)
    private static func panelRange(_ x: UnsafePointer<Float>, _ ldx: Int, _ M: Int, _ K: Int, _ panels: UnsafePointer<Float>,
                                   _ lo: Int, _ hi: Int, _ y: UnsafeMutablePointer<Float>, _ ldy: Int,
                                   _ bias: UnsafePointer<Float>?) {
        #if TINY_X86_64_V3
        if v3 {
            TinyNetV3.TinyKernels.f32(x, ldx, M, K, panels, lo, hi, y, ldy, bias)
            return
        }
        #endif
        TinyKernels.f32(x, ldx, M, K, panels, lo, hi, y, ldy, bias)
    }

    // erf to ~4e-7 (Eigen's rational approximation), the reference's fast_erf
    @inline(__always)
    static func erf16(_ v: SIMD16<Float>) -> SIMD16<Float> {
        let x = v.clamped(lowerBound: SIMD16(repeating: -4), upperBound: SIMD16(repeating: 4))
        let x2 = x * x
        var p = SIMD16<Float>(repeating: -2.72614225801306e-10)
        p = p * x2 + SIMD16(repeating: 2.77068142495902e-08)
        p = p * x2 + SIMD16(repeating: -2.10102402082508e-06)
        p = p * x2 + SIMD16(repeating: -5.69250639462346e-05)
        p = p * x2 + SIMD16(repeating: -7.34990630326855e-04)
        p = p * x2 + SIMD16(repeating: -2.95459980854025e-03)
        p = p * x2 + SIMD16(repeating: -1.60960333262415e-02)
        p = p * x
        var q = SIMD16<Float>(repeating: -1.45660718464996e-05)
        q = q * x2 + SIMD16(repeating: -2.13374055278905e-04)
        q = q * x2 + SIMD16(repeating: -1.68282697438203e-03)
        q = q * x2 + SIMD16(repeating: -7.37332916720468e-03)
        q = q * x2 + SIMD16(repeating: -1.42647390514189e-02)
        return p / q
    }
}

final class TinyNet {
    let layers: Int, d: Int, heads: Int, maxLen: Int, inV: Int
    /// readings of each input id (out indices, in the file's order); empty for spaces and literals
    let reads: [[Int]]
    /// classes of the edits heads (meta "edits": a model that reads slips, tiny/noisy): out has one more row (a key
    /// typed twice) and ins as many (each character missed right before a position, then none); 0 for a model without
    /// them
    let editClasses: Int
    var threads = 1

    private struct Layer {
        let ln1g: UnsafePointer<Float>, ln1b: UnsafePointer<Float>, ln2g: UnsafePointer<Float>, ln2b: UnsafePointer<Float>
        let qkv: TinyLinear, proj: TinyLinear, ff1: TinyLinear, ff2: TinyLinear
    }

    private let embQ: UnsafePointer<Int8>, embS: UnsafePointer<Float>
    private let posQ: UnsafePointer<Int8>, posS: UnsafePointer<Float>
    private let blocks: [Layer]
    private let lnG: UnsafePointer<Float>, lnB: UnsafePointer<Float>
    private let outW: UnsafeMutablePointer<Float>, outB: UnsafePointer<Float>
    private let insW: UnsafeMutablePointer<Float>?, insB: UnsafePointer<Float>?
    private var owned: [UnsafeMutablePointer<Float>] = []
    private var ownedPanels: [UnsafeMutablePointer<Int8>] = []
    /// the weights of one matrix product when they are not expanded (Accelerate)
    private let scratch: UnsafeMutablePointer<Float>?
    private let ownedFloats: Int, ownedInt8: Int
    private var cap = 0
    private var bx, bh, bqkv, batt, bf, bs, bk, bv: UnsafeMutablePointer<Float>

    let file: TinyFile

    init(file: TinyFile, outChars: [Character], readsByInput: [[Int]], expand: Bool) throws {
        self.file = file
        layers = try file.int("layers")
        d = try file.int("d")
        heads = try file.int("heads")
        maxLen = try file.int("max_len")
        inV = try file.int("in_v")
        reads = readsByInput
        guard let table = file.meta["tensors"] as? [String: [Any]] else { throw TinyError.badFormat("meta tensors") }
        let tens = try file.bytes("tens")
        func raw(_ name: String, _ count: Int, _ size: Int) throws -> UnsafeRawPointer {
            guard let e = table[name], e.count == 3, let off = (e[2] as? NSNumber)?.intValue,
                  let shape = e[1] as? [NSNumber], shape.reduce(1, { $0 * $1.intValue }) == count,
                  off + count * size <= tens.count else { throw TinyError.badFormat("tensor \(name)") }
            return tens.baseAddress! + off
        }
        func f32(_ name: String, _ n: Int) throws -> UnsafePointer<Float> {
            try raw(name, n, 4).assumingMemoryBound(to: Float.self)
        }
        func i8(_ name: String, _ n: Int) throws -> UnsafePointer<Int8> {
            try raw(name, n, 1).assumingMemoryBound(to: Int8.self)
        }
        var owned: [UnsafeMutablePointer<Float>] = []
        var panels: [UnsafeMutablePointer<Int8>] = []
        var floats = 0, int8 = 0
        func lin(_ name: String, _ N: Int, _ K: Int) throws -> TinyLinear {
            var l = TinyLinear(K: K, N: N, q: try i8(name + ".w", N * K), s: try f32(name + ".s", N), w: nil,
                               b: try f32(name + ".b", N))
            if !TinyMath.accelerate {
                let p = UnsafeMutablePointer<Int8>.allocate(capacity: N * K)
                TinyMath.pack(l, into: p)
                panels.append(p)
                int8 += N * K
                l.p = p
            } else if expand {
                let w = UnsafeMutablePointer<Float>.allocate(capacity: N * K)
                TinyMath.expand(l, into: w)
                owned.append(w)
                floats += N * K
                l = TinyLinear(K: K, N: N, q: l.q, s: l.s, w: w, b: l.b)
            }
            return l
        }
        let d = self.d
        embQ = try i8("emb.w", inV * d)
        embS = try f32("emb.s", inV)
        posQ = try i8("pos.w", maxLen * d)
        posS = try f32("pos.s", maxLen)
        var bl: [Layer] = []
        for i in 0..<layers {
            bl.append(Layer(ln1g: try f32("\(i).ln1.g", d), ln1b: try f32("\(i).ln1.b", d),
                            ln2g: try f32("\(i).ln2.g", d), ln2b: try f32("\(i).ln2.b", d),
                            qkv: try lin("\(i).qkv", 3 * d, d), proj: try lin("\(i).proj", d, d),
                            ff1: try lin("\(i).ff1", 4 * d, d), ff2: try lin("\(i).ff2", d, 4 * d)))
        }
        blocks = bl
        lnG = try f32("ln.g", d)
        lnB = try f32("ln.b", d)
        let ncls = ((file.meta["edits"] as? [String: Any])?["ncls"] as? NSNumber)?.intValue ?? 0
        guard ncls == 0 || ncls == outChars.count + 1 else { throw TinyError.badFormat("edits heads") }
        editClasses = ncls
        let nOut = ncls > 0 ? ncls : outChars.count
        func head(_ name: String) throws -> (UnsafeMutablePointer<Float>, UnsafePointer<Float>) {
            let q = try i8(name + ".w", nOut * d), s = try f32(name + ".s", nOut)
            let w = UnsafeMutablePointer<Float>.allocate(capacity: nOut * d)
            for r in 0..<nOut { for k in 0..<d { w[r * d + k] = Float(q[r * d + k]) * s[r] } }
            owned.append(w)
            floats += nOut * d
            return (w, try f32(name + ".b", nOut))
        }
        (outW, outB) = try head("out")
        if ncls > 0 {
            let (w, b) = try head("ins")
            insW = w
            insB = b
        } else {
            insW = nil
            insB = nil
        }
        let expanding = expand || !TinyMath.accelerate
        scratch = expanding ? nil : UnsafeMutablePointer<Float>.allocate(capacity: 4 * d * d)
        ownedFloats = floats + (expanding ? 0 : 4 * d * d)
        ownedInt8 = int8
        self.owned = owned
        ownedPanels = panels
        bx = .allocate(capacity: 1); bh = .allocate(capacity: 1); bqkv = .allocate(capacity: 1)
        batt = .allocate(capacity: 1); bf = .allocate(capacity: 1); bs = .allocate(capacity: 1)
        bk = .allocate(capacity: 1); bv = .allocate(capacity: 1)
        guard d % heads == 0, (d / heads) % 16 == 0 else { throw TinyError.badFormat("head width") }
    }

    deinit {
        for p in owned { p.deallocate() }
        for p in ownedPanels { p.deallocate() }
        scratch?.deallocate()
        for p in [bx, bh, bqkv, batt, bf, bs, bk, bv] { p.deallocate() }
    }

    /// bytes of the expanded or repacked weights and the scratch buffers this object holds
    var residentBytes: Int {
        4 * ownedFloats + ownedInt8 + 4 * cap * (12 * d + heads * cap)
    }

    private func reserve(_ L: Int) {
        let Lp = (L + 15) / 16 * 16
        guard Lp > cap else { return }
        for p in [bx, bh, bqkv, batt, bf, bs, bk, bv] { p.deallocate() }
        let dh = d / heads
        bx = .allocate(capacity: Lp * d)
        bh = .allocate(capacity: Lp * d)
        bqkv = .allocate(capacity: Lp * 3 * d)
        batt = .allocate(capacity: Lp * d)
        bf = .allocate(capacity: Lp * 4 * d)
        // one set per head: the heads may run in parallel
        bs = .allocate(capacity: heads * Lp * Lp)
        bk = .allocate(capacity: heads * Lp * dh)
        bv = .allocate(capacity: heads * Lp * dh)
        cap = Lp
    }

    private func layerNorm(_ x: UnsafePointer<Float>, _ y: UnsafeMutablePointer<Float>, _ L: Int,
                           _ g: UnsafePointer<Float>, _ b: UnsafePointer<Float>) {
        let d = self.d
        for i in 0..<L {
            let xr = x + i * d, yr = y + i * d
            var mean: Float = 0
            for k in 0..<d { mean += xr[k] }
            mean /= Float(d)
            var v: Float = 0
            for k in 0..<d { let t = xr[k] - mean; v += t * t }
            v /= Float(d)
            let inv = 1 / (v + 1e-5).squareRoot()
            for k in 0..<d { yr[k] = (xr[k] - mean) * inv * g[k] + b[k] }
        }
    }

    /// log-probabilities of the readings at positions from..<to of the window ids (8 per position, -1e4 unused);
    /// `edits` (a model with the edits heads): then, for the same positions, the log-softmax of out over all its
    /// classes (editClasses per position) and that of ins (as many)
    func forward(_ ids: ArraySlice<UInt8>, from: Int, to: Int, edits: Bool = false) -> [Float] {
        precondition(!edits || editClasses > 0)
        let L = ids.count
        precondition(L > 0 && L <= maxLen && from >= 0 && to <= L)
        reserve(L)
        let d = self.d, H = heads, dh = d / heads
        let Lp = (L + 15) / 16 * 16
        let x = bx, h = bh, qkv = bqkv, att = batt, f = bf
        let i0 = ids.startIndex
        for i in 0..<L {
            let id = Int(ids[i0 + i])
            let eq = embQ + id * d, es = embS[id], pq = posQ + i * d, ps = posS[i]
            for k in 0..<d { x[i * d + k] = Float(eq[k]) * es + Float(pq[k]) * ps }
        }
        let scale = 1 / Float(dh).squareRoot()
        for (n, blk) in blocks.enumerated() {
            layerNorm(x, h, L, blk.ln1g, blk.ln1b)
            TinyMath.linear(h, ldx: d, M: L, blk.qkv, qkv, ldy: 3 * d, threads: threads, scratch: scratch)
            // the last layer only for the rows read out (keys and values of every row still count)
            let r0 = n == layers - 1 ? from : 0, R = n == layers - 1 ? to - from : L
            let head = { (hd: Int) in
                self.attention(qkv, L: L, Lp: Lp, head: hd, dh: dh, scale: scale, out: att, r0: r0, rows: R)
            }
            if !TinyMath.accelerate && threads > 1 && L >= 16 {
                DispatchQueue.concurrentPerform(iterations: H, execute: head)
            } else {
                for hd in 0..<H { head(hd) }
            }
            let xr = x + r0 * d, hr = h + r0 * d
            TinyMath.linear(att + r0 * d, ldx: d, M: R, blk.proj, hr, ldy: d, threads: threads, scratch: scratch)
            for i in 0..<(R * d) { xr[i] += hr[i] }
            layerNorm(xr, hr, R, blk.ln2g, blk.ln2b)
            TinyMath.linear(hr, ldx: d, M: R, blk.ff1, f, ldy: 4 * d, threads: threads, scratch: scratch)
            let n16 = R * 4 * d / 16
            let fr = UnsafeMutableRawPointer(f)
            let half = SIMD16<Float>(repeating: 0.5), one = SIMD16<Float>(repeating: 1),
                r2 = SIMD16<Float>(repeating: 0.7071067811865476)
            for i in 0..<n16 {
                let v = fr.load(fromByteOffset: i * 64, as: SIMD16<Float>.self)
                fr.storeBytes(of: half * v * (one + TinyMath.erf16(v * r2)), toByteOffset: i * 64, as: SIMD16<Float>.self)
            }
            TinyMath.linear(f, ldx: 4 * d, M: R, blk.ff2, hr, ldy: d, threads: threads, scratch: scratch)
            for i in 0..<(R * d) { xr[i] += hr[i] }
        }
        let R = to - from, C = editClasses
        var out = [Float](repeating: -1e4, count: R * (edits ? 8 + 2 * C : 8))
        var lg = [Float](repeating: 0, count: 8)
        var full = [Float](repeating: 0, count: edits ? C : 0)
        /// log-softmax of all the rows of head (w, b) for the normed row h, into out[at...]
        func softmax(_ w: UnsafePointer<Float>, _ b: UnsafePointer<Float>, _ at: Int) {
            var mx = -Float.infinity
            for o in 0..<C {
                let wo = w + o * d
                var acc: Float = 0
                for k in 0..<d { acc += h[k] * wo[k] }
                full[o] = acc + b[o]
                mx = max(mx, full[o])
            }
            var sum: Float = 0
            for o in 0..<C { sum += exp(full[o] - mx) }
            let lse = log(sum) + mx
            for o in 0..<C { out[at + o] = full[o] - lse }
        }
        for i in from..<to {
            let rs = reads[Int(ids[i0 + i])]
            if rs.isEmpty && !edits { continue }
            layerNorm(x + i * d, h, 1, lnG, lnB)
            if edits {
                softmax(outW, outB, R * 8 + (i - from) * C)
                softmax(insW!, insB!, R * (8 + C) + (i - from) * C)
            }
            if rs.isEmpty { continue }
            var mx = -Float.infinity
            for (r, o) in rs.enumerated() {
                let w = outW + o * d
                var acc: Float = 0
                for k in 0..<d { acc += h[k] * w[k] }
                lg[r] = acc + outB[o]
                mx = max(mx, lg[r])
            }
            var sum: Float = 0
            for r in 0..<rs.count { sum += exp(lg[r] - mx) }
            let lse = log(sum) + mx
            for r in 0..<rs.count { out[(i - from) * 8 + r] = lg[r] - lse }
        }
        return out
    }

    /// one head's attention for the query rows r0..<r0+rows, into out[row][head * dh ..] (the head's own scratch)
    private func attention(_ qkv: UnsafeMutablePointer<Float>, L: Int, Lp: Int, head: Int, dh: Int, scale: Float,
                           out: UnsafeMutablePointer<Float>, r0: Int, rows: Int) {
        let d = self.d, ld = 3 * d
        let s = bs + head * Lp * Lp
        let q = qkv + r0 * ld + head * dh, k = qkv + d + head * dh, v = qkv + 2 * d + head * dh
        let o = out + r0 * d + head * dh
        #if canImport(Accelerate) && !TINY_NO_ACCELERATE
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(rows), Int32(L), Int32(dh), scale, q, Int32(ld),
                    k, Int32(ld), 0, s, Int32(Lp))
        softmaxRows(s, rows: rows, L: L, Lp: Lp)
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, Int32(rows), Int32(dh), Int32(L), 1, s, Int32(Lp),
                    v, Int32(ld), 0, o, Int32(d))
        #else
        // K^T as panels [Lp/W][dh][W], V as panels [dh/W][Lp][W], padding zero
        let kt = bk + head * Lp * dh, vp = bv + head * Lp * dh, W = TinyMath.W
        for j in 0..<Lp {
            let p = j / W, jj = j % W
            for c in 0..<dh {
                kt[p * dh * W + c * W + jj] = j < L ? k[j * ld + c] * scale : 0
                vp[(c / W) * Lp * W + j * W + c % W] = j < L ? v[j * ld + c] : 0
            }
        }
        TinyMath.packed(q, ldx: ld, M: rows, K: dh, panels: kt, N: Lp, s, ldy: Lp, bias: nil, threads: 1)
        softmaxRows(s, rows: rows, L: L, Lp: Lp)
        TinyMath.packed(s, ldx: Lp, M: rows, K: Lp, panels: vp, N: dh, o, ldy: d, bias: nil, threads: 1)
        #endif
    }

    /// softmax over the first L columns of each row; the padding columns become 0
    private func softmaxRows(_ s: UnsafeMutablePointer<Float>, rows: Int, L: Int, Lp: Int) {
        for i in 0..<rows {
            let r = s + i * Lp
            var mx = -Float.infinity
            for j in 0..<L { mx = max(mx, r[j]) }
            var sum: Float = 0
            for j in 0..<L { let e = exp(r[j] - mx); r[j] = e; sum += e }
            let inv = 1 / sum
            for j in 0..<L { r[j] *= inv }
            for j in L..<Lp { r[j] = 0 }
        }
    }
}
#endif

#if TINY_KERNEL_ONLY
/// the SIMD kernels alone, as module TinyNetV3 for x86-64-v3 (build.sh)
public enum TinyKernels {}
#else
/// the SIMD kernels of TinyMath on panels of 8 columns (portable: SSE2 on x86-64, NEON on arm64)
enum TinyKernels {}
#endif

// No generic code, closures or Optional.map below: what is compiled for x86-64-v3 has to stay in TinyNetV3's own
// symbols (build.sh refuses a TinyNetV3 with weak ones, which the linker could pick for the portable code too)
extension TinyKernels {
    /// y[i][8p ..< 8p + 8] = bias + x[i] P_p for the rows i < M and the panels lo..<hi of P [N/8][K][8]
    @inline(never)
    public static func f32(_ x: UnsafePointer<Float>, _ ldx: Int, _ M: Int, _ K: Int, _ panels: UnsafePointer<Float>,
                           _ lo: Int, _ hi: Int, _ y: UnsafeMutablePointer<Float>, _ ldy: Int,
                           _ bias: UnsafePointer<Float>?) {
        var p = lo
        #if TINY_KERNEL_ONLY
        // two panels at a time: 8 independent sums in 16 AVX registers
        while p + 2 <= hi {
            let w = UnsafeRawPointer(panels + p * K * 8)
            let b0 = row(bias, p), b1 = row(bias, p + 1)
            var i = 0
            while i < M {
                let n = min(4, M - i)
                let c = sum4x16(x + i * ldx, ldx, n, K, w, w + K * 32, b0, b1)
                let yp = y + i * ldy + p * 8
                store4(yp, ldy, n, c.0, c.1, c.2, c.3)
                store4(yp + 8, ldy, n, c.4, c.5, c.6, c.7)
                i += 4
            }
            p += 2
        }
        #endif
        while p < hi {
            let w = UnsafeRawPointer(panels + p * K * 8)
            let b = row(bias, p)
            var i = 0
            while i < M {
                let n = min(4, M - i)
                let c = sum4x8(x + i * ldx, ldx, n, K, w, b)
                store4(y + i * ldy + p * 8, ldy, n, c.0, c.1, c.2, c.3)
                i += 4
            }
            p += 1
        }
    }

    /// y[i][8p ..< 8p + 8] = s_p * (x[i] Q_p) + bias_p for the rows i < M and the int8 panels lo..<hi of Q [N/8][K][8]:
    /// each panel converted to Float32 once (no scale) into tile (2 K 8 floats), then read as f32 reads its panels
    @inline(never)
    public static func i8(_ x: UnsafePointer<Float>, _ ldx: Int, _ M: Int, _ K: Int, _ q: UnsafePointer<Int8>,
                          _ lo: Int, _ hi: Int, _ y: UnsafeMutablePointer<Float>, _ ldy: Int, _ scale: UnsafePointer<Float>,
                          _ bias: UnsafePointer<Float>?, _ tile: UnsafeMutablePointer<Float>) {
        let w = UnsafeRawPointer(tile), zero = SIMD8<Float>()
        var p = lo
        #if TINY_KERNEL_ONLY
        while p + 2 <= hi {
            toFloat(q + p * K * 8, 2 * K * 8, tile)
            let s0 = row(scale, p), s1 = row(scale, p + 1), b0 = row(bias, p), b1 = row(bias, p + 1)
            var i = 0
            while i < M {
                let n = min(4, M - i)
                let c = sum4x16(x + i * ldx, ldx, n, K, w, w + K * 32, zero, zero)
                let yp = y + i * ldy + p * 8
                store4(yp, ldy, n, c.0 * s0 + b0, c.1 * s0 + b0, c.2 * s0 + b0, c.3 * s0 + b0)
                store4(yp + 8, ldy, n, c.4 * s1 + b1, c.5 * s1 + b1, c.6 * s1 + b1, c.7 * s1 + b1)
                i += 4
            }
            p += 2
        }
        #endif
        while p < hi {
            toFloat(q + p * K * 8, K * 8, tile)
            let s = row(scale, p), b = row(bias, p)
            var i = 0
            while i < M {
                let n = min(4, M - i)
                let c = sum4x8(x + i * ldx, ldx, n, K, w, zero)
                store4(y + i * ldy + p * 8, ldy, n, c.0 * s + b, c.1 * s + b, c.2 * s + b, c.3 * s + b)
                i += 4
            }
            p += 1
        }
    }

    /// f[j] = Float(q[j]) for j < n (a multiple of 8)
    @inline(__always)
    private static func toFloat(_ q: UnsafePointer<Int8>, _ n: Int, _ f: UnsafeMutablePointer<Float>) {
        let src = UnsafeRawPointer(q), dst = UnsafeMutableRawPointer(f)
        var j = 0
        while j < n {
            dst.storeBytes(of: SIMD8<Float>(src.loadUnaligned(fromByteOffset: j, as: SIMD8<Int8>.self)),
                           toByteOffset: 4 * j, as: SIMD8<Float>.self)
            j &+= 8
        }
    }

    @inline(__always)
    private static func row(_ v: UnsafePointer<Float>?, _ p: Int) -> SIMD8<Float> {
        if let v = v { return UnsafeRawPointer(v + p * 8).loadUnaligned(as: SIMD8<Float>.self) }
        return SIMD8<Float>()
    }

    /// c + x[r] P for the n <= 4 rows from x0 (the missing rows read row 0) and one panel w [K][8]
    @inline(__always)
    private static func sum4x8(_ x0: UnsafePointer<Float>, _ ldx: Int, _ n: Int, _ K: Int, _ w: UnsafeRawPointer,
                               _ c: SIMD8<Float>) -> (SIMD8<Float>, SIMD8<Float>, SIMD8<Float>, SIMD8<Float>) {
        let x1 = n > 1 ? x0 + ldx : x0
        let x2 = n > 2 ? x0 + 2 * ldx : x0
        let x3 = n > 3 ? x0 + 3 * ldx : x0
        var c0 = c, c1 = c, c2 = c, c3 = c
        var wp = w
        var k = 0
        while k < K {
            let wv = wp.load(as: SIMD8<Float>.self)
            #if TINY_KERNEL_ONLY
            // x86-64-v3: one rounding per step (FMA), so not bit-identical to the portable kernels
            c0.addProduct(x0[k], wv)
            c1.addProduct(x1[k], wv)
            c2.addProduct(x2[k], wv)
            c3.addProduct(x3[k], wv)
            #else
            c0 += x0[k] * wv
            c1 += x1[k] * wv
            c2 += x2[k] * wv
            c3 += x3[k] * wv
            #endif
            k &+= 1
            wp += 32
        }
        return (c0, c1, c2, c3)
    }

    /// sum4x8 over two panels at once, each sum in the same order
    @inline(__always)
    private static func sum4x16(_ x0: UnsafePointer<Float>, _ ldx: Int, _ n: Int, _ K: Int, _ wa: UnsafeRawPointer,
                                _ wb: UnsafeRawPointer, _ ca: SIMD8<Float>, _ cb: SIMD8<Float>)
        -> (SIMD8<Float>, SIMD8<Float>, SIMD8<Float>, SIMD8<Float>, SIMD8<Float>, SIMD8<Float>, SIMD8<Float>, SIMD8<Float>) {
        let x1 = n > 1 ? x0 + ldx : x0
        let x2 = n > 2 ? x0 + 2 * ldx : x0
        let x3 = n > 3 ? x0 + 3 * ldx : x0
        var c0 = ca, c1 = ca, c2 = ca, c3 = ca, d0 = cb, d1 = cb, d2 = cb, d3 = cb
        var k = 0
        while k < K {
            let a = wa.load(fromByteOffset: k &* 32, as: SIMD8<Float>.self)
            let b = wb.load(fromByteOffset: k &* 32, as: SIMD8<Float>.self)
            let v0 = x0[k], v1 = x1[k], v2 = x2[k], v3 = x3[k]
            #if TINY_KERNEL_ONLY
            c0.addProduct(v0, a); d0.addProduct(v0, b)
            c1.addProduct(v1, a); d1.addProduct(v1, b)
            c2.addProduct(v2, a); d2.addProduct(v2, b)
            c3.addProduct(v3, a); d3.addProduct(v3, b)
            #else
            c0 += v0 * a; d0 += v0 * b
            c1 += v1 * a; d1 += v1 * b
            c2 += v2 * a; d2 += v2 * b
            c3 += v3 * a; d3 += v3 * b
            #endif
            k &+= 1
        }
        return (c0, c1, c2, c3, d0, d1, d2, d3)
    }

    @inline(__always)
    private static func store4(_ y: UnsafeMutablePointer<Float>, _ ldy: Int, _ n: Int, _ c0: SIMD8<Float>,
                               _ c1: SIMD8<Float>, _ c2: SIMD8<Float>, _ c3: SIMD8<Float>) {
        let yp = UnsafeMutableRawPointer(y)
        yp.storeBytes(of: c0, as: SIMD8<Float>.self)
        if n > 1 { (yp + 4 * ldy).storeBytes(of: c1, as: SIMD8<Float>.self) }
        if n > 2 { (yp + 8 * ldy).storeBytes(of: c2, as: SIMD8<Float>.self) }
        if n > 3 { (yp + 12 * ldy).storeBytes(of: c3, as: SIMD8<Float>.self) }
    }
}
