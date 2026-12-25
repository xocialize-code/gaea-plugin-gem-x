import Foundation
import GaeaPluginKit
import GEMXPlugin

// The plugin's worker: GEMXPlugin's definition over GPP (GaeaPluginKit). `--manifest <path>` writes manifest.json.
// GEM-X's accuracy was measured in exact 32-bit arithmetic: MLX reads its TF32 switch once per process, so it is set
// before anything runs.
setenv("MLX_ENABLE_TF32", "0", 1)
await GaeaPluginMain.run(gemxPlugin)
