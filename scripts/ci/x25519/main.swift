// Standalone optimized counterpart of NaClBoxTests.x25519Iterated (RFC 7748 §5.2).
// Compile with Curve25519.swift so the measurement excludes unrelated package targets.
import Foundation

func hex(_ bytes: [UInt8]) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

for sample in 1...3 {
    var k = Curve25519.basePoint
    var u = k
    let start = ContinuousClock.now
    for iteration in 1...1000 {
        (k, u) = (Curve25519.scalarMult(k, u), k)
        if iteration == 1 {
            precondition(hex(k) == "422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079")
        }
    }
    precondition(hex(k) == "684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51")
    print("- X25519 (-O), 1,000 iterations, sample \(sample) in \(start.duration(to: .now))")
}
