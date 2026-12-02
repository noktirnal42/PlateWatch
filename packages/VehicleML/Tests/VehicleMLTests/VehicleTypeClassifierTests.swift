import CoreImage
import CoreML
import CoreVideo
import Foundation
import PlateKit
import XCTest
@testable import VehicleML

final class VehicleTypeClassifierTests: XCTestCase {
    func testNormalizesSupportedVehicleLabels() {
        let cases = [
            ("sedan", "car"), ("sport_utility_vehicle", "suv"),
            ("pickup-truck", "pickup truck"), ("mini van", "van"),
            ("motorbike", "motorcycle"), ("coach bus", "bus"), ("lorry", "truck")
        ]
        for (label, expected) in cases {
            XCTAssertEqual(VehicleTypeClassifierStage.bodyType(for: label), expected)
        }
    }

    func testIgnoresNonVehicleLabels() {
        XCTAssertNil(VehicleTypeClassifierStage.bodyType(for: "bicycle"))
        XCTAssertNil(VehicleTypeClassifierStage.bodyType(for: "person"))
    }

    /// The released model's ten classes are appearance labels only. None of
    /// them may create fleet evidence; they map to coarse display body types.
    func testReleasedAppearanceClassesMapToCoarseBodyTypes() {
        let cases = [("SUV", "suv"), ("bus", "bus"), ("family sedan", "car"),
                     ("fire engine", "truck"), ("heavy truck", "truck"), ("jeep", "suv"),
                     ("minibus", "bus"), ("racing car", "car"), ("taxi", "car"),
                     ("truck", "truck")]
        for (label, expected) in cases {
            XCTAssertEqual(VehicleTypeClassifierStage.releasedBodyType(for: label), expected, label)
        }
        XCTAssertNil(VehicleTypeClassifierStage.releasedBodyType(for: "person"))
        XCTAssertNil(VehicleTypeClassifierStage.releasedBodyType(for: "bicycle"))
    }

    /// The published converter emits logits, not probabilities. They are
    /// softmaxed before the shared 0.45 threshold, and weak or unknown scores
    /// abstain instead of lowering the threshold.
    func testLogitsAreSoftmaxedBeforeTheConfidenceThreshold() {
        XCTAssertEqual(VehicleTypeClassifierStage.bodyType(logits: ["car": 2, "truck": 0]), "car")
        XCTAssertNil(VehicleTypeClassifierStage.bodyType(logits: ["car": 0, "truck": 0, "bus": 0]))
        XCTAssertNil(VehicleTypeClassifierStage.bodyType(logits: ["bicycle": 10, "car": 0]))
        XCTAssertNil(VehicleTypeClassifierStage.bodyType(logits: ["car": .nan]))
        XCTAssertNil(VehicleTypeClassifierStage.bodyType(logits: ["car": 0.1, "truck": 0, "bus": 0, "jeep": 0]))
        XCTAssertNil(VehicleTypeClassifierStage.bodyType(logits: [:]))
    }

    /// Tensor contract of the released model: float32 NCHW `[1,3,224,224]`,
    /// RGB channel order, ViT normalization (`/127.5 - 1`) and top-left origin.
    func testTensorInputIsNormalizedRGBInNCHWLayout() throws {
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, kCVPixelFormatType_32BGRA, nil, &pixels), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixels)
        let blue = CIImage(color: CIColor(red: 0, green: 0, blue: 1)).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 2, width: 4, height: 2))
        CIContext().render(red.composited(over: blue), to: buffer)
        let tensor = try XCTUnwrap(VehicleTypeClassifierStage.tensor(.init(pixelBuffer: buffer),
                                                                      box: .init(x: 0, y: 0, width: 1, height: 1)))
        XCTAssertEqual(tensor.shape.map(\.intValue), [1, 3, 224, 224])
        XCTAssertEqual(tensor.dataType.rawValue, MLMultiArrayDataType.float32.rawValue)
        // Red occupies the top half of the crop, so the first tensor row is red.
        XCTAssertEqual(tensor[[0, 0, 0, 0] as [NSNumber]].floatValue, 1, accuracy: 0.01)
        XCTAssertEqual(tensor[[0, 2, 0, 0] as [NSNumber]].floatValue, -1, accuracy: 0.01)
        XCTAssertEqual(tensor[[0, 0, 223, 0] as [NSNumber]].floatValue, -1, accuracy: 0.01)
        XCTAssertEqual(tensor[[0, 2, 223, 0] as [NSNumber]].floatValue, 1, accuracy: 0.01)
    }

    /// Channel order is RGB, not the BGRA order of the capture buffer.
    func testTensorKeepsRGBChannelOrder() throws {
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, 4, 4, kCVPixelFormatType_32BGRA, nil, &pixels), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixels)
        let green = CIImage(color: CIColor(red: 0, green: 1, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 4, height: 4))
        CIContext().render(green, to: buffer)
        let tensor = try XCTUnwrap(VehicleTypeClassifierStage.tensor(.init(pixelBuffer: buffer),
                                                                      box: .init(x: 0, y: 0, width: 1, height: 1)))
        XCTAssertEqual(tensor[[0, 0, 0, 0] as [NSNumber]].floatValue, -1, accuracy: 0.01)
        XCTAssertEqual(tensor[[0, 1, 0, 0] as [NSNumber]].floatValue, 1, accuracy: 0.01)
        XCTAssertEqual(tensor[[0, 2, 0, 0] as [NSNumber]].floatValue, -1, accuracy: 0.01)
    }

    /// Opt-in: the released tensor model and a licensed local image. No model
    /// weights or images are downloaded, committed or returned.
    func testReleasedTensorModelRunsThroughTheSharedStage() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let modelPath = env["PLATEWATCH_VEHICLE_TYPE_MODEL"], let imagePath = env["PLATEWATCH_TYPE_IMAGE"] else {
            throw XCTSkip("Set local vehicle-type model and licensed image paths to run native tensor inference")
        }
        let url = URL(fileURLWithPath: modelPath)
        let compiled = url.pathExtension == "mlmodelc" ? url : try await MLModel.compileModel(at: url)
        let model = try MLModel(contentsOf: compiled)
        XCTAssertEqual(VehicleTypeClassifierStage.tensorInputShape(model), VehicleTypeClassifierStage.tensorShape,
                       "The released model must expose the documented tensor input")
        let source = try XCTUnwrap(CIImage(contentsOf: URL(fileURLWithPath: imagePath)))
        let scale = min(1, 1000 / max(source.extent.width, source.extent.height))
        let image = source.transformed(by: .init(scaleX: scale, y: scale))
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, Int(image.extent.width), Int(image.extent.height),
                                           kCVPixelFormatType_32BGRA, nil, &pixels), kCVReturnSuccess)
        let buffer = try XCTUnwrap(pixels)
        CIContext().render(image, to: buffer)
        let input = FramePacketLike(pixelBuffer: buffer)
        let box = NormalizedBox(x: 0, y: 0, width: 1, height: 1)
        let tensor = try XCTUnwrap(VehicleTypeClassifierStage.tensor(input, box: box))
        let logits = try VehicleTypeClassifierStage.logits(model, tensor: tensor)
        XCTAssertEqual(logits.count, 10, "The released tensor classifier must actually execute")
        XCTAssertTrue(logits.values.allSatisfy(\.isFinite))
        let expected = VehicleTypeClassifierStage.bodyType(logits: logits)
        let context = AnalysisContext(models: ["vehicle-type-classification": model])
        let actual = await VehicleTypeClassifierStage().classify(input, box: box, context: context)
        XCTAssertEqual(actual, expected, "The shared stage must use the shared threshold and label mapping")
    }
}
