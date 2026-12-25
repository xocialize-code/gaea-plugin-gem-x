import Foundation
@testable import GEMXPlugin
@testable import GaeaPluginKit
import GaeaProtocol
import MLXGEMX
import MLXToolKit
import Testing

@Suite struct GEMXPluginTests {
    @Test func theOfferSaysWhatThePackageDoes() throws {
        let s = offer.model["supports"], l = offer.model["limits"]
        #expect(offer.operation == "motion.capture" && offer.profile == "motion" && offer.model["id"] == "gem-x")
        #expect(s?["subject"] == true && s?["fov"] == true && s?["contacts"] == true && s?["world_path"] == true && s?["cuts"] == true)
        #expect(s?["fingers"] == false && s?["camera"] == ["still"] && s?["deterministic"] == true && l?["max_duration_s"] == .double(60))
    }

    /// Off until the operator turns it on, and each user accepts too; all three sets of terms are named.
    @Test func theTermsComeWithTheOffer() throws {
        let terms = try #require(offer.model["license"]), notice = try #require(terms["notice"]?.stringValue)
        #expect(terms["spdx"] == "LicenseRef-NVIDIA-Open-Model" && terms["commercial_use"] == true)
        #expect(terms["accepted_required"] == true && terms["user_accept_required"] == true)
        for words in ["licensed by NVIDIA Corporation under the NVIDIA Open Model License", "Built with DINOv3", "SAM License"] { #expect(notice.contains(words)) }
        #expect(attribution.contains("Licensed by NVIDIA Corporation under the NVIDIA Open Model License") && attribution.contains("Built with DINOv3"))
    }

    /// The bar follows the package's four stages, in Motion's names, and never goes back.
    @Test func aRunIsOneBar() throws {
        #expect(stages.stages.map(\.name) == ["track", "points", "features", "motion"])
        #expect(abs(stages.stages.reduce(0) { $0 + $1.time } - 100) < 1e-9)
        var last = -1.0
        for s in 1...4 { for step in 0...1800 {
            let now = capture.progress(RunPhaseReport(phase: s == 4 ? .generate : .encode, step: step, totalSteps: 1800, stage: s, totalStages: 4))
            let f = try #require(now.fraction)
            #expect(f >= last && now.stage == stages.stages[s - 1].name)
            last = f
        } }
        #expect(abs(last - 1) < 1e-9)
    }

    @Test func aLensItCannotUseIsRefusedByName() throws {
        for fine in [1.0, 47, 170] { try refuse(["fov_x_deg": .double(fine)]) }
        try refuse([:])
        for wrong in [0.5, 175] {
            let e = #expect(throws: GPPError.self) { try refuse(["fov_x_deg": .double(wrong)]) }
            #expect(e?.detail?["param"] == "fov_x_deg" && e?.detail?["mes_code"] == "out_of_limits")
        }
    }

    @Test func theManifestIsWhole() throws {
        #expect(gemxPlugin.minGaea == "1.18.0" && gemxPlugin.serves("motion.capture", model: "gem-x"))
        let lane = try #require(gemxPlugin.model("gem-x")?.defaultLane), resolved = try #require(gemxPlugin.model("gem-x")).resolved(lane)
        #expect(lane.id == "fp16" && resolved.quant == .fp16)
        #expect(resolved.weightSources.map(\.repo) == ["nvidia/GEM-X"] && resolved.weightSources.first?.matching?.count == 4)
    }
}
