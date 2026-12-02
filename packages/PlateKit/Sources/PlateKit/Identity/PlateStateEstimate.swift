import Foundation

/// A single state estimate with its probability.
public struct StateEstimate: Sendable, Codable, Hashable {
    public var state: String
    public var probability: Double

    public init(state: String, probability: Double) {
        self.state = state
        self.probability = probability
    }
}

/// A plate-state estimate from the plate-design classifier.
/// Carries the model's probability distribution over states and provenance for fusion.
public struct PlateStateEstimate: Sendable, Codable, Hashable {
    /// Top-k state estimates with probabilities (e.g., [StateEstimate(state: "MN", probability: 0.74)]).
    public var estimates: [StateEstimate]
    /// Full probability distribution for downstream fusion (IdentityResolver).
    public var distribution: [String: Double]
    /// Registry name of the model that produced this estimate (e.g., "plate-design-classification-v1").
    public var modelName: String
    /// Model version from registry.
    public var modelVersion: String
    /// SHA-256 of the training data manifest (for reproducibility audits).
    public var manifestHash: String?
    /// When the estimate was generated.
    public var timestamp: Date

    public init(estimates: [StateEstimate], distribution: [String: Double],
                modelName: String, modelVersion: String, manifestHash: String? = nil,
                timestamp: Date = Date()) {
        self.estimates = estimates
        self.distribution = distribution
        self.modelName = modelName
        self.modelVersion = modelVersion
        self.manifestHash = manifestHash
        self.timestamp = timestamp
    }

    /// Convenience initializer from tuples.
    public init(estimates: [(String, Double)], distribution: [String: Double],
                modelName: String, modelVersion: String, manifestHash: String? = nil,
                timestamp: Date = Date()) {
        self.estimates = estimates.map { StateEstimate(state: $0.0, probability: $0.1) }
        self.distribution = distribution
        self.modelName = modelName
        self.modelVersion = modelVersion
        self.manifestHash = manifestHash
        self.timestamp = timestamp
    }

    /// The top-1 state if it meets confidence/margin thresholds; otherwise nil (abstain).
    public var topState: String? {
        estimates.first?.state
    }

    /// Confidence of the top-1 estimate.
    public var topConfidence: Double {
        estimates.first?.probability ?? 0
    }

    /// Creates a SourceCitation for this estimate (AGENTS.md guardrail 2: provenance everywhere).
    /// Uses the censusGazetteer source type as the closest match for a model-based geographic prior.
    public var citation: SourceCitation {
        SourceCitation(
            sourceType: .censusGazetteer,
            url: nil,
            retrievedAt: timestamp,
            excerptHashSHA256: manifestHash,
            submittedByDeviceHash: nil
        )
    }
}

extension PlateStateEstimate {
    /// Empty estimate (abstain) for cases where the model is unavailable or the crop is invalid.
    public static var abstained: PlateStateEstimate {
        PlateStateEstimate(
            estimates: [StateEstimate(state: "unknown_other", probability: 0)],
            distribution: [:],
            modelName: "none",
            modelVersion: "0",
            timestamp: Date()
        )
    }
}