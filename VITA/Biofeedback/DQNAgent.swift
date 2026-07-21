import Foundation

/// Faithful port of `DQNAgent.java`.
///
/// ε-greedy Double-DQN-style agent: the argmax is taken on the q-network, but the value of
/// that action is read from the target network.
public final class DQNAgent {

    // MARK: Hyperparameters

    private let actionSize: Int
    private let replayBuffer: ExperienceReplayBuffer
    private var random: JavaRandom
    private let qNetwork: NeuralNetwork
    private let targetNetwork: NeuralNetwork

    private let gamma = 0.99
    private let learningRate = 0.0001
    private let updateFrequency = 100
    private var steps = 0
    private var epsilon = 1.0          // initial exploration rate
    private let epsilonMin = 0.01      // minimum exploration rate
    private let epsilonDecay = 0.9     // exploration decay

    // MARK: Init

    public init(inputSize: Int, actionSize: Int, seed: Int64? = nil) {
        self.actionSize = actionSize
        self.replayBuffer = ExperienceReplayBuffer(maxSize: 100, seed: seed)
        self.random = JavaRandom(seed: seed ?? Int64.random(in: Int64.min...Int64.max))
        self.qNetwork = NeuralNetwork(inputSize: inputSize, outputSize: actionSize)
        self.targetNetwork = NeuralNetwork(inputSize: inputSize, outputSize: actionSize)
        self.targetNetwork.setWeights(self.qNetwork.getWeights())
    }

    // MARK: Action selection

    public func selectAction(state: [Int]) -> Int {
        if random.nextDouble() < epsilon {
            return random.nextInt(actionSize)
        } else {
            return maxQAction(state)
        }
    }

    public func storeExperience(state: [Int],
                               action: Int,
                               reward: Double,
                               nextState: [Int],
                               done: Bool,
                               priority: Double) {
        replayBuffer.add(state: state, action: action, reward: reward,
                         nextState: nextState, done: done, priority: priority)
    }

    // MARK: Training

    public func train(batchSize: Int) {
        // WHY: the Java original samples once for the size guard and again for the batch,
        //      so two independent draws are consumed per call. Reproduced verbatim.
        if replayBuffer.sample(batchSize: batchSize).count < batchSize {
            return
        }

        let batch = replayBuffer.sample(batchSize: batchSize)

        for experience in batch {
            var target = experience.reward
            if !experience.done {
                target += gamma * targetNetwork.predict(
                    state: experience.nextState,
                    action: maxQAction(experience.nextState))
            }
            qNetwork.train(state: experience.state,
                           action: experience.action,
                           target: target,
                           learningRate: learningRate)
        }

        steps += 1
        if steps % updateFrequency == 0 {
            targetNetwork.setWeights(qNetwork.getWeights())
        }

        if epsilon > epsilonMin {
            epsilon *= epsilonDecay
        }
    }

    // MARK: Queries

    public func getQValue(state: [Int], action: Int) -> Double {
        qNetwork.predict(state: state, action: action)
    }

    public func getEpsilon() -> Double { epsilon }

    public func getSteps() -> Int { steps }

    /// Argmax over the **q-network**; ties keep the lowest index (strict `>`).
    private func maxQAction(_ state: [Int]) -> Int {
        var maxQ = -Double.infinity
        var maxAction = 0
        for a in 0..<actionSize {
            let qValue = qNetwork.predict(state: state, action: a)
            if qValue > maxQ {
                maxQ = qValue
                maxAction = a
            }
        }
        return maxAction
    }
}
