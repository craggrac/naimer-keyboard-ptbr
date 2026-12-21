// A stand-in for Apple's Accelerate on Linux, only for tests: cblas_sgemm with the Swift signature of the iOS SDK
// (row-major, naive loops). Built by `tiny/build.sh stub`, it makes canImport(Accelerate) true so the Accelerate
// branch of TinyNet.swift (weight layout, transposes, leading dimensions) runs through the parity tests here.

public struct CBLAS_ORDER: Equatable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
}

public struct CBLAS_TRANSPOSE: Equatable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
}

public let CblasRowMajor = CBLAS_ORDER(rawValue: 101)
public let CblasColMajor = CBLAS_ORDER(rawValue: 102)
public let CblasNoTrans = CBLAS_TRANSPOSE(rawValue: 111)
public let CblasTrans = CBLAS_TRANSPOSE(rawValue: 112)

public func cblas_sgemm(_ __Order: CBLAS_ORDER, _ __TransA: CBLAS_TRANSPOSE, _ __TransB: CBLAS_TRANSPOSE,
                        _ __M: Int32, _ __N: Int32, _ __K: Int32, _ __alpha: Float, _ __A: UnsafePointer<Float>!,
                        _ __lda: Int32, _ __B: UnsafePointer<Float>!, _ __ldb: Int32, _ __beta: Float,
                        _ __C: UnsafeMutablePointer<Float>!, _ __ldc: Int32) {
    precondition(__Order == CblasRowMajor)
    let M = Int(__M), N = Int(__N), K = Int(__K), lda = Int(__lda), ldb = Int(__ldb), ldc = Int(__ldc)
    let ta = __TransA == CblasTrans, tb = __TransB == CblasTrans
    for i in 0..<M {
        for j in 0..<N {
            var s: Float = 0
            for k in 0..<K {
                let a = ta ? __A[k * lda + i] : __A[i * lda + k]
                let b = tb ? __B[j * ldb + k] : __B[k * ldb + j]
                s += a * b
            }
            __C[i * ldc + j] = __alpha * s + (__beta == 0 ? 0 : __beta * __C[i * ldc + j])
        }
    }
}
