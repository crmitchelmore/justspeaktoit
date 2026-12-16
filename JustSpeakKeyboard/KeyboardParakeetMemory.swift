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
        // Standalone Apple silicon probes peaked at ~70 MiB on a cold
        // TDT load. The pre-27 compute plan needs additional working space.
        let minimumFree: Int
        if #available(iOS 27, macOS 27, *) {
            minimumFree = 80 * mebibyte
        } else {
            minimumFree = 96 * mebibyte
        }
        let free = KeyboardMemoryBudget.availableBytes
        guard free >= minimumFree,
              let footprint = SystemInfo.currentPhysicalFootprintBytes() else { return false }
        // Leave room in the process limit for the keyboard, WebKit and live
        // Apple Speech alongside the loaded weights and first prediction.
        return footprint + UInt64(free) >= UInt64(125 * mebibyte)
    }

    static let windowSeconds: Double = 15

    static func checkRecording(seconds: Double) throws {
        // The disk-backed decoder keeps one window in memory. Reserve the
        // conversion buffers for that window even on a multi-minute take.
        let window = min(seconds, windowSeconds)
        let required = KeyboardMemoryBudget.directCaptureMinimumBytes + Int(ceil(window)) * 131_072
        guard KeyboardMemoryBudget.availableBytes >= required else { throw KeyboardParakeetError.memory }
    }

    /// Returns the pre-load Neural Engine footprint when the OS reports it.
    static func checkDevice(in directory: URL) async throws -> Int? {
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
            try Task.checkCancellation()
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
            // The plan can take several seconds. Recheck space for the
            // compiled weights and one prediction while Apple is recording.
            guard KeyboardMemoryBudget.availableBytes >= 40 * mebibyte else { throw KeyboardParakeetError.memory }
            return nil
        }
        guard let neuralBytes else { throw KeyboardParakeetError.accelerator }
        return neuralBytes
    }

    static func checkLoadedEncoder(baseline: Int?) throws {
        if #available(iOS 27, macOS 27, *) {
            // Both supported encoders have ~425 MiB of weights. Discount
            // any Neural Engine allocations already used by Apple Speech.
            guard let baseline, let neuralBytes, neuralBytes - baseline >= 300 * mebibyte else {
                throw KeyboardParakeetError.accelerator
            }
        }
    }

    static var encoderFootprint: Int? {
        if #available(iOS 27, macOS 27, *) { return neuralBytes }
        return nil
    }

    /// The Neural Engine ledger can lag behind cleanup. A new baseline
    /// that still includes the retired encoder would make a healthy swap
    /// look like a CPU load. Only wait in the detached retirement task.
    static func waitForEncoderRelease(from retiring: Int?) async {
        let minimumDrop = 300 * mebibyte
        guard let retiring, retiring >= minimumDrop else { return }
        for _ in 0..<40 {
            guard !Task.isCancelled, let current = encoderFootprint,
                  retiring - current < minimumDrop else { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }

    private static var neuralBytes: Int? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { words in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), words, &count)
            }
        }
        guard result == KERN_SUCCESS, info.ledger_tag_neural_nofootprint >= 0 else { return nil }
        return Int(info.ledger_tag_neural_nofootprint)
    }
}
#endif
