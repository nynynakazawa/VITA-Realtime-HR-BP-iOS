import Foundation

/// Bit-exact reimplementation of the `StrictMath` functions used by `java.util.Random`.
///
/// WHY: `Random.nextGaussian()` calls `StrictMath.log`, which is fdlibm — *not* the platform
/// libm. Darwin's `log` differs from fdlibm by 1 ulp on a small fraction of inputs, which was
/// measured to perturb ~2.5% of the seeded initial weights. Porting fdlibm's `__ieee754_log`
/// removes that divergence entirely. `sqrt` is IEEE-754 exact, so it needs no special case.
enum JavaStrictMath {

    private static let ln2_hi = 6.93147180369123816490e-01   // 3fe62e42fee00000
    private static let ln2_lo = 1.90821492927058770002e-10   // 3dea39ef35793c76
    private static let two54  = 1.80143985094819840000e+16   // 4350000000000000

    private static let Lg1 = 6.666666666666735130e-01
    private static let Lg2 = 3.999999999940941908e-01
    private static let Lg3 = 2.857142874366239149e-01
    private static let Lg4 = 2.222219843214978396e-01
    private static let Lg5 = 1.818357216161805012e-01
    private static let Lg6 = 1.531383769920937332e-01
    private static let Lg7 = 1.479819860511658591e-01

    private static func hiBits(_ x: Double) -> Int32 {
        Int32(bitPattern: UInt32(truncatingIfNeeded: x.bitPattern >> 32))
    }

    private static func loBits(_ x: Double) -> UInt32 {
        UInt32(truncatingIfNeeded: x.bitPattern)
    }

    private static func withHiBits(_ x: Double, _ hi: Int32) -> Double {
        let lo = x.bitPattern & 0x0000_0000_FFFF_FFFF
        return Double(bitPattern: (UInt64(UInt32(bitPattern: hi)) << 32) | lo)
    }

    /// Port of fdlibm `__ieee754_log`, matching `StrictMath.log`.
    static func log(_ value: Double) -> Double {
        var x = value
        let zero = 0.0
        var hx = hiBits(x)
        let lx = loBits(x)

        var k: Int32 = 0
        if hx < 0x0010_0000 {                       // x < 2**-1022
            if ((hx & 0x7fff_ffff) | Int32(bitPattern: lx)) == 0 { return -two54 / zero }
            if hx < 0 { return (x - x) / zero }
            k -= 54
            x *= two54
            hx = hiBits(x)
        }
        if hx >= 0x7ff0_0000 { return x + x }

        k += (hx >> 20) - 1023
        hx &= 0x000f_ffff
        let i0 = (hx + 0x95f64) & 0x10_0000
        x = withHiBits(x, hx | (i0 ^ 0x3ff0_0000))  // normalize x or x/2
        k += (i0 >> 20)
        let f = x - 1.0

        if (0x000f_ffff & (2 + hx)) < 3 {           // |f| < 2**-20
            if f == zero {
                if k == 0 { return zero }
                let dk = Double(k)
                return dk * ln2_hi + dk * ln2_lo
            }
            let R = f * f * (0.5 - 0.33333333333333333 * f)
            if k == 0 { return f - R }
            let dk = Double(k)
            return dk * ln2_hi - ((R - dk * ln2_lo) - f)
        }

        let s = f / (2.0 + f)
        let dk = Double(k)
        let z = s * s
        var i = hx - 0x6147a
        let w = z * z
        let j = 0x6b851 - hx
        let t1 = w * (Lg2 + w * (Lg4 + w * Lg6))
        let t2 = z * (Lg1 + w * (Lg3 + w * (Lg5 + w * Lg7)))
        i |= j
        let R = t2 + t1

        if i > 0 {
            let hfsq = 0.5 * f * f
            if k == 0 { return f - (hfsq - s * (hfsq + R)) }
            return dk * ln2_hi - ((hfsq - (s * (hfsq + R) + dk * ln2_lo)) - f)
        } else {
            if k == 0 { return f - s * (f - R) }
            return dk * ln2_hi - ((s * (f - R) - dk * ln2_lo) - f)
        }
    }
}

/// Bit-exact reimplementation of `java.util.Random`.
///
/// Required so that the seeded He initialisation in `NeuralNetwork` produces the *same*
/// weights on iOS as the Android build does. 48-bit linear congruential generator.
public struct JavaRandom {
    private static let multiplier: Int64 = 0x5DEECE66D
    private static let addend: Int64 = 0xB
    private static let mask: Int64 = (1 << 48) - 1

    private var seed: Int64
    private var nextNextGaussian: Double = 0
    private var haveNextNextGaussian = false

    public init(seed: Int64) {
        self.seed = (seed ^ JavaRandom.multiplier) & JavaRandom.mask
    }

    /// `protected int next(int bits)`
    public mutating func next(_ bits: Int) -> Int32 {
        seed = (seed &* JavaRandom.multiplier &+ JavaRandom.addend) & JavaRandom.mask
        return Int32(truncatingIfNeeded: seed >> (48 - Int64(bits)))
    }

    /// `public int nextInt()`
    public mutating func nextInt() -> Int32 {
        next(32)
    }

    /// `public int nextInt(int bound)` — including the power-of-two fast path and the
    /// rejection loop that keeps the distribution uniform.
    public mutating func nextInt(_ bound: Int) -> Int {
        precondition(bound > 0, "bound must be positive")
        if (bound & -bound) == bound {
            return Int((Int64(bound) &* Int64(next(31))) >> 31)
        }
        var bits: Int32
        var val: Int32
        repeat {
            bits = next(31)
            val = bits % Int32(bound)
        } while bits &- val &+ Int32(bound - 1) < 0
        return Int(val)
    }

    /// `public double nextDouble()`
    public mutating func nextDouble() -> Double {
        let hi = Int64(next(26)) << 27
        let lo = Int64(next(27))
        return Double(hi &+ lo) * (1.0 / Double(Int64(1) << 53))
    }

    /// `public boolean nextBoolean()`
    public mutating func nextBoolean() -> Bool {
        next(1) != 0
    }

    /// `public synchronized double nextGaussian()` — Marsaglia polar method with the
    /// second variate cached, exactly as the JDK does.
    public mutating func nextGaussian() -> Double {
        if haveNextNextGaussian {
            haveNextNextGaussian = false
            return nextNextGaussian
        }
        var v1: Double
        var v2: Double
        var s: Double
        repeat {
            v1 = 2 * nextDouble() - 1
            v2 = 2 * nextDouble() - 1
            s = v1 * v1 + v2 * v2
        } while s >= 1 || s == 0
        let multiplier = (-2 * JavaStrictMath.log(s) / s).squareRoot()
        nextNextGaussian = v2 * multiplier
        haveNextNextGaussian = true
        return v1 * multiplier
    }
}

/// Faithful port of `NeuralNetwork.java`.
///
/// Fixed topology `inputSize → 16 → 16 → outputSize`, ReLU on both hidden layers,
/// **linear** output. Single-sample SGD in which only the taken action's output carries error.
public final class NeuralNetwork {

    // MARK: Shape

    private let inputSize: Int
    private let hiddenSize = 16
    private let outputSize: Int

    // MARK: Parameters

    private var w1: [[Double]]
    private var b1: [Double]
    private var w2: [[Double]]
    private var b2: [Double]
    private var w3: [[Double]]
    private var b3: [Double]

    // MARK: Init

    public init(inputSize: Int, outputSize: Int) {
        self.inputSize = inputSize
        self.outputSize = outputSize
        self.w1 = Array(repeating: [Double](repeating: 0, count: inputSize), count: hiddenSize)
        self.b1 = [Double](repeating: 0, count: hiddenSize)
        self.w2 = Array(repeating: [Double](repeating: 0, count: hiddenSize), count: hiddenSize)
        self.b2 = [Double](repeating: 0, count: hiddenSize)
        self.w3 = Array(repeating: [Double](repeating: 0, count: hiddenSize), count: outputSize)
        self.b3 = [Double](repeating: 0, count: outputSize)
        initWeights()
    }

    /// He/Kaiming init, seeded with 123 so both platforms start from identical weights.
    /// Biases stay at zero.
    private func initWeights() {
        var random = JavaRandom(seed: 123)
        initLayer(&random, &w1, fanIn: inputSize)
        initLayer(&random, &w2, fanIn: hiddenSize)
        initLayer(&random, &w3, fanIn: hiddenSize)
    }

    private func initLayer(_ random: inout JavaRandom, _ weights: inout [[Double]], fanIn: Int) {
        let scale = (2.0 / Double(Swift.max(1, fanIn))).squareRoot()
        for i in 0..<weights.count {
            for j in 0..<weights[i].count {
                weights[i][j] = random.nextGaussian() * scale
            }
        }
    }

    // MARK: Inference

    public func predict(state: [Int], action: Int) -> Double {
        let output = forward(toDoubleArray(state)).output
        let safeAction = Swift.max(0, Swift.min(action, outputSize - 1))
        return output[safeAction]
    }

    // MARK: Training (single-sample SGD)

    public func train(state: [Int], action: Int, target: Double, learningRate: Double) {
        let pass = forward(toDoubleArray(state))
        let safeAction = Swift.max(0, Swift.min(action, outputSize - 1))

        var deltaOut = [Double](repeating: 0, count: outputSize)
        deltaOut[safeAction] = pass.output[safeAction] - target

        var delta2 = [Double](repeating: 0, count: hiddenSize)
        for i in 0..<hiddenSize {
            var grad = 0.0
            for o in 0..<outputSize {
                grad += w3[o][i] * deltaOut[o]
            }
            delta2[i] = pass.z2[i] > 0.0 ? grad : 0.0
        }

        var delta1 = [Double](repeating: 0, count: hiddenSize)
        for i in 0..<hiddenSize {
            var grad = 0.0
            for h in 0..<hiddenSize {
                grad += w2[h][i] * delta2[h]
            }
            delta1[i] = pass.z1[i] > 0.0 ? grad : 0.0
        }

        for o in 0..<outputSize {
            for h in 0..<hiddenSize {
                w3[o][h] -= learningRate * deltaOut[o] * pass.a2[h]
            }
            b3[o] -= learningRate * deltaOut[o]
        }

        for h in 0..<hiddenSize {
            for j in 0..<hiddenSize {
                w2[h][j] -= learningRate * delta2[h] * pass.a1[j]
            }
            b2[h] -= learningRate * delta2[h]
        }

        for h in 0..<hiddenSize {
            for j in 0..<inputSize {
                w1[h][j] -= learningRate * delta1[h] * pass.input[j]
            }
            b1[h] -= learningRate * delta1[h]
        }
    }

    // MARK: Weight (de)serialisation — flat order w1, b1, w2, b2, w3, b3 (matrices row-major)

    public func setWeights(_ weights: [Double]) {
        precondition(weights.count == numParams(),
                     "The length of the weights array does not match the number of parameters in the model.")
        var idx = 0
        idx = copyIntoMatrix(weights, idx, &w1)
        idx = copyIntoVector(weights, idx, &b1)
        idx = copyIntoMatrix(weights, idx, &w2)
        idx = copyIntoVector(weights, idx, &b2)
        idx = copyIntoMatrix(weights, idx, &w3)
        _ = copyIntoVector(weights, idx, &b3)
    }

    public func getWeights() -> [Double] {
        var flat = [Double](repeating: 0, count: numParams())
        var idx = 0
        idx = copyFromMatrix(&flat, idx, w1)
        idx = copyFromVector(&flat, idx, b1)
        idx = copyFromMatrix(&flat, idx, w2)
        idx = copyFromVector(&flat, idx, b2)
        idx = copyFromMatrix(&flat, idx, w3)
        _ = copyFromVector(&flat, idx, b3)
        return flat
    }

    private func numParams() -> Int {
        hiddenSize * inputSize + hiddenSize
            + hiddenSize * hiddenSize + hiddenSize
            + outputSize * hiddenSize + outputSize
    }

    // MARK: Forward pass

    private struct ForwardPass {
        let input: [Double]
        let z1: [Double]
        let a1: [Double]
        let z2: [Double]
        let a2: [Double]
        let output: [Double]
    }

    private func toDoubleArray(_ state: [Int]) -> [Double] {
        state.map(Double.init)
    }

    private func forward(_ input: [Double]) -> ForwardPass {
        let z1 = affine(w1, b1, input)
        let a1 = relu(z1)
        let z2 = affine(w2, b2, a1)
        let a2 = relu(z2)
        let output = affine(w3, b3, a2)
        return ForwardPass(input: input, z1: z1, a1: a1, z2: z2, a2: a2, output: output)
    }

    private func affine(_ weights: [[Double]], _ bias: [Double], _ input: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: weights.count)
        for i in 0..<weights.count {
            var sum = bias[i]
            let row = weights[i]
            for j in 0..<row.count {
                sum += row[j] * input[j]
            }
            out[i] = sum
        }
        return out
    }

    private func relu(_ values: [Double]) -> [Double] {
        values.map { Swift.max(0.0, $0) }
    }

    private func copyIntoMatrix(_ src: [Double], _ idx: Int, _ matrix: inout [[Double]]) -> Int {
        var index = idx
        for i in 0..<matrix.count {
            for j in 0..<matrix[i].count {
                matrix[i][j] = src[index]
                index += 1
            }
        }
        return index
    }

    private func copyIntoVector(_ src: [Double], _ idx: Int, _ vector: inout [Double]) -> Int {
        var index = idx
        for i in 0..<vector.count {
            vector[i] = src[index]
            index += 1
        }
        return index
    }

    private func copyFromMatrix(_ dst: inout [Double], _ idx: Int, _ matrix: [[Double]]) -> Int {
        var index = idx
        for row in matrix {
            for value in row {
                dst[index] = value
                index += 1
            }
        }
        return index
    }

    private func copyFromVector(_ dst: inout [Double], _ idx: Int, _ vector: [Double]) -> Int {
        var index = idx
        for value in vector {
            dst[index] = value
            index += 1
        }
        return index
    }
}
