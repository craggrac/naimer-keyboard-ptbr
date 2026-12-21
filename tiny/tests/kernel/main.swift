// kerneltests: the SIMD kernels of TinyNet.swift alone, on random data (no model). Built by tiny/build.sh.
//   tiny/build/kerneltests
// 1. which kernels run (TinyMath.simd) agrees with what glibc's loader says of x86-64-v3 (ld.so --help, in the same
//    environment: GLIBC_TUNABLES=glibc.cpu.hwcaps=-AVX2 must give the portable ones), and TINY_SIMD=portable forces them;
// 2. each kernel (f32 panels, int8 panels with row scales) against a Double reference over shapes with leftover rows,
//    odd panel ranges and no bias, writing only its own block of y; the x86-64-v3 ones are called only when TinyMath.v3
//    (never on a CPU without them);
// 3. TinyMath.packed and TinyMath.packedI8 (on TinyMath.pack's panels) split over threads give what one thread gives.
import Foundation
#if TINY_X86_64_V3
import TinyNetV3
#endif

var fails = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    if !ok { fails += 1; print("FAIL", what()) }
}

// 1. the choice
#if TINY_X86_64_V3
let built = true
#else
let built = false
#endif
let env = ProcessInfo.processInfo.environment
func loaderSays() -> Bool? {
    let ld = "/lib64/ld-linux-x86-64.so.2"
    guard FileManager.default.isExecutableFile(atPath: ld) else { return nil }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: ld)
    p.arguments = ["--help"]
    let pipe = Pipe()
    p.standardOutput = pipe
    guard (try? p.run()) != nil else { return nil }
    let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    p.waitUntilExit()
    guard out.contains("x86-64-v3") else { return nil }
    return out.contains("x86-64-v3 (supported")
}
let loader = loaderSays()
print("kernels: \(TinyMath.simd) (x86-64-v3 kernels built in: \(built), loader: \(loader.map { $0 ? "x86-64-v3 supported" : "no x86-64-v3" } ?? "unknown"))")
if env["TINY_SIMD"] == "portable" || !built {
    check(TinyMath.simd == "portable", "portable kernels expected")
} else if let l = loader {
    check(TinyMath.v3 == l, "kernels \(TinyMath.simd), the loader says x86-64-v3 \(l ? "supported" : "not supported")")
}

// 2. the kernels against a reference
var rng = SystemRandomNumberGenerator()
func rand(_ n: Int, _ lo: Float = -1, _ hi: Float = 1) -> [Float] { (0..<n).map { _ in Float.random(in: lo...hi, using: &rng) } }
let sentinel: Float = 12345

typealias F32Kernel = (UnsafePointer<Float>, Int, Int, Int, UnsafePointer<Float>, Int, Int, UnsafeMutablePointer<Float>,
                       Int, UnsafePointer<Float>?) -> Void
var f32Kernels: [(String, F32Kernel)] = [("portable", TinyKernels.f32)]
#if TINY_X86_64_V3
if TinyMath.v3 { f32Kernels.append(("x86-64-v3", TinyNetV3.TinyKernels.f32)) }
#endif

var cases = 0
for (name, kernel) in f32Kernels {
    for M in [1, 2, 3, 4, 5, 7, 9, 17] {
        for K in [1, 16, 37, 256] {
            for np in [1, 2, 3, 6] {
                for (lo, hi) in [(0, np), (1, np), (0, np - 1), (np / 2, np)] where lo < hi {
                    for withBias in [false, true] {
                        let ldx = K + 3, N = np * 8, ldy = N + 5
                        let x = rand(M * ldx), panels = rand(np * K * 8), bias = rand(N)
                        var y = [Float](repeating: sentinel, count: M * ldy)
                        x.withUnsafeBufferPointer { xp in
                            panels.withUnsafeBufferPointer { pp in
                                bias.withUnsafeBufferPointer { bp in
                                    y.withUnsafeMutableBufferPointer { yp in
                                        kernel(xp.baseAddress!, ldx, M, K, pp.baseAddress!, lo, hi, yp.baseAddress!, ldy,
                                               withBias ? bp.baseAddress! : nil)
                                    }
                                }
                            }
                        }
                        var worst: Double = 0, touched = false
                        for i in 0..<M {
                            for n in 0..<ldy {
                                let got = y[i * ldy + n]
                                guard n >= lo * 8 && n < hi * 8 else { touched = touched || got != sentinel; continue }
                                let p = n / 8, j = n % 8
                                var s = withBias ? Double(bias[n]) : 0, mag = abs(s)
                                for k in 0..<K {
                                    let t = Double(x[i * ldx + k]) * Double(panels[p * K * 8 + k * 8 + j])
                                    s += t
                                    mag += abs(t)
                                }
                                worst = max(worst, abs(Double(got) - s) / max(mag, 1))
                            }
                        }
                        cases += 1
                        check(!touched, "\(name) f32 M\(M) K\(K) panels \(lo)..<\(hi) of \(np): wrote outside its block")
                        check(worst < 1e-6, "\(name) f32 M\(M) K\(K) panels \(lo)..<\(hi) of \(np): error \(worst)")
                    }
                }
            }
        }
    }
}

typealias I8Kernel = (UnsafePointer<Float>, Int, Int, Int, UnsafePointer<Int8>, Int, Int, UnsafeMutablePointer<Float>,
                      Int, UnsafePointer<Float>, UnsafePointer<Float>?, UnsafeMutablePointer<Float>) -> Void
var i8Kernels: [(String, I8Kernel)] = [("portable", TinyKernels.i8)]
#if TINY_X86_64_V3
if TinyMath.v3 { i8Kernels.append(("x86-64-v3", TinyNetV3.TinyKernels.i8)) }
#endif
func randQ(_ n: Int) -> [Int8] { (0..<n).map { _ in Int8.random(in: -127...127, using: &rng) } }

for (name, kernel) in i8Kernels {
    for M in [1, 3, 4, 5, 9, 17] {
        for K in [1, 16, 37, 256] {
            for np in [1, 2, 3, 6] {
                for (lo, hi) in [(0, np), (1, np), (0, np - 1), (np / 2, np)] where lo < hi {
                    for withBias in [false, true] {
                        let ldx = K + 3, N = np * 8, ldy = N + 5
                        let x = rand(M * ldx), q = randQ(np * K * 8), scale = rand(N, 0.001, 0.02), bias = rand(N)
                        var y = [Float](repeating: sentinel, count: M * ldy)
                        var tile = [Float](repeating: .nan, count: 2 * K * 8)
                        kernel(x, ldx, M, K, q, lo, hi, &y, ldy, scale, withBias ? bias : nil, &tile)
                        var worst: Double = 0, touched = false
                        for i in 0..<M {
                            for n in 0..<ldy {
                                let got = y[i * ldy + n]
                                guard n >= lo * 8 && n < hi * 8 else { touched = touched || got != sentinel; continue }
                                let p = n / 8, j = n % 8, s = Double(scale[n])
                                var sum: Double = 0, mag: Double = withBias ? abs(Double(bias[n])) : 0
                                for k in 0..<K {
                                    let t = Double(x[i * ldx + k]) * Double(q[p * K * 8 + k * 8 + j])
                                    sum += t
                                    mag += abs(t) * s
                                }
                                let want = s * sum + (withBias ? Double(bias[n]) : 0)
                                worst = max(worst, abs(Double(got) - want) / max(mag, 1))
                            }
                        }
                        cases += 1
                        check(!touched, "\(name) i8 M\(M) K\(K) panels \(lo)..<\(hi) of \(np): wrote outside its block")
                        check(worst < 1e-6, "\(name) i8 M\(M) K\(K) panels \(lo)..<\(hi) of \(np): error \(worst)")
                    }
                }
            }
        }
    }
}

// x86-64-v3 against portable on the same data, the difference relative to the sum of |terms| (FMA rounds differently,
// and the sums cancel)
#if TINY_X86_64_V3
if TinyMath.v3 {
    var worst: Float = 0
    for M in [1, 5, 16, 64] {
        let K = 1024, np = 32, N = np * 8
        let x = rand(M * K), panels = rand(np * K * 8), bias = rand(N)
        var a = [Float](repeating: 0, count: M * N), b = a
        TinyKernels.f32(x, K, M, K, panels, 0, np, &a, N, bias)
        TinyNetV3.TinyKernels.f32(x, K, M, K, panels, 0, np, &b, N, bias)
        for i in 0..<M {
            for n in 0..<N {
                let p = n / 8, j = n % 8
                var mag = abs(bias[n])
                for k in 0..<K { mag += abs(x[i * K + k] * panels[p * K * 8 + k * 8 + j]) }
                worst = max(worst, abs(a[i * N + n] - b[i * N + n]) / max(1, mag))
            }
        }
    }
    print("x86-64-v3 vs portable f32: max difference \(worst) of the sum of |terms|")
    check(worst < 1e-6, "x86-64-v3 vs portable f32: \(worst)")
    worst = 0
    for M in [1, 5, 16, 64] {
        let K = 1024, np = 33, N = np * 8
        let x = rand(M * K), q = randQ(np * K * 8), scale = rand(N, 0.001, 0.02), bias = rand(N)
        var a = [Float](repeating: 0, count: M * N), b = a, tile = [Float](repeating: 0, count: 2 * K * 8)
        TinyKernels.i8(x, K, M, K, q, 0, np, &a, N, scale, bias, &tile)
        TinyNetV3.TinyKernels.i8(x, K, M, K, q, 0, np, &b, N, scale, bias, &tile)
        for i in 0..<M {
            for n in 0..<N {
                let p = n / 8, j = n % 8
                var mag = abs(bias[n])
                for k in 0..<K { mag += abs(x[i * K + k] * Float(q[p * K * 8 + k * 8 + j])) * scale[n] }
                worst = max(worst, abs(a[i * N + n] - b[i * N + n]) / max(1, mag))
            }
        }
    }
    print("x86-64-v3 vs portable i8: max difference \(worst) of the sum of |terms|")
    check(worst < 1e-6, "x86-64-v3 vs portable i8: \(worst)")
}
#endif

// 3. threads
do {
    let M = 64, K = 256, N = 768
    let x = rand(M * K), panels = rand(N * K), bias = rand(N)
    var one = [Float](repeating: 0, count: M * N), four = one
    TinyMath.packed(x, ldx: K, M: M, K: K, panels: panels, N: N, &one, ldy: N, bias: bias, threads: 1)
    TinyMath.packed(x, ldx: K, M: M, K: K, panels: panels, N: N, &four, ldy: N, bias: bias, threads: 4)
    check(one == four, "packed: 4 threads differ from 1")
    for t in [3, 5, 7] {
        var y = [Float](repeating: 0, count: M * 40)
        var r = [Float](repeating: 0, count: M * 40)
        TinyMath.packed(x, ldx: K, M: M, K: K, panels: panels, N: 40, &r, ldy: 40, bias: bias, threads: 1)
        TinyMath.packed(x, ldx: K, M: M, K: K, panels: panels, N: 40, &y, ldy: 40, bias: bias, threads: t)
        check(y == r, "packed N 40 (5 panels): \(t) threads differ from 1")
    }
}
do {
    // the int8 products as TinyNet makes them: 5 panels (one left over for the x86-64-v3 kernel) and 96
    for N in [40, 768] {
        let M = 64, K = 256
        let x = rand(M * K), q = randQ(N * K), scale = rand(N, 0.001, 0.02), bias = rand(N)
        let p = UnsafeMutablePointer<Int8>.allocate(capacity: N * K)
        defer { p.deallocate() }
        q.withUnsafeBufferPointer { qp in
            scale.withUnsafeBufferPointer { sp in
                bias.withUnsafeBufferPointer { bp in
                    var l = TinyLinear(K: K, N: N, q: qp.baseAddress!, s: sp.baseAddress!, w: nil, b: bp.baseAddress!)
                    TinyMath.pack(l, into: p)
                    l.p = p
                    var r = [Float](repeating: 0, count: M * N)
                    TinyMath.packedI8(x, ldx: K, M: M, l, &r, ldy: N, threads: 1)
                    var worst: Float = 0
                    for i in 0..<M {
                        for n in 0..<N {
                            var s: Float = 0
                            for k in 0..<K { s += x[i * K + k] * Float(q[n * K + k]) }
                            worst = max(worst, abs(r[i * N + n] - (scale[n] * s + bias[n])) / max(1, abs(r[i * N + n])))
                        }
                    }
                    check(worst < 1e-4, "packedI8 N \(N): \(worst) from x [M][K] times q [N][K] (pack)")
                    for t in [2, 3, 4, 5, 7] {
                        var y = [Float](repeating: 0, count: M * N)
                        TinyMath.packedI8(x, ldx: K, M: M, l, &y, ldy: N, threads: t)
                        check(y == r, "packedI8 N \(N): \(t) threads differ from 1")
                    }
                }
            }
        }
    }
}

print(fails == 0 ? "kerneltests: all passed (\(cases) kernel cases, \(TinyMath.simd))" : "kerneltests: \(fails) failed")
exit(fails == 0 ? 0 : 1)
