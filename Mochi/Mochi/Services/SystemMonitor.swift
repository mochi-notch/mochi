import Combine
import Darwin
import Foundation

/// CPU and memory use from the Mac's own counters, sampled once a second
/// and only while the System view is open.
@MainActor
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()

    nonisolated static let sampleCount = 60

    /// Fraction of all CPU cores busy, oldest first (0...1).
    @Published private(set) var cpuHistory: [Double] = []
    /// Fraction of physical memory in use, oldest first (0...1).
    @Published private(set) var memoryHistory: [Double] = []
    @Published private(set) var memoryUsedBytes: UInt64 = 0
    let memoryTotalBytes = ProcessInfo.processInfo.physicalMemory
    let coreCount = ProcessInfo.processInfo.activeProcessorCount

    private var timer: Timer?
    private var previousTicks: CPUTicks?
    private var users = 0

    /// Starts sampling; balanced by `stop()`.
    func start() {
        users += 1
        guard timer == nil else { return }
        previousTicks = Self.readCPUTicks()
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.invalidate()
        timer = nil
    }

    var cpuNow: Double { cpuHistory.last ?? 0 }
    var memoryNow: Double { memoryHistory.last ?? 0 }

    private func sample() {
        if let ticks = Self.readCPUTicks() {
            if let previousTicks {
                cpuHistory = Self.appending(Self.cpuUsage(from: previousTicks, to: ticks), to: cpuHistory)
            }
            previousTicks = ticks
        }
        if let used = Self.readMemoryUsed() {
            memoryUsedBytes = used
            let fraction = memoryTotalBytes > 0 ? Double(used) / Double(memoryTotalBytes) : 0
            memoryHistory = Self.appending(min(1, fraction), to: memoryHistory)
        }
    }

    nonisolated static func appending(_ value: Double, to history: [Double]) -> [Double] {
        Array((history + [value]).suffix(sampleCount))
    }

    // MARK: CPU

    struct CPUTicks: Equatable {
        var user: UInt64
        var system: UInt64
        var idle: UInt64
        var nice: UInt64
    }

    nonisolated static func cpuUsage(from old: CPUTicks, to new: CPUTicks) -> Double {
        let busy = Double((new.user &- old.user) + (new.system &- old.system) + (new.nice &- old.nice))
        let total = busy + Double(new.idle &- old.idle)
        guard total > 0 else { return 0 }
        return min(1, max(0, busy / total))
    }

    nonisolated static func readCPUTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUTicks(
            user: UInt64(info.cpu_ticks.0),
            system: UInt64(info.cpu_ticks.1),
            idle: UInt64(info.cpu_ticks.2),
            nice: UInt64(info.cpu_ticks.3)
        )
    }

    // MARK: Memory

    /// "Used" the way Activity Monitor counts it: app memory, wired and compressed.
    nonisolated static func readMemoryUsed() -> UInt64? {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let pageSize = UInt64(vm_kernel_page_size)
        let appPages = UInt64(stats.internal_page_count) &- UInt64(stats.purgeable_count)
        let pages = appPages + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return pages * pageSize
    }

    nonisolated static func formatGigabytes(_ bytes: UInt64) -> String {
        String(format: "%.1f GB", Double(bytes) / 1_073_741_824)
    }
}
