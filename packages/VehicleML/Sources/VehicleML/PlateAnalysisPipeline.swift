import CoreImage
import CoreML
import Foundation
import PlateKit
import Vision

/// Generic VNCoreMLRequest-backed object detector stage. Works for both
/// "vehicle-detection" and "plate-detection" tasks — the registry's `task`
/// field decides which role a loaded model plays.
public struct CoreMLDetectorStage: AnalysisStage {
    public let name: String
    public let task: String
    public var confidenceThreshold: Float = 0.25
    /// Labels counted as fleet-relevant for gating purposes when a
    /// vehicle-class labels list is present in the model.
    public var fleetLabels: Set<String> = ["police", "police_car", "fire_truck",
                                           "ambulance", "bus", "truck"]

    public init(task: String, name: String? = nil) {
        self.task = task
        self.name = name ?? "coreml-detect:\(task)"
    }

    /// Generic COCO output includes people, traffic lights and other objects.
    /// A vehicle stage must not relabel those as unknown vehicles.
    static let vehicleLabels = Set(["car", "truck", "bus", "motorcycle"]).union(VehicleClass.allCases.map(\.rawValue))
    static func vehicleClass(for label: String) -> VehicleClass {
        if let value = VehicleClass(rawValue: label) { return value }
        switch label {
        case "police", "police_car": return .patrol
        case "fire_truck": return .fireEngine
        default: return .unknown // Generic bus/truck appearance is not fleet evidence.
        }
    }

    /// Generic body class is useful for overlays but must not promote a car/bus/truck to fleet.
    static func observation(label: String, confidence: Double, box: NormalizedBox) -> VehicleObservation {
        let body = ["car", "truck", "bus", "motorcycle"].contains(label) ? label : nil
        return VehicleObservation(boundingBox: box, vehicleClass: vehicleClass(for: label),
            classConfidence: confidence, attributes: body.map { VehicleAttributes(bodyType: $0) })
    }

    public struct DetectedObjects: Sendable {
        public var observations: [(label: String, confidence: Double, box: NormalizedBox)]
    }

    public func process(_ input: FramePacketLike, context: AnalysisContext) async throws -> DetectedObjects {
        guard let model = context.models[task] else {
            throw AnalysisError.modelMissing(task: task)
        }
        let visionModel = try VNCoreMLModel(for: model)
        // Map to sendable values inside the handler (VN types are not Sendable).
        typealias Hit = (label: String, confidence: Double, box: NormalizedBox)
        let threshold = Double(confidenceThreshold)
        let allowed = task == "vehicle-detection" ? Self.vehicleLabels.union(fleetLabels) : nil
        let hits: [Hit] = try await withCheckedThrowingContinuation { continuation in
            let cont = ResumeOnce(continuation)
            let request = VNCoreMLRequest(model: visionModel) { request, error in
                if let error {
                    cont.resume(throwing: error)
                    return
                }
                var out: [Hit] = []
                for obs in (request.results as? [VNRecognizedObjectObservation]) ?? [] {
                    guard let label = obs.labels.first?.identifier,
                          allowed?.contains(label) != false else { continue }
                    let confidence = Double(obs.confidence)
                    guard confidence >= threshold else { continue }
                    out.append(Hit(label, confidence, NormalizedBox(visionRect: obs.boundingBox)))
                }
                cont.resume(returning: out)
            }
            request.imageCropAndScaleOption = .scaleFit
            let handler = VNImageRequestHandler(cvPixelBuffer: input.pixelBuffer, options: [:])
            do { try handler.perform([request]) }
            catch { cont.resume(throwing: AnalysisError.visionRequestFailed(error.localizedDescription)) }
        }
        return DetectedObjects(observations: hits)
    }
}

/// End-to-end analyzer that uses detector stages when available and always
/// keeps the Vision text fallback for plate reading. This is the public
/// entry point apps construct.
public struct PlateAnalysisPipeline: Sendable {
    public struct Configuration: Sendable {
        public var candidateRegions: [String] = []
        public init(candidateRegions: [String] = []) {
            self.candidateRegions = candidateRegions
        }
    }

    private let baseline: VisionBaselineAnalyzer
    public init(configuration: Configuration = .init()) {
        self.baseline = VisionBaselineAnalyzer(candidateRegions: configuration.candidateRegions)
    }

    /// The baseline's contrast-enhanced re-read (used only to *name* the agency, e.g. dark-on-dark "WALTHAM") lives on
    /// the baseline's pseudo-vehicles. Detector boxes replace those vehicles, so without this step the lettering that
    /// names the agency was dropped whenever a vehicle detector was loaded (found 2026-10-18: the Hub resolved
    /// `US-MA/unknown/police` for the Waltham photo while the detector-free harness resolved Waltham).
    /// A fused vehicle with fleet evidence gets the lines; when several vehicles have fleet evidence each only gets lines
    /// near its own box, so one vehicle's lettering cannot name another.
    static func attachEnhancedText(to fused: inout [VehicleObservation], from baseline: [VehicleObservation]) {
        let lines = baseline.flatMap(\.enhancedText)
        guard !lines.isEmpty else { return }
        let withEvidence = fused.indices.filter { VisionBaselineAnalyzer.hasFleetEvidence(fused[$0]) && fused[$0].enhancedText.isEmpty }
        for index in withEvidence {
            if withEvidence.count == 1 {
                fused[index].enhancedText = lines
            } else {
                let box = fused[index].boundingBox
                let near = NormalizedBox(x: box.x - box.width * 0.5, y: box.y - box.height * 0.5,
                                         width: box.width * 2, height: box.height * 2)
                fused[index].enhancedText = lines.filter { near.contains(centerOf: $0.boundingBox) }
            }
        }
    }

    /// Analyze one frame. Detector results from installed CoreML models are
    /// fused with baseline text reads when available; missing models degrade
    /// gracefully to the Vision-only baseline.
    public func analyze(_ frame: FramePacketLike,
                        context: AnalysisContext) async throws -> DetectionFrame {

        if context.boxesOnly {
            // A missing/failed/empty detector is an empty overlay, never permission
            // to run the full text pipeline on the high-rate display path.
            let detected = try? await CoreMLDetectorStage(task: "vehicle-detection").process(frame, context: context)
            var quick = Self.detectorOverlay(detected?.observations ?? [], frame: frame, context: context)
            Self.addColor(to: &quick, frame: frame)
            return quick
        }

        var vehicleObservations: [VehicleObservation] = []
        if context.models["vehicle-detection"] != nil {
            let stage = CameraDetailDetectorStage()
            if let detected = try? await stage.process(frame, context: context) {
                vehicleObservations = detected.observations.map {
                    CoreMLDetectorStage.observation(label: $0.label, confidence: $0.confidence, box: $0.box)
                }
            }
        }

        let baselineFrame = try await baseline.process(frame, context: context)

        if vehicleObservations.isEmpty {
            return baselineFrame // baseline boxes are the answer today
        }

        // Fuse: attach baseline plates/scene text to the detected vehicle box
        // that contains them.
        var fused = vehicleObservations
        for index in fused.indices {
            let box = fused[index].boundingBox
            fused[index].plates = baselineFrame.vehicles
                .flatMap(\.plates)
                .filter { box.contains(centerOf: $0.boundingBox) }
            fused[index].sceneText = baselineFrame.vehicles
                .flatMap(\.sceneText)
                .filter { box.contains(centerOf: $0.boundingBox) }
            // A generic detector (COCO "car"/"truck") cannot vouch for a fleet
            // class. When its label maps to a non-fleet class, keep the
            // baseline's text-inferred class (e.g. POLICE door text → .patrol)
            // instead of collapsing the vehicle to .unknown — otherwise the
            // gate loses the classifier contribution that markings earned.
            // Text inference is not a classifier score, so confidence resets.
            if !fused[index].vehicleClass.isFleet {
                let markings = SceneTextHeuristics.parse(fused[index].sceneText)
                fused[index].vehicleClass = VisionBaselineAnalyzer.vehicleClass(for: markings)
                fused[index].classConfidence = 0
            }
        }
        Self.attachEnhancedText(to: &fused, from: baselineFrame.vehicles)
        // Vehicles the detector missed entirely (heavy crops, unusual angles,
        // low light) still exist in the baseline as plate/markings
        // pseudo-vehicles. Keep any whose center no detector box claims, so
        // detector coverage never *reduces* what the text pipeline found.
        let claimedBoxes = fused.map(\.boundingBox)
        for missed in baselineFrame.vehicles
        where !claimedBoxes.contains(where: { $0.contains(centerOf: missed.boundingBox) }) {
            fused.append(missed)
        }
        // Fold the frame-level classifier cue exactly like the baseline: boost
        // the single candidate, or the vehicle carrying fleet text. (The
        // cue-only-append branch can add a bystander box — the baseline has
        // the same behavior and holds 100 % precision with it.)
        VisionBaselineAnalyzer.applyCue(VehicleCueClassifier.classify(frame.pixelBuffer),
                                        sceneText: baselineFrame.vehicles.first?.sceneText ?? [],
                                        to: &fused)
        var out = baselineFrame
        out.vehicles = fused
        await Self.addTypeAndColor(to: &out, frame: frame, context: context)
        await Self.addPlateDesign(to: &out, frame: frame, context: context)
        return out
    }
}

extension PlateAnalysisPipeline {
    static func detectorOverlay(_ detections: [(label: String, confidence: Double, box: NormalizedBox)],
                                frame: FramePacketLike, context: AnalysisContext) -> DetectionFrame {
        DetectionFrame(timestamp: context.timestamp,
                       imageSize: CGSize(width: CVPixelBufferGetWidth(frame.pixelBuffer), height: CVPixelBufferGetHeight(frame.pixelBuffer)),
                       vehicles: detections.map {
                           var vehicle = CoreMLDetectorStage.observation(label: $0.label, confidence: $0.confidence, box: $0.box)
                           // Even a specialized detector label is not a full fleet verdict.
                           vehicle.vehicleClass = .unknown
                           return vehicle
                       })
    }

    /// Classify only usable, untyped crops. Filtering before the cap prevents
    /// already-labelled detector boxes from consuming every available slot.
    static func typeClassificationIndices(_ vehicles: [VehicleObservation], imageSize: CGSize, thorough: Bool) -> [Int] {
        Array(vehicles.indices.lazy.filter { index in
            let vehicle = vehicles[index], box = vehicle.boundingBox
            let visibleWidth = max(0, min(1, box.x + box.width) - max(0, box.x))
            let visibleHeight = max(0, min(1, box.y + box.height) - max(0, box.y))
            return vehicle.attributes?.bodyType == nil
                // Allow only floating-point roundoff at the exact 48-pixel boundary.
                && visibleWidth * imageSize.width + 1e-9 >= 48
                && visibleHeight * imageSize.height + 1e-9 >= 48
        }.prefix(thorough ? 8 : 4))
    }

    /// Heavy display attributes belong only to full analysis, never high-rate overlays.
    static func addTypeAndColor(to out: inout DetectionFrame, frame: FramePacketLike, context: AnalysisContext) async {
        if context.models["vehicle-type-classification"] != nil {
            let classifier = VehicleTypeClassifierStage()
            for index in typeClassificationIndices(out.vehicles, imageSize: out.imageSize, thorough: context.thorough) {
                guard let body = await classifier.classify(frame, box: out.vehicles[index].boundingBox, context: context) else { continue }
                var attributes = out.vehicles[index].attributes ?? VehicleAttributes()
                attributes.bodyType = body
                out.vehicles[index].attributes = attributes
            }
        }
        addColor(to: &out, frame: frame)
    }

    static func addColor(to out: inout DetectionFrame, frame: FramePacketLike) {
        for index in out.vehicles.indices where out.vehicles[index].attributes?.color == nil {
            let box = out.vehicles[index].boundingBox
            if let cue = VehicleColorClassifier.classify(frame.pixelBuffer,
                                                          box: (box.x, box.y, box.width, box.height)) {
                var attributes = out.vehicles[index].attributes ?? VehicleAttributes()
                attributes.color = cue.color
                out.vehicles[index].attributes = attributes
            }
        }
    }

    /// Runs the plate-design (state) classifier on vehicles that have plate observations.
    /// Attaches the PlateStateEstimate to the VehicleObservation for fusion in IdentityResolver.
    static func addPlateDesign(to out: inout DetectionFrame, frame: FramePacketLike, context: AnalysisContext) async {
        guard context.models["plate-design-classification"] != nil else { return }
        let classifier = PlateDesignStage()
        for index in out.vehicles.indices {
            let vehicle = out.vehicles[index]
            guard let plate = vehicle.plates.first, let plateCrop = cropPlate(frame, plateBox: plate.boundingBox) else { continue }
            do {
                let input = PlateCropInput(pixelBuffer: plateCrop, boundingBox: plate.boundingBox)
                let estimate = try await classifier.process(input, context: context)
                out.vehicles[index].plateStateEstimate = estimate
            } catch {
                // Plate design classification failed; leave estimate nil (abstain).
                // This is expected when the model is not installed or the crop is invalid.
            }
        }
    }

    /// Crops the plate region from the frame pixel buffer.
    private static func cropPlate(_ frame: FramePacketLike, plateBox: NormalizedBox) -> CVPixelBuffer? {
        let ci = CIImage(cvPixelBuffer: frame.pixelBuffer)
        let width = ci.extent.width
        let height = ci.extent.height
        let x = plateBox.x * width
        let y = (1 - plateBox.y - plateBox.height) * height // Vision coordinates are bottom-left
        let w = plateBox.width * width
        let h = plateBox.height * height
        let cropRect = CGRect(x: x, y: y, width: w, height: h).intersection(ci.extent)
        guard cropRect.width >= 32, cropRect.height >= 16 else { return nil }
        let cropped = ci.cropped(to: cropRect)
        let ctx = CIContext()
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        CVPixelBufferCreate(kCFAllocatorDefault, Int(cropRect.width), Int(cropRect.height), kCVPixelFormatType_32BGRA, attrs, &pb)
        guard let buffer = pb else { return nil }
        ctx.render(cropped, to: buffer)
        return buffer
    }
}

extension NormalizedBox {
    func contains(centerOf other: NormalizedBox) -> Bool {
        let cx = other.x + other.width / 2
        let cy = other.y + other.height / 2
        return (x..<(x + width)).contains(cx) && (y..<(y + height)).contains(cy)
    }
}
