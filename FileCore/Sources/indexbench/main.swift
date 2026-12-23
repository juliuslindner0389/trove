import FileCore
import Foundation

// Usage: indexbench <folder> [query ...]
// The first run scans the folder and saves the index beside the program, later runs open the saved one.
setvbuf(stdout, nil, _IOLBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
guard let root = arguments.first else { print("usage: indexbench <folder> [query ...]"); exit(1) }

/// Memory that belongs to this process alone, now and at most, and the processor time so far.
func used() -> String {
    var info = rusage_info_v4()
    withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { _ = proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }
    var clock = mach_timebase_info()
    mach_timebase_info(&clock)
    let seconds = Double(info.ri_user_time + info.ri_system_time) * Double(clock.numer) / Double(clock.denom) / 1e9
    return "\(info.ri_phys_footprint >> 20) MB, at most \(info.ri_lifetime_max_phys_footprint >> 20) MB, \(String(format: "%.2f", seconds)) s of processor time"
}
func milliseconds(since start: DispatchTime) -> Double { Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6 }

let saved = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("indexbench.index")
let index = FileIndex(.init(root: root, snapshotURL: saved, exclusions: .standard(fullAccess: false)))
let begin = DispatchTime.now()
index.start()
while index.status.isScanning || index.status.itemCount < 2 { usleep(500) }
print("ready after \(Int(milliseconds(since: begin))) ms: \(used())")
index.refresh(root) // waits for the index to be saved
let status = index.status
print("\(status.itemCount) items, \(status.lastScanSeconds.map { String(format: "scanned in %.2f s, ", $0) } ?? "")\(status.unreadableFolders) unreadable folders: \(used())")
for text in arguments.dropFirst() {
    let query = SearchQuery(parsing: text)
    var times: [Double] = [], results = SearchResults()
    for _ in 0..<10 {
        let start = DispatchTime.now()
        results = index.search(query)
        times.append(milliseconds(since: start))
    }
    print("\n\"\(text)\": \(results.total)\(results.isApproximate ? " similar" : "") in \(String(format: "%.1f", times.sorted()[5])) ms (median), first \(String(format: "%.1f", times[0])) ms")
    for hit in results.hits.prefix(4) { print("  \(hit.score)  \(hit.path)") }
}
print("\nafter searching: \(used())")
