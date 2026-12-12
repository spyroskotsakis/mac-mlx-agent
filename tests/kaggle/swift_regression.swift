// Regression harness — compiled together with the real ServerController.swift.
// Verifies backend resolution, ports, model-list separation, and dumps the
// client-config writer output for byte-identical comparison across versions.
import Foundation

func check(_ cond: Bool, _ label: String) {
    print((cond ? "PASS " : "FAIL ") + label)
    if !cond { exitCode = 1 }
}
var exitCode: Int32 = 0

// --- Backend enum (scenario 1/2 surface) ---
check(Backend.mlx.serverPort == 8080, "mlx port 8080")
check(Backend.omlx.serverPort == 8000, "omlx port 8000")
check(Backend.omlxM5.serverPort == 8000, "omlxM5 port 8000")
check(Backend.kaggle.serverPort == 8001, "kaggle port 8001")
check(!Backend.mlx.requiresAPIKey, "mlx key-less")
check(Backend.omlx.requiresAPIKey, "omlx requires key")
check(!Backend.kaggle.requiresAPIKey, "kaggle key-less local contract")
check(Backend.mlx.isLocal && Backend.omlx.isLocal && Backend.omlxM5.isLocal, "local backends isLocal")
check(!Backend.kaggle.isLocal, "kaggle not local")

// --- resolveBackend (scenario 1/2: fresh install + upgrade paths) ---
check(ServerController.resolveBackend(nil) == .mlx, "missing -> mlx")
check(ServerController.resolveBackend("") == .mlx, "empty -> mlx")
check(ServerController.resolveBackend("garbage") == .mlx, "invalid -> mlx")
check(ServerController.resolveBackend("mlx") == .mlx, "mlx stays mlx")
check(ServerController.resolveBackend("omlx") == .omlx, "omlx stays omlx")
check(ServerController.resolveBackend("kaggle") == .kaggle, "kaggle accepted, no downgrade")
let m5 = ServerController.resolveBackend("omlxM5")  // the app's persisted rawValue
if ServerController.isM5Chip && ServerController.isMacOS26_2OrLater {
    check(m5 == .omlxM5, "omlxM5 kept on M5+26.2")
} else {
    check(m5 == .omlx, "omlxM5 downgrades on non-M5 (this Mac)")
}
// CLI spelling "omlx-m5" is not a stored rawValue — resolves to .mlx exactly
// as in v1.35.1 (byte-identical legacy behavior, verified against the tag).
check(ServerController.resolveBackend("omlx-m5") == .mlx, "omlx-m5 (CLI spelling) -> mlx as in v1.35.1")

// --- model list separation (scenario: remote never local) ---
let models = ServerController.availableModels
check(models.count == 84, "84 local models (got \(models.count))")
check(!models.contains { $0.repoID.hasPrefix("Qwen/") }, "no upstream Qwen/ repos in availableModels")
check(models.first?.repoID == "mlx-community/Qwen3.5-35B-A3B-4bit", "default model unchanged")

// --- AUP disclosure (scenario 13 surface) ---
check(ServerController.kaggleAUPDisclosure.contains("Acceptable Use Policy"), "AUP disclosure names the AUP")
check(ServerController.kaggleAUPDisclosure.contains("external infrastructure") || ServerController.kaggleAUPDisclosure.contains("Google Kaggle"), "AUP disclosure states external processing")

// --- config writer dump (scenario 4: byte-identical local configs) ---
let server = ServerController()
server.backend = .mlx
server.port = 8080
server.bridgePort = 4001
print("===OPENCODE_CONFIG_BEGIN===")
print(server.openCodeConfigText)
print("===OPENCODE_CONFIG_END===")
print("===LITELLM_CONFIG_BEGIN===")
print(server.litellmConfigText)
print("===LITELLM_CONFIG_END===")

exit(exitCode)
