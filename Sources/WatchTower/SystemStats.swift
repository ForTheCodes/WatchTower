import Darwin
import Foundation

/// Whole-Mac CPU and memory use, sampled every 2 seconds.
@MainActor
final class SystemStats: ObservableObject {
    @Published private(set) var cpu: Double = 0           // 0...1
    @Published private(set) var memoryUsed: UInt64 = 0     // bytes, like Activity Monitor's "Memory Used"
    let memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory

    private let host = mach_host_self()
    private var pageSize: UInt64 = 16384
    private var lastTicks: (busy: UInt64, total: UInt64)?
    private var timer: Timer?

    func start() {
        var size: vm_size_t = 0
        if host_page_size(host, &size) == KERN_SUCCESS { pageSize = UInt64(size) }
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
    }

    private func sample() {
        sampleCPU()
        sampleMemory()
    }

    private func sampleCPU() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let host = self.host
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        let user = UInt64(info.cpu_ticks.0)
        let system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2)
        let nice = UInt64(info.cpu_ticks.3)
        let busy = user + system + nice
        let total = busy + idle

        if let last = lastTicks, total > last.total, busy >= last.busy {
            cpu = min(1, Double(busy - last.busy) / Double(total - last.total))
        }
        lastTicks = (busy, total)
    }

    private func sampleMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let host = self.host
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        // App memory (internal minus purgeable) + wired + compressed.
        let appPages = max(0, Int64(stats.internal_page_count) - Int64(stats.purgeable_count))
        let pages = appPages + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        memoryUsed = UInt64(pages) * pageSize
    }
}
