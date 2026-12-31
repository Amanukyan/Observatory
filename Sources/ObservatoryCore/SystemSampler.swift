import Darwin
import Foundation

public enum Pressure: Int, Sendable, Comparable, Codable {
    case normal = 1, warning = 2, critical = 4
    public static func < (a: Pressure, b: Pressure) -> Bool { a.rawValue < b.rawValue }
}

public struct SystemSnapshot: Sendable, Equatable {
    public var date = Date()
    public var cpu: Double = 0
    /// Processor use needs two readings. False until there are two.
    public var hasCPU = false
    public var cores = ProcessInfo.processInfo.activeProcessorCount
    public var load: Double = 0
    public var memoryTotal = ProcessInfo.processInfo.physicalMemory
    public var memoryUsed: UInt64 = 0
    public var compressed: UInt64 = 0
    public var pressure = Pressure.normal
    public var swapUsed: UInt64 = 0
    public var swapTotal: UInt64 = 0
    public var diskTotal: Int64 = 0
    public var diskFree: Int64 = 0
    public var thermal = 0
    public var uptime: TimeInterval = 0
    public init() {}
    public var memoryFraction: Double { memoryTotal == 0 ? 0 : min(1, Double(memoryUsed) / Double(memoryTotal)) }
    public var diskFraction: Double { diskTotal == 0 ? 0 : Double(diskTotal - diskFree) / Double(diskTotal) }
}

public final class SystemSampler {
    private var last: (busy: UInt64, total: UInt64)?
    public init() {}

    public func sample() -> SystemSnapshot {
        var s = SystemSnapshot()
        var info = host_cpu_load_info(), count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / 4)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) } }
        let t = info.cpu_ticks, busy = UInt64(t.0) + UInt64(t.1) + UInt64(t.3), total = busy + UInt64(t.2)
        if let l = last, total > l.total { s.cpu = Double(busy &- l.busy) / Double(total - l.total); s.hasCPU = true }
        last = (busy, total)

        var vm = vm_statistics64(), vc = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / 4)
        _ = withUnsafeMutablePointer(to: &vm) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(vc)) { host_statistics64(host, HOST_VM_INFO64, $0, &vc) } }
        let page = UInt64(getpagesize())
        // The figure Activity Monitor calls "Memory Used": app + wired + compressed.
        let app = UInt64(vm.internal_page_count) &- UInt64(vm.purgeable_count)
        s.compressed = UInt64(vm.compressor_page_count) * page
        s.memoryUsed = (app + UInt64(vm.wire_count)) * page + s.compressed

        var swap = xsw_usage(), sz = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &sz, nil, 0) == 0 { s.swapUsed = swap.xsu_used; s.swapTotal = swap.xsu_total }
        var level: Int32 = 1
        sz = 4
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &sz, nil, 0) == 0 { s.pressure = Pressure(rawValue: Int(level)) ?? .normal }
        var avg = [0.0, 0, 0]
        getloadavg(&avg, 3)
        s.load = avg[0]
        var fs = statfs()
        if statfs("/System/Volumes/Data", &fs) == 0 {
            s.diskTotal = Int64(fs.f_blocks) * Int64(fs.f_bsize)
            s.diskFree = Int64(fs.f_bavail) * Int64(fs.f_bsize)
        }
        s.thermal = ProcessInfo.processInfo.thermalState.rawValue
        var boot = timeval()
        sz = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &sz, nil, 0) == 0 { s.uptime = Date().timeIntervalSince1970 - Double(boot.tv_sec) }
        return s
    }
}
