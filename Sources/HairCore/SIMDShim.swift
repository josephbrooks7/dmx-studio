// simd's vector functions on Linux (Apple platforms use the simd module itself).
#if !canImport(simd)
@inline(__always) func simd_dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { (a * b).sum() }
@inline(__always) func simd_length_squared(_ a: SIMD3<Float>) -> Float { (a * a).sum() }
@inline(__always) func simd_length(_ a: SIMD3<Float>) -> Float { simd_length_squared(a).squareRoot() }
@inline(__always) func simd_normalize(_ a: SIMD3<Float>) -> SIMD3<Float> { a / simd_length(a) }
@inline(__always) func simd_cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
#endif
