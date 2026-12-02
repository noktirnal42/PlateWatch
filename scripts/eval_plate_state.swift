// Evaluates a trained plate-state (design) classifier on plate crops.
// Usage: swiftc -O scripts/eval_plate_state.swift -o /tmp/eval_plate_state
//        /tmp/eval_plate_state <model.mlmodel> <test dir with class subdirs> [--confusion]
import CoreImage
import CoreML
import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("usage: eval_plate_state <model.mlmodel> <test dir> [--confusion]")
    exit(2)
}
let modelPath = args[1]
let testDir = URL(fileURLWithPath: args[2])
let showConfusion = args.contains("--confusion")

print("testDir: \(testDir.path)")
print("exists: \(FileManager.default.fileExists(atPath: testDir.path))")

let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: modelPath))
let model = try MLModel(contentsOf: compiled)

var correct = 0, total = 0
var perClassCorrect: [String: Int] = [:]
var perClassTotal: [String: Int] = [:]
var confusion: [String: [String: Int]] = [:]

let dirContents = try FileManager.default.contentsOfDirectory(atPath: testDir.path).sorted()
print("Dir contents: \(dirContents)")

for cls in dirContents {
    let clsDir = testDir.appendingPathComponent(cls)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: clsDir.path, isDirectory: &isDir), isDir.boolValue else { 
        print("\(cls) is not a directory")
        continue 
    }
    print("Processing class: \(cls)")
    let fileContents = try FileManager.default.contentsOfDirectory(atPath: clsDir.path).sorted()
    print("  Files: \(fileContents)")
    for f in fileContents
        where ["jpg","jpeg","png"].contains((f as NSString).pathExtension.lowercased()) {
        let url = clsDir.appendingPathComponent(f)
        print("Processing: \(cls)/\(f)")
        guard let pixelBuffer = try? pixelBuffer(from: url) else { 
            print("  -> failed to create pixel buffer")
            continue 
        }
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: pixelBuffer)])
        let output = try model.prediction(from: input)
        guard let probs = output.featureValue(for: "targetProbability")?.dictionaryValue as? [String: Double] else { 
            print("  -> no targetProbability feature")
            continue 
        }
        let sorted = probs.sorted { $0.value > $1.value }
        print("  Top-3: \(sorted.prefix(3).map { "\($0.key)=\(String(format: "%.2f", $0.value))" }.joined(separator: ", "))")
        let predicted = sorted.first?.key ?? ""
        total += 1
        perClassTotal[cls, default: 0] += 1
        if predicted == cls { correct += 1; perClassCorrect[cls, default: 0] += 1 }
        confusion[cls, default: [:]][predicted, default: 0] += 1
    }
}

print("Overall: \(correct)/\(total) = \(String(format: "%.1f%%", Double(correct)/Double(total)*100))")
for cls in perClassTotal.keys.sorted() {
    let c = perClassCorrect[cls] ?? 0
    let t = perClassTotal[cls] ?? 0
    if t > 0 { print("  \(cls.padding(toLength: 20, withPad: " ", startingAt: 0)) \(c)/\(t) = \(String(format: "%.1f%%", Double(c)/Double(t)*100))") }
}

if showConfusion {
    print("\nConfusion matrix (rows=true, cols=predicted):")
    let classes = confusion.keys.sorted()
    print("     " + classes.map { $0.prefix(4).padding(toLength: 5, withPad: " ", startingAt: 0) }.joined())
    for trueCls in classes {
        var row = trueCls.prefix(4).padding(toLength: 5, withPad: " ", startingAt: 0)
        for predCls in classes {
            row += " \(confusion[trueCls]?[predCls] ?? 0)".padding(toLength: 5, withPad: " ", startingAt: 0)
        }
        print(row)
    }
}

func pixelBuffer(from url: URL) throws -> CVPixelBuffer {
    let ci = CIImage(contentsOf: url)!
    let ctx = CIContext()
    var pb: CVPixelBuffer?
    let attrs = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
    CVPixelBufferCreate(kCFAllocatorDefault, Int(ci.extent.width), Int(ci.extent.height), kCVPixelFormatType_32BGRA, attrs, &pb)
    guard let buffer = pb else { throw NSError(domain: "eval", code: 1) }
    ctx.render(ci, to: buffer)
    return buffer
}