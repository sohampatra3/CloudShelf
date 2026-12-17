import AppKit
import Darwin

struct Disk {
    var total: Int64 = 0
    var free: Int64 = 0
    var used: Int64 { max(0, total - free) }
    static func read(_ url: URL = home) -> Disk {
        var s = statfs()
        guard statfs(url.path,&s) == 0 else { return Disk() }
        return Disk(total: Int64(s.f_blocks) * Int64(s.f_bsize), free: Int64(s.f_bavail) * Int64(s.f_bsize))
    }
}
struct Memory {
    var total = Int64(ProcessInfo.processInfo.physicalMemory)
    var used: Int64 = 0
    var wired: Int64 = 0
    var compressed: Int64 = 0
    var cached: Int64 = 0
    var swap: Int64 = 0
    var pressure = "Unknown"
    static func read() -> Memory {
        var m = Memory()
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_,host) }
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if status == KERN_SUCCESS {
            let page = Int64(vm_kernel_page_size)
            m.wired = Int64(stats.wire_count) * page
            m.compressed = Int64(stats.compressor_page_count) * page
            m.cached = max(0, Int64(stats.external_page_count) + Int64(stats.purgeable_count) - Int64(stats.speculative_count)) * page
            m.used = max(0, m.total - Int64(stats.free_count) * page - m.cached)
        }
        var swap = xsw_usage()
        var size = MemoryLayout.size(ofValue: swap)
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 { m.swap = Int64(swap.xsu_used) }
        var level: Int32 = 0
        size = MemoryLayout.size(ofValue: level)
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            m.pressure = [1:"Normal",2:"Elevated",4:"Critical"][level] ?? "Unknown"
        }
        return m
    }
}
struct Running: Identifiable {
    let app: NSRunningApplication
    let size: Int64
    var id: pid_t { app.processIdentifier }
    var name: String { app.localizedName ?? "Application" }
    static func read() -> [Running] {
        NSWorkspace.shared.runningApplications.compactMap { a -> Running? in
            guard a.activationPolicy == .regular, !a.isTerminated else { return nil }
            var usage = rusage_info_v2()
            let rc = withUnsafeMutablePointer(to: &usage) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                    proc_pid_rusage(a.processIdentifier, RUSAGE_INFO_V2, $0)
                }
            }
            return Running(app: a, size: rc == 0 ? Int64(usage.ri_phys_footprint) : 0)
        }.sorted { $0.size > $1.size }
    }
}
