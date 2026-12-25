import Foundation
import GaeaPluginKit
import GaeaProtocol
import GEMXPlugin
import MLXGEMX
import MLXServeCore
import MLXToolKit

// gem-x-inproc: the reference a run through Gaea is compared against. It runs the plugin's package, configuration, request
// and answer through MLXServeEngine in-process, and prints one line of JSON a video.
//
//   gem-x-inproc --models-root <dir> --out <dir> [--params '{"fov_x_deg":35}'] video.mp4 …
//
// It writes <out>/<video's name>/motion.vrma and contacts.json. The params are the job's, by MES Motion's names.
setenv("MLX_ENABLE_TF32", "0", 1)

var args = Array(CommandLine.arguments.dropFirst())
@MainActor func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    defer { args.removeSubrange(i...(i + 1)) }
    return args[i + 1]
}
guard let root = option("--models-root"), let out = option("--out") else { fatalError("gem-x-inproc needs --models-root and --out") }
let params = try JSONDecoder().decode([String: JSONValue].self, from: Data((option("--params") ?? "{}").utf8))

let engine = MLXServeEngine(workerBudget: WorkerBudget(ceilingBytes: 64_000_000_000, wiresWeights: false)), id = PackageID(modelID)
await engine.useModelStore(ModelStore(root: URL(fileURLWithPath: root, isDirectory: true)))
_ = try await engine.register(GEMXPackage.registration, configuration: configuration(), id: id)
_ = try await engine.prepare(.motionCapture, package: id)
for path in args {
    let url = URL(fileURLWithPath: path), name = url.deletingPathExtension().lastPathComponent, start = Date()
    let folder = URL(fileURLWithPath: out).appending(path: name)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var line: [String: JSONValue] = ["video": .string(name)]
    do {
        let mapped = try MotionCaptures.request(video: Data(contentsOf: url, options: .mappedIfSafe), params: params)
        guard let response = try await engine.run(mapped.request, package: id) as? MotionCaptureResponse else { fatalError("no motion") }
        let result = try MotionCaptures.result(response, for: mapped, controls: GEMXPackage.controls, outputDir: folder)
        line["effective"] = .object(result.effective)
        line["warnings"] = .array(result.warnings.map { .string($0.code) })
    } catch { line["error"] = .string("\(error)") }
    line["seconds"] = .double((Date().timeIntervalSince(start) * 1000).rounded() / 1000)
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    print(String(decoding: try encoder.encode(line), as: UTF8.self))
}
