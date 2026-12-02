// Headless Create ML plate detector — docs/MODEL-TRAINING.md §4a, without the GUI.
//
// Usage: swiftc -O scripts/train_plate_detector.swift -o /tmp/train_plate_detector
//        /tmp/train_plate_detector <CreateML dir with train|validation|test> <out dir> [iterations] [ModelName]
// Writes <out>/<ModelName>.mlmodel (default PlateDetector) and <out>/report.txt. Works for any single- or multi-class box set. Weights are never committed.
import CreateML
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: train_plate_detector <dataset> <out> [iterations]"); exit(2) }
let dataset = URL(fileURLWithPath: args[1]), out = URL(fileURLWithPath: args[2])
let iterations = args.count > 3 ? Int(args[3]) ?? 2000 : 2000
let modelName = args.count > 4 ? args[4] : "PlateDetector"
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func source(_ name: String) -> MLObjectDetector.DataSource {
    .directoryWithImagesAndJsonAnnotation(at: dataset.appendingPathComponent(name))
}

let params = MLObjectDetector.ModelParameters(
    validation: .dataSource(source("validation")),
    batchSize: 32,
    maxIterations: iterations,
    gridSize: CGSize(width: 13, height: 13))
print("training \(iterations) iterations ...")
let detector = try MLObjectDetector(trainingData: source("train"), parameters: params,
                                annotationType: .boundingBox(units: .pixel, origin: .topLeft, anchor: .center))

let metrics = detector.evaluation(on: source("test"))
let report = "iterations \(iterations)\ntest mean average precision (IoU 0.5): \(metrics.meanAveragePrecision)\n"
    + "test metrics: \(metrics)\n"
print(report)
try report.write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
try detector.write(to: out.appendingPathComponent("\(modelName).mlmodel"),
                   metadata: .init(author: "PlateWatch", shortDescription: "\(modelName) trained on Open Images V7 (CC BY 2.0 photos)",
                                   license: "Trained by this project; training images CC BY 2.0, annotations CC BY 4.0",
                                   version: "0.3.0"))
print("wrote \(out.path)")
