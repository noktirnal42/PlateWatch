import CoreImage
import CoreML
import CoreVideo
import Foundation
import PlateKit
import Vision

/// Applies the optional on-device vehicle-type classifier to one detected crop.
/// This only enriches the display attribute; it never promotes a vehicle to a
/// fleet class and it never changes the redaction gate.
///
/// Two model contracts are supported:
/// - **Vision image input** — the historical shared contract, unchanged.
/// - **Tensor input** — the released `vehicle-type-classifier` artifact:
///   `pixel_values`, float32 NCHW `[1,3,224,224]`, ViT preprocessing
///   (resize to 224×224 RGB, rescale `1/255`, channel mean/std `0.5`) and raw
///   logits that are softmaxed before the shared confidence threshold.
///
/// The tensor contract is verified against the upstream processor configuration
/// recorded in `docs/HUB-LIVE-TYPES-2026-10-23.md`. Labels are coarse display
/// body types only: an appearance label never creates fleet evidence.
public struct VehicleTypeClassifierStage: Sendable {
    public let name = "vehicle-type-classification"
    public var confidenceThreshold: Float = 0.45

    /// Feature name used by the released tensor model.
    public static let tensorFeatureName = "pixel_values"
    /// Side length of the released model's square input.
    public static let tensorSide = 224
    /// Expected input shape of the released tensor model (NCHW).
    public static let tensorShape = [1, 3, 224, 224]

    public init() {}

    public func classify(_ input: FramePacketLike, box: NormalizedBox,
                         context: AnalysisContext) async -> String? {
        guard let model = context.models[name] else { return nil }
        if Self.tensorInputShape(model) == Self.tensorShape {
            return Self.classifyTensor(model, input: input, box: box,
                                       threshold: Double(confidenceThreshold))
        }
        guard let crop = Self.crop(input.pixelBuffer, box: box) else { return nil }
        do {
            let visionModel = try VNCoreMLModel(for: model)
            return try await withCheckedThrowingContinuation { continuation in
                let once = ResumeOnce(continuation)
                let request = VNCoreMLRequest(model: visionModel) { request, error in
                    if let error { once.resume(throwing: error); return }
                    let result = (request.results as? [VNClassificationObservation] ?? [])
                        .first(where: { $0.confidence >= self.confidenceThreshold && Self.bodyType(for: $0.identifier) != nil })
                    once.resume(returning: result.flatMap { Self.bodyType(for: $0.identifier) })
                }
                request.imageCropAndScaleOption = .centerCrop
                do { try VNImageRequestHandler(cvPixelBuffer: crop, options: [:]).perform([request]) }
                catch { once.resume(throwing: error) }
            }
        } catch {
            return nil
        }
    }

    /// Shape of the model's tensor input, or `nil` for image-input models.
    public static func tensorInputShape(_ model: MLModel) -> [Int]? {
        model.modelDescription.inputDescriptionsByName[tensorFeatureName]?
            .multiArrayConstraint?.shape.map(\.intValue)
    }

    /// Runs the released tensor-input classifier and returns a coarse display
    /// body type, or `nil` when the model, the crop or the scores are unusable.
    public static func classifyTensor(_ model: MLModel, input: FramePacketLike, box: NormalizedBox,
                                       threshold: Double = 0.45) -> String? {
        guard tensorInputShape(model) == tensorShape,
              let tensor = try? tensor(input, box: box),
              let logits = try? logits(model, tensor: tensor) else { return nil }
        return bodyType(logits: logits, threshold: threshold)
    }

    /// Raw scores of the released model. The published converter emits logits
    /// (no softmax), so they are normalized before any threshold is applied.
    public static func logits(_ model: MLModel, tensor: MLMultiArray) throws -> [String: Double] {
        let input = try MLDictionaryFeatureProvider(dictionary: [
            tensorFeatureName: MLFeatureValue(multiArray: tensor)
        ])
        let output = try model.prediction(from: input)
        guard let name = model.modelDescription.predictedProbabilitiesName,
              let values = output.featureValue(for: name)?.dictionaryValue else {
            throw TensorOutputError.missingProbabilityDictionary
        }
        return Dictionary(uniqueKeysWithValues: values.compactMap { key, value -> (String, Double)? in
            guard let label = key.base as? String else { return nil }
            return (label, value.doubleValue)
        })
    }

    /// Softmax-normalizes logits and returns the strongest label that clears
    /// the threshold and maps to a display body type. Unknown classes and weak
    /// scores abstain; no threshold is lowered to fit a fixture.
    public static func bodyType(logits: [String: Double], threshold: Double = 0.45) -> String? {
        guard !logits.isEmpty, logits.values.allSatisfy(\.isFinite),
              let peak = logits.values.max() else { return nil }
        let denominator = logits.values.reduce(0) { $0 + exp($1 - peak) }
        return logits.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .first(where: { exp($0.value - peak) / denominator >= threshold && releasedBodyType(for: $0.key) != nil })
            .flatMap { releasedBodyType(for: $0.key) }
    }

    /// Keeps only labels that are useful to an operator and safe to expose as
    /// a coarse body type. Other classifier labels (bicycle, boat, person,
    /// etc.) are intentionally ignored.
    public static func bodyType(for label: String) -> String? {
        let value = label
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .lowercased()
        if value.contains("motorcycle") || value.contains("motorbike") { return "motorcycle" }
        if value.contains("suv") || value.contains("sport utility") { return "suv" }
        if value.contains("pickup") || value.contains("pick up") { return "pickup truck" }
        if value.contains("minivan") || value.contains("mini van") || value == "van" { return "van" }
        if value.contains("bus") || value.contains("coach") { return "bus" }
        if value.contains("truck") || value.contains("lorry") { return "truck" }
        if value.contains("sedan") || value.contains("coupe") || value.contains("hatchback") || value == "car" || value == "automobile" {
            return "car"
        }
        return nil
    }

    /// Coarse mapping for the released model's ten classes. These are
    /// appearance labels only: fire engines and taxis never create fleet
    /// evidence, and no class can raise a vehicle's fleet class.
    public static func releasedBodyType(for label: String) -> String? {
        switch label.lowercased() {
        case "jeep": return "suv"
        case "racing car", "taxi": return "car"
        case "fire engine": return "truck"
        default: return bodyType(for: label)
        }
    }

    /// ViTImageProcessor: resize RGB to 224×224, rescale `1/255`,
    /// mean/std `0.5` per channel; NCHW. Verified upstream processor
    /// configuration (`dima806/vehicle_10_types_image_detection`).
    public static func tensor(_ input: FramePacketLike, box: NormalizedBox) throws -> MLMultiArray? {
        let source = CIImage(cvPixelBuffer: input.pixelBuffer)
        let extent = source.extent
        let crop = CGRect(x: extent.minX + box.x * extent.width,
                          y: extent.minY + (1 - box.y - box.height) * extent.height,
                          width: box.width * extent.width,
                          height: box.height * extent.height).integral.intersection(extent)
        guard crop.width >= 2, crop.height >= 2,
              let image = renderer.createCGImage(source, from: crop) else { return nil }
        let side = tensorSide
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let rendered = pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let canvas = CGContext(data: bytes.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            canvas.interpolationQuality = .medium
            canvas.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard rendered else { return nil }
        let tensor = try MLMultiArray(shape: tensorShape.map { NSNumber(value: $0) }, dataType: .float32)
        let output = tensor.dataPointer.bindMemory(to: Float.self, capacity: tensor.count)
        let strides = tensor.strides.map { $0.intValue }
        for channel in 0..<3 {
            for y in 0..<side {
                for x in 0..<side {
                    output[channel * strides[1] + y * strides[2] + x * strides[3]] = Float(pixels[(y * side + x) * 4 + channel]) / 127.5 - 1
                }
            }
        }
        return tensor
    }

    /// The released model has no softmax in its graph, so the probability
    /// dictionary holds logits.
    public enum TensorOutputError: Error {
        case missingProbabilityDictionary
    }

    private static let renderer = CIContext(options: [.cacheIntermediates: false])

    private static func crop(_ pixelBuffer: CVPixelBuffer, box: NormalizedBox) -> CVPixelBuffer? {
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        let rect = CGRect(x: extent.minX + box.x * extent.width,
                          y: extent.minY + (1 - box.y - box.height) * extent.height,
                          width: box.width * extent.width,
                          height: box.height * extent.height).integral.intersection(extent)
        guard rect.width >= 2, rect.height >= 2 else { return nil }
        var output: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, Int(rect.width), Int(rect.height),
                                  kCVPixelFormatType_32BGRA,
                                  [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary,
                                  &output) == kCVReturnSuccess, let output else { return nil }
        let cropped = image.cropped(to: rect).transformed(by: .init(translationX: -rect.minX, y: -rect.minY))
        renderer.render(cropped, to: output)
        return output
    }
}
