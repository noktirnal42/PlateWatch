import CoreML
import Foundation
import PlateKit
import VehicleML

/// Compatibility adapter for the released ViT tensor model.
///
/// The shared `VehicleTypeClassifierStage` now owns both contracts — Vision
/// image input and the released `pixel_values` tensor input — so the Hub no
/// longer keeps a second copy of the tensor maths. These wrappers stay for the
/// Hub's own tests and return display types only.
enum HubVehicleTypeClassifier {
    static func classify(_ input: FramePacketLike, box: NormalizedBox, context: AnalysisContext) async -> String? {
        await VehicleTypeClassifierStage().classify(input, box: box, context: context)
    }

    static func logits(_ model: MLModel, tensor: MLMultiArray) throws -> [String: Double] {
        try VehicleTypeClassifierStage.logits(model, tensor: tensor)
    }

    /// The published converter returns logits to ClassifierConfig (not softmax).
    /// The shared stage normalizes them before the 0.45 threshold.
    static func bodyType(logits: [String: Double]) -> String? {
        VehicleTypeClassifierStage.bodyType(logits: logits)
    }

    /// Coarse body mapping for the released model's ten classes. These are
    /// appearance labels only: fire engines and taxis never create fleet evidence.
    static func legacyBodyType(for label: String) -> String? {
        VehicleTypeClassifierStage.releasedBodyType(for: label)
    }

    /// ViTImageProcessor: resize RGB to 224×224, rescale 1/255,
    /// mean/std 0.5 per channel; NCHW. Verified upstream processor configuration.
    static func tensor(_ input: FramePacketLike, box: NormalizedBox) throws -> MLMultiArray? {
        try VehicleTypeClassifierStage.tensor(input, box: box)
    }
}
