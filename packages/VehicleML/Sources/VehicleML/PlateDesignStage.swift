import CoreML
import Foundation
import PlateKit
import Vision

/// Runs the plate-design (state) classifier on a plate crop.
/// Outputs a `PlateStateEstimate` — a probability distribution over US states + `unknown_other`.
/// The result is a prior for the IdentityResolver, never a fact.
public struct PlateDesignStage: AnalysisStage {
    public let name = "plate-design-classifier"
    public let task = "plate-design-classification"

    /// Minimum top-1 probability to report a state (otherwise `unknown_other`).
    public var confidenceThreshold: Double = 0.6
    /// Minimum margin between top-1 and top-2 to report (abstain on close calls).
    public var marginThreshold: Double = 0.15

    public init() {}

    public func process(_ input: PlateCropInput, context: AnalysisContext) async throws -> PlateStateEstimate {
        guard let model = context.models[task] else {
            throw AnalysisError.modelMissing(task: task)
        }

        // Find the registry entry for this task to get model name/version for provenance
        let registryName = context.models.keys.first { $0.contains(task) } ?? task

        let visionModel = try VNCoreMLModel(for: model)

        return try await withCheckedThrowingContinuation { continuation in
            let request = VNCoreMLRequest(model: visionModel) { request, error in
                if let error {
                    continuation.resume(throwing: AnalysisError.visionRequestFailed(error.localizedDescription))
                    return
                }
                guard let observations = request.results as? [VNClassificationObservation],
                      !observations.isEmpty else {
                    continuation.resume(throwing: AnalysisError.visionRequestFailed("no classification output"))
                    return
                }

                // Build distribution: state code -> probability
                var dist: [String: Double] = [:]
                for obs in observations {
                    let code = obs.identifier
                    let prob = Double(obs.confidence)
                    if prob > 0 { dist[code] = prob }
                }

                // Sort by probability descending
                let sorted = dist.sorted { $0.value > $1.value }
                let top1 = sorted.first ?? ("unknown_other", 0)
                let top2 = sorted.count > 1 ? sorted[1] : ("", 0)

                var estimates: [(String, Double)] = []
                if top1.0 != "unknown_other" && top1.1 >= self.confidenceThreshold && top1.1 - top2.1 >= self.marginThreshold {
                    estimates.append(top1)
                } else {
                    estimates.append(("unknown_other", top1.1))
                }

                continuation.resume(returning: PlateStateEstimate(
                    estimates: estimates,
                    distribution: dist,
                    modelName: registryName,
                    modelVersion: "1.0" // TODO: get from registry
                ))
            }
            request.imageCropAndScaleOption = .scaleFit
            let handler = VNImageRequestHandler(cvPixelBuffer: input.pixelBuffer, options: [:])
            do { try handler.perform([request]) }
            catch { continuation.resume(throwing: AnalysisError.visionRequestFailed(error.localizedDescription)) }
        }
    }
}

/// Input for PlateDesignStage: a single plate crop.
public struct PlateCropInput: @unchecked Sendable { // pixel buffers are reference-counted
    public let pixelBuffer: CVPixelBuffer
    public let boundingBox: NormalizedBox // plate box in frame coordinates

    public init(pixelBuffer: CVPixelBuffer, boundingBox: NormalizedBox) {
        self.pixelBuffer = pixelBuffer
        self.boundingBox = boundingBox
    }
}