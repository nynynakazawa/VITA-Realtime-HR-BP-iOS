import Foundation

/// Faithful port of `ExperienceReplayBuffer.java`.
///
/// FIFO of fixed capacity; `add` drops the oldest entry once full and `sample` draws
/// uniformly **with replacement**. `priority` is stored but never used, exactly as in Java.
public final class ExperienceReplayBuffer {

    public struct Experience {
        public let state: [Int]
        public let action: Int
        public let reward: Double
        public let nextState: [Int]
        public let done: Bool
        public let priority: Double

        public init(state: [Int], action: Int, reward: Double,
                    nextState: [Int], done: Bool, priority: Double) {
            self.state = state
            self.action = action
            self.reward = reward
            self.nextState = nextState
            self.done = done
            self.priority = priority
        }
    }

    private var buffer: [Experience] = []
    private let maxSize: Int
    private var random: JavaRandom

    public init(maxSize: Int, seed: Int64? = nil) {
        self.maxSize = maxSize
        self.random = JavaRandom(seed: seed ?? Int64.random(in: Int64.min...Int64.max))
    }

    public var count: Int { buffer.count }

    public func add(state: [Int],
                    action: Int,
                    reward: Double,
                    nextState: [Int],
                    done: Bool,
                    priority: Double) {
        if buffer.count >= maxSize {
            buffer.removeFirst()
        }
        buffer.append(Experience(state: state, action: action, reward: reward,
                                 nextState: nextState, done: done, priority: priority))
    }

    /// Uniform sampling with replacement.
    ///
    /// Deviation: Java throws `IllegalArgumentException` from `Random.nextInt(0)` when the
    /// buffer is empty. Returning an empty batch instead keeps the caller's
    /// `sample(batchSize).count < batchSize` guard working without crashing the session.
    public func sample(batchSize: Int) -> [Experience] {
        if buffer.isEmpty { return [] }
        var sample: [Experience] = []
        sample.reserveCapacity(batchSize)
        for _ in 0..<batchSize {
            sample.append(buffer[random.nextInt(buffer.count)])
        }
        return sample
    }
}
