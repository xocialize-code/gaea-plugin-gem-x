import GaeaPluginKit
import GaeaProtocol
import MLXGEMX
import MLXToolKit

// gaea-plugin-gem-x: NVIDIA's GEM-X (mlx-gemx-swift) on MES Motion 0.1's motion.capture: up to 60 seconds of a video of
// one person, filmed by a camera that stands still, to the motion of their body as a VRM Animation (.vrma).
//
// - One model, one lane (fp16: the two image encoders run in 16 bits, the rest in 32). Apple's Vision finds the person,
//   GEM-X's 2D-point model follows them, its pose model reads each frame, and its motion model makes the motion.
// - Weights: NVIDIA's four files (7.1 GB) from NVIDIA's own page at one fixed version, never a mirror. The worker checks
//   and converts them on the user's Mac (3.7 GB beside the download) by a reader that runs no pickle code.
// - What it doesn't do: fingers, a face, a camera that moves (somebody standing still then drifts in the clip), more than
//   one person at a time, and shots after a cut: it says `cut_found` and doesn't start afresh.
// - The request, the answer, the files and the warnings go through GaeaPluginKit's MotionCaptures.

public let modelID = "gem-x", modelTitle = "GEM-X"

/// The lane's package configuration (the engine stamps the models root).
public func configuration() -> GEMXConfiguration { GEMXConfiguration() }

/// The package's stages under Motion's names, with their share of a run: a minute of 1080p spends 6.1, 47.5, 25.6 and
/// 0.9 s in them, and clips of 2.5 and 5 s the same shares within two in a hundred (M5 Max, 2026-12-25). So a job has one
/// bar from 0 to 1.
public let stages = RunStages([.init("track", time: 7.5), .init("points", time: 59.5), .init("features", time: 32), .init("motion", time: 1)])

/// The lenses GEM-X works with, in degrees from side to side. MES allows any angle between 0 and 180.
public let lenses = 1.0 ... 170

/// A lens outside them, refused by the request's own name for it.
func refuse(_ params: [String: JSONValue]) throws {
    guard let lens = params["fov_x_deg"]?.doubleValue, !lenses.contains(lens) else { return }
    throw GPPError(.invalidRequest, "fov_x_deg is \(lens); it works with 1 to 170 degrees.", detail: ["mes_code": "out_of_limits", "param": "fov_x_deg"])
}

let capture = EngineOperation(MotionCaptures.operation, stages: stages, perform: { job, session in
    try refuse(job.params)
    let mapped = try MotionCaptures.request(job)
    let answer: any CapabilityResponse
    do { answer = try await session.run(mapped.request) } catch PackageError.unsupportedRequestFeature(let why) {
        // Gaea puts the model's name before a refusal, and the package has put it there already.
        throw GPPError(.invalidRequest, why.hasPrefix("GEM-X: ") ? String(why.dropFirst(7)) : why)
    }
    guard let response = answer as? MotionCaptureResponse else { throw GPPError(.modelError, "GEM-X returned no motion.") }
    return try MotionCaptures.result(response, for: mapped, controls: GEMXPackage.controls, outputDir: session.outputDir)
})

// MARK: - The terms

/// What each clip carries in its `asset.copyright` (Gaea writes it there, and puts the full stop after it).
public let attribution = "Licensed by NVIDIA Corporation under the NVIDIA Open Model License. Built with DINOv3"

/// Three sets of terms may bind who uses the weights: NVIDIA's, Meta's DINOv3 License (both image models are
/// further-trained versions of it), and Meta's SAM License (GEM-X's image models may come through SAM 3D Body; NVIDIA
/// doesn't say, so its limits are kept to). The operator accepts them before the model runs (`accepted_required`, which
/// makes the offer opt-in), and so does each client's user (`user_accept_required`).
public let licenseNotice = "GEM-X is licensed by NVIDIA Corporation under the NVIDIA Open Model License: commercial use is allowed. "
    + "Built with DINOv3: its image models are further-trained versions of Meta's DINOv3, under the DINOv3 License "
    + "(ai.meta.com/resources/models-and-libraries/dinov3-license). They may also come from Meta's SAM 3D Body, which NVIDIA "
    + "doesn't state, so keep to the SAM License as well: not for military or warfare purposes, nuclear industries or "
    + "applications, espionage, or the development or use of guns or illegal weapons. The weights are fetched from NVIDIA's own page and converted on this Mac, never passed on."

public let license: JSONValue = [
    "spdx": .string(SPDXLicense.nvidiaOpenModel.identifier), "commercial_use": true, "accepted_required": true,
    "user_accept_required": true,
    "terms_url": "https://www.nvidia.com/en-us/agreements/enterprise-software/nvidia-open-model-license/",
    "attribution": .string(attribution), "notice": .string(licenseNotice),
]

// MARK: - The plugin

public let offer = PluginManifest.Offer(
    operation: MotionCaptures.operation, profile: MotionCaptures.profile,
    model: [
        "id": .string(modelID), "title": .string(modelTitle), "license": license,
        "memory_class": "medium", "speed_class": "standard", "quality_tiers": ["standard", "best"],
        "notes": .string("The body motion of one person, without fingers or a face. One shot, filmed by a camera that stands "
            + "still, with the whole person in view. About 1.3 s for each second of video on an M5 Max. Somebody sitting on "
            + "the floor comes out about 10 cm too high."),
        "supports": MotionCaptures.supports(GEMXPackage.controls),
        "limits": MotionCaptures.limits(GEMXPackage.controls),
    ])

let model = ModelDefinition.engine(
    GEMXPackage.self, id: modelID, title: modelTitle,
    lanes: [LaneDefinition(id: "fp16", default: true, configuration: configuration())], operations: [capture])

public let gemxPlugin = GaeaPluginDefinition(
    id: "com.xocialize.gaea.gem-x", version: "0.1.0", minGaea: "1.18.0", team: "CFZS6RXUCP",
    repo: "https://github.com/xocialize-code/gaea-plugin-gem-x", title: "GEM-X",
    summary: "NVIDIA's GEM-X: the body motion of one person in a video, up to 60 seconds, as a VRM Animation clip (MES "
        + "motion.capture). Built with DINOv3. Off until you turn it on and accept its terms.",
    license: "Apache-2.0", executable: "gaea-gem-x-worker",
    models: [model], offers: [offer])
