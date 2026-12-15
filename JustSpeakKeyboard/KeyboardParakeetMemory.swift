#if IOS_KEYBOARD_WEB_CAPTURE
import CoreML
import Darwin
import FluidAudio
import Foundation

/// The keyboard's limit is independent of device RAM. Measure the process at
/// each decision, since iOS can change its allocation between keyboard opens.
@available(iOS 26, *)
enum KeyboardParakeetMemory {
    private static let mebibyte = 1_048_576

    static var hasLoadHeadroom: Bool {
        let free = KeyboardMemoryBudget.availableBytes
        guard free >= KeyboardMemoryBudget.neuralEngineModelMinimumBytes,
              let footprint = SystemInfo.currentPhysicalFootprintBytes() else { return false }
        return footprint + UInt64(free) >= UInt64(128 * mebibyte)
    }

    static func checkRecording(seconds: Double) throws {
        // Leave room for a single 15 s prediction, plus two copies of the
        // downsampled float samples in case the WAV needs conversion.
        let required = KeyboardMemoryBudget.directCaptureMinimumBytes + Int(ceil(seconds)) * 131_072
        guard KeyboardMemoryBudget.availableBytes >= required else { throw KeyboardParakeetError.memory }
    }

    static func checkDevice(in directory: URL) async throws {
        let available = MLModel.availableComputeDevices.contains { device in
            if case .neuralEngine = device { return true }
            return false
        }
        guard available else { throw KeyboardParakeetError.accelerator }
        // cpuAndNeuralEngine still permits a CPU-only encoder. iOS 26
        // can omit neural memory accounting, so verify placement before
        // loading the weights to avoid holding both the plan and the model.
        if #unavailable(iOS 27, macOS 27) {
            let url = directory.appendingPathComponent(ModelNames.ASR.encoderFile)
            let configuration = MLModelConfiguration()
            configuration.computeUnits = .cpuAndNeuralEngine
            let plan = try await MLComputePlan.load(contentsOf: url, configuration: configuration)
            guard case .program(let program) = plan.modelStructure,
                  let operations = program.functions["main"]?.block.operations else {
                throw KeyboardParakeetError.accelerator
            }
            var neural = 0.0
            var total = 0.0
            for operation in operations {
                let weight = plan.estimatedCost(of: operation)?.weight ?? 0
                total += weight
                if case .neuralEngine = plan.deviceUsage(for: operation)?.preferred {
                    neural += weight
                }
            }
            guard total > 0, neural >= total * 0.95 else { throw KeyboardParakeetError.accelerator }
        }
    }

    static func checkLoadedEncoder() throws {
        if #available(iOS 27, macOS 27, *) {
            // Both supported encoders have ~425 MiB of weights. The much
            // smaller decoder and joint alone cannot satisfy this test.
            guard neuralBytes >= 300 * mebibyte else { throw KeyboardParakeetError.accelerator }
        }
    }

    private static var neuralBytes: Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { words in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), words, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.ledger_tag_neural_nofootprint) : 0
    }
}
#endif
