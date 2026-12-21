// The column encoder of naimer.bin: a pre-LN transformer over the typed positions (research/tiny/net.py), int8 weights
// with one scale per output row, computed in Float32. Matrix products go to Accelerate on Apple platforms and to a
// packed SIMD kernel elsewhere (or with TINY_NO_ACCELERATE), split over a few threads when they are large.
// The weights are expanded to Float32 once (fast, 4 bytes per weight in memory) or, with expand false, left int8 in
// the mapped file and expanded per matrix product into one scratch buffer (for the iPhone's memory limit).

import Foundation
import Dispatch
#if canImport(Accelerate) && !TINY_NO_ACCELERATE
import Accelerate
#endif

/// y = x W^T + b for a torch Linear: q int8 [N][K] (in the mapped file) times one scale per row n; w the Float32
/// weights in the backend's layout (Accelerate: [N][K]; the SIMD kernel: panels [N/8][K][8]), nil when not expanded
struct TinyLinear {
    let K: Int
    let N: Int
    let q: UnsafePointer<Int8>
    let s: UnsafePointer<Float>
    let w: UnsafeMutablePointer<Float>?
    let b: UnsafePointer<Float>?
}

enum TinyMath {
    #if canImport(Accelerate) && !TINY_NO_ACCELERATE
    static let accelerate = true
    #else
    static let accelerate = false
    #endif

    /// width of the weight panels of the SIMD kernel (8 floats: one AVX or two SSE / NEON registers)
    static let W = 8

    /// the Float32 weights of l in the backend's layout, written to w (N * K floats)
    static func expand(_ l: TinyLinear, into w: UnsafeMutablePointer<Float>) {
        let N = l.N, K = l.K
        if accelerate {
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
        } else {
            precondition(N % W == 0)
            for n in 0..<N {
                let s = l.s[n], p = n / W, j = n % W, src = l.q + n * K, dst = w + p * K * W + j
                for k in 0..<K { dst[k * W] = Float(src[k]) * s }
            }
        }
    }

    /// y[M][N] = x[M][K] W^T + b; scratch (N * K floats) holds the weights when l is not expanded
    static func linear(_ x: UnsafePointer<Float>, ldx: Int, M: Int, _ l: TinyLinear, _ y: UnsafeMutablePointer<Float>,
                       ldy: Int, threads: Int, scratch: UnsafeMutablePointer<Float>?) {
        let w: UnsafeMutablePointer<Float>
        if let e = l.w {
            w = e
        } else {
            w = scratch!
            expand(l, into: w)
        }
        #if canImport(Accelerate) && !TINY_NO_ACCELERATE
        if let b = l.b {
            for i in 0..<M { (y + i * ldy).initialize(from: b, count: l.N) }
        }
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(M), Int32(l.N), Int32(l.K), 1, x, Int32(ldx),
                    w, Int32(l.K), l.b == nil ? 0 : 1, y, Int32(ldy))
        #else
        packed(x, ldx: ldx, M: M, K: l.K, panels: UnsafePointer(w), N: l.N, y, ldy: ldy, bias: l.b, threads: threads)
        #endif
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
        let per = (np + nt - 1) / nt
        DispatchQueue.concurrentPerform(iterations: nt) { t in
            let lo = t * per, hi = min(np, lo + per)
            if lo < hi { panelRange(x, ldx, M, K, panels, lo, hi, y, ldy, bias) }
        }
    }

    @inline(__always)
    private static func panelRange(_ x: UnsafePointer<Float>, _ ldx: Int, _ M: Int, _ K: Int, _ panels: UnsafePointer<Float>,
                                   _ lo: Int, _ hi: Int, _ y: UnsafeMutablePointer<Float>, _ ldy: Int,
                                   _ bias: UnsafePointer<Float>?) {
        for p in lo..<hi {
            let wp0 = UnsafeRawPointer(panels + p * K * W)
            let b8 = bias.map { UnsafeRawPointer($0 + p * W).loadUnaligned(as: SIMD8<Float>.self) } ?? SIMD8<Float>()
            var i = 0
            while i < M {
                let rows = min(4, M - i)
                let x0 = x + i * ldx
                let x1 = rows > 1 ? x0 + ldx : x0
                let x2 = rows > 2 ? x0 + 2 * ldx : x0
                let x3 = rows > 3 ? x0 + 3 * ldx : x0
                var c0 = b8, c1 = b8, c2 = b8, c3 = b8
                var wp = wp0
                var k = 0
                while k < K {
                    let wv = wp.load(as: SIMD8<Float>.self)
                    c0 += x0[k] * wv
                    c1 += x1[k] * wv
                    c2 += x2[k] * wv
                    c3 += x3[k] * wv
                    k &+= 1
                    wp += 32
                }
                let yp = UnsafeMutableRawPointer(y + i * ldy + p * W)
                yp.storeBytes(of: c0, as: SIMD8<Float>.self)
                if rows > 1 { (yp + 4 * ldy).storeBytes(of: c1, as: SIMD8<Float>.self) }
                if rows > 2 { (yp + 8 * ldy).storeBytes(of: c2, as: SIMD8<Float>.self) }
                if rows > 3 { (yp + 12 * ldy).storeBytes(of: c3, as: SIMD8<Float>.self) }
                i += 4
            }
        }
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
    private var owned: [UnsafeMutablePointer<Float>] = []
    /// the weights of one matrix product when they are not expanded
    private let scratch: UnsafeMutablePointer<Float>?
    private let ownedFloats: Int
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
        var floats = 0
        func lin(_ name: String, _ N: Int, _ K: Int) throws -> TinyLinear {
            var l = TinyLinear(K: K, N: N, q: try i8(name + ".w", N * K), s: try f32(name + ".s", N), w: nil,
                               b: try f32(name + ".b", N))
            if expand {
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
        let nOut = outChars.count
        let oq = try i8("out.w", nOut * d), os = try f32("out.s", nOut)
        outW = UnsafeMutablePointer<Float>.allocate(capacity: nOut * d)
        for r in 0..<nOut { for k in 0..<d { outW[r * d + k] = Float(oq[r * d + k]) * os[r] } }
        outB = try f32("out.b", nOut)
        owned.append(outW)
        floats += nOut * d
        scratch = expand ? nil : UnsafeMutablePointer<Float>.allocate(capacity: 4 * d * d)
        ownedFloats = floats + (expand ? 0 : 4 * d * d)
        self.owned = owned
        bx = .allocate(capacity: 1); bh = .allocate(capacity: 1); bqkv = .allocate(capacity: 1)
        batt = .allocate(capacity: 1); bf = .allocate(capacity: 1); bs = .allocate(capacity: 1)
        bk = .allocate(capacity: 1); bv = .allocate(capacity: 1)
        guard d % heads == 0, (d / heads) % 16 == 0 else { throw TinyError.badFormat("head width") }
    }

    deinit {
        for p in owned { p.deallocate() }
        scratch?.deallocate()
        for p in [bx, bh, bqkv, batt, bf, bs, bk, bv] { p.deallocate() }
    }

    /// bytes of the expanded weights and the scratch buffers this object holds
    var residentBytes: Int {
        4 * ownedFloats + 4 * cap * (12 * d + heads * cap)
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

    /// log-probabilities of the readings at positions from..<to of the window ids (8 per position, -1e4 unused)
    func forward(_ ids: ArraySlice<UInt8>, from: Int, to: Int) -> [Float] {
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
        var out = [Float](repeating: -1e4, count: (to - from) * 8)
        var lg = [Float](repeating: 0, count: 8)
        for i in from..<to {
            let rs = reads[Int(ids[i0 + i])]
            if rs.isEmpty { continue }
            layerNorm(x + i * d, h, 1, lnG, lnB)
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
