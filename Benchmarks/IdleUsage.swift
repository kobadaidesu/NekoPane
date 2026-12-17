import Darwin
import Foundation

struct Failure: Error {
    let reason: String
    init(_ reason: String) { self.reason = reason }
}

struct Ready: Decodable {
    let pid: pid_t
    let ready: Bool
    let footprintBytes: UInt64
    let streamedCharacters: Int
}

struct Counters {
    let pid: pid_t
    let usage: rusage_info_v6
    let time: UInt64

    init(_ pid: pid_t) throws {
        self.pid = pid
        var info = rusage_info_v6()
        let start = mach_absolute_time()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V6, $0)
            }
        }
        time = start + (mach_absolute_time() - start) / 2
        guard result == 0, info.ri_proc_start_abstime > 0, info.ri_proc_exit_abstime == 0,
              info.ri_phys_footprint > 0, info.ri_user_time > 0 || info.ri_system_time > 0 else {
            throw Failure("Missing process counters from proc_pid_rusage")
        }
        usage = info
    }
}

struct Snapshot {
    let ui: Counters
    let codex: Counters?

    init(_ app: Process, combined: Bool) throws {
        guard app.isRunning else { throw Failure("App exited before sampling") }
        let pid = app.processIdentifier
        let server = try Self.child(of: pid, expected: combined)
        if let server { _ = try Self.child(of: server, expected: false) }
        ui = try Counters(pid)
        codex = try server.map(Counters.init)
    }

    private static func child(of pid: pid_t, expected: Bool) throws -> pid_t? {
        var children = [pid_t](repeating: 0, count: 2)
        let count = children.withUnsafeMutableBytes { buffer in
            errno = 0
            let result = proc_listchildpids(pid, buffer.baseAddress, Int32(buffer.count))
            return result == 0 && errno != 0 ? -1 : result
        }
        guard expected ? count == 1 && children[0] > 0 : count == 0 else {
            throw Failure("Could not verify expected process tree")
        }
        return expected ? children[0] : nil
    }
}

typealias Sample = [String: Double]

func delta(_ first: Counters, _ last: Counters, nsPerTick: Double) throws -> Sample {
    let a = first.usage, b = last.usage
    guard first.pid == last.pid, a.ri_proc_start_abstime == b.ri_proc_start_abstime,
          first.time < last.time, a.ri_user_time <= b.ri_user_time, a.ri_system_time <= b.ri_system_time,
          a.ri_interrupt_wkups <= b.ri_interrupt_wkups, a.ri_pkg_idle_wkups <= b.ri_pkg_idle_wkups else {
        throw Failure("Process identity changed or counters went backwards")
    }

    // XNU task_power_info_locked records both CPU times in Mach ticks.
    let wall = Double(last.time - first.time)
    let cpu = Double(b.ri_user_time - a.ri_user_time) + Double(b.ri_system_time - a.ri_system_time)
    let elapsed = wall * nsPerTick / 1e9
    let interrupts = Double(b.ri_interrupt_wkups - a.ri_interrupt_wkups)
    let package = Double(b.ri_pkg_idle_wkups - a.ri_pkg_idle_wkups)
    var row: Sample = [
        "seconds": elapsed, "cpu_ms": cpu * nsPerTick / 1e6, "cpu_pct": 100 * cpu / wall,
        "footprint_start_mb": Double(a.ri_phys_footprint) / 1e6, "footprint_end_mb": Double(b.ri_phys_footprint) / 1e6,
        "interrupt_wakeups": interrupts, "interrupt_wakeups_per_second": interrupts / elapsed,
        "package_idle_wakeups": package, "package_idle_wakeups_per_second": package / elapsed,
    ]
    if a.ri_energy_nj > 0, b.ri_energy_nj > a.ri_energy_nj, cpu > 0 {
        row["energy_nj"] = Double(b.ri_energy_nj - a.ri_energy_nj)
    }
    return row
}

func measure(_ app: Process, combined: Bool, seconds: Double) throws -> Sample {
    var scale = mach_timebase_info_data_t()
    guard mach_timebase_info(&scale) == KERN_SUCCESS, scale.denom > 0, scale.numer > 0 else {
        throw Failure("Unavailable Mach timebase")
    }
    let nsPerTick = Double(scale.numer) / Double(scale.denom)
    let first = try Snapshot(app, combined: combined)
    Thread.sleep(forTimeInterval: seconds)
    let last = try Snapshot(app, combined: combined)
    var row = try delta(first.ui, last.ui, nsPerTick: nsPerTick)
    if let start = first.codex, let end = last.codex {
        let child = try delta(start, end, nsPerTick: nsPerTick)
        for (key, value) in child { row["codex_" + key] = value }
        let gap = max(start.time - first.ui.time, end.time - last.ui.time)
        row["max_snapshot_gap_ms"] = Double(gap) * nsPerTick / 1e6
        for key in ["cpu_pct", "footprint_start_mb", "footprint_end_mb"] {
            guard let ui = row[key], let server = child[key] else { throw Failure("Incomplete pair") }
            row["pair_" + key] = ui + server
        }
    }
    return row
}

func trial(app: URL, mode: String, codex: String?, settle: Double, seconds: Double) throws -> Sample {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: folder) }
    let marker = folder.appendingPathComponent("ready.json")
    let process = Process()
    process.executableURL = app
    var arguments = ["--measure-" + mode, marker.path]
    if mode == "combined", let codex { arguments.append(codex) }
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()

    let sample = Result<Sample, Error> {
        let deadline = ProcessInfo.processInfo.systemUptime + 60
        while !FileManager.default.fileExists(atPath: marker.path) {
            guard process.isRunning, ProcessInfo.processInfo.systemUptime < deadline else {
                throw Failure("Diagnostic app did not become ready")
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        let ready = try JSONDecoder().decode(Ready.self, from: Data(contentsOf: marker))
        guard ready.ready, ready.pid == process.processIdentifier, ready.footprintBytes > 0,
              mode == "idle" ? ready.streamedCharacters == 0 : ready.streamedCharacters >= 100_000 else {
            throw Failure("Invalid readiness marker or incomplete synthetic answer")
        }
        Thread.sleep(forTimeInterval: settle)
        var row = try measure(process, combined: mode == "combined", seconds: seconds)
        row["footprint_ready_mb"] = Double(ready.footprintBytes) / 1e6
        return row
    }
    guard process.isRunning else { throw Failure("Diagnostic app exited unexpectedly") }
    process.terminate()
    let deadline = ProcessInfo.processInfo.systemUptime + 10
    while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval: 0.01)
    }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    process.waitUntilExit()
    guard process.terminationReason == .exit, process.terminationStatus == 0 else {
        throw Failure("Diagnostic app did not exit cleanly")
    }
    return try sample.get()
}

func summarize(_ rows: [Sample]) -> [String: Any] {
    var report: [String: Any] = [
        "below_0.5_pct": rows.compactMap { $0["cpu_pct"] }.filter { $0 < 0.5 }.count,
        "energy_nj": NSNull(), "energy_observations": rows.filter { $0["energy_nj"] != nil }.count,
    ]
    if rows[0]["pair_cpu_pct"] != nil {
        report["pair_below_0.5_pct"] = rows.compactMap { $0["pair_cpu_pct"] }.filter { $0 < 0.5 }.count
        report["codex_energy_nj"] = NSNull()
        report["codex_energy_observations"] = rows.filter { $0["codex_energy_nj"] != nil }.count
    }
    for key in rows[0].keys {
        let values = rows.compactMap { $0[key] }.sorted()
        let n = values.count
        guard n == rows.count else { continue }
        report[key] = [
            "n": n, "min": values[0], "max": values[n - 1],
            "p50": (values[(n - 1) / 2] + values[n / 2]) / 2, "p95": values[Int(ceil(Double(n) * 0.95)) - 1],
        ] as [String: Any]
    }
    return report
}

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    let usage = Failure("Usage: IdleUsage APP [--codex NATIVE_BINARY] [--runs 11] [--settle 8] [--seconds 20]")
    guard let executable = args.first, !args.count.isMultiple(of: 2) else { throw usage }
    var options = [String: String]()
    for i in stride(from: 1, to: args.count, by: 2) {
        guard ["--codex", "--runs", "--settle", "--seconds"].contains(args[i]),
              options[args[i]] == nil else { throw usage }
        options[args[i]] = args[i + 1]
    }
    guard let runs = Int(options["--runs"] ?? "11"), runs > 0,
          let settle = Double(options["--settle"] ?? "8"), settle.isFinite, settle >= 0,
          let seconds = Double(options["--seconds"] ?? "20"), seconds.isFinite, seconds > 0 else { throw usage }
    let app = URL(fileURLWithPath: executable)
    let codex = options["--codex"].map { URL(fileURLWithPath: $0).path }
    let modes = ["idle", "after-stream"] + (codex == nil ? [] : ["combined"])
    var groups = [String: [Sample]]()
    for index in 0..<runs {
        let offset = modes.count == 2 ? 0 : (index / 2) % modes.count
        var order = Array(modes[offset...] + modes[..<offset])
        if !index.isMultiple(of: 2) { order.reverse() }
        for mode in order {
            FileHandle.standardError.write(Data("Trial \(index + 1)/\(runs) \(mode)\n".utf8))
            let row = try trial(app: app, mode: mode, codex: codex, settle: settle, seconds: seconds)
            groups[mode, default: []].append(row)
        }
    }
    let report: [String: Any] = [
        "runs": runs, "settle_seconds": settle, "requested_seconds": seconds,
        "macOS": ProcessInfo.processInfo.operatingSystemVersionString,
        "scope": "UI by default, codex_ for its child, pair_ for sums per trial. CPU is percent of one core. MB is decimal.",
        "wakeups": "XNU interrupt and platform idle counters measure separate categories. Neither counts every wake.",
        "energy": "Task energy in nanojoules. Missing samples and null summaries mean unavailable.",
        "samples": groups, "summary": groups.mapValues(summarize),
    ]
    let json = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: json, as: UTF8.self))
}

do {
    try run()
} catch {
    let message = (error as? Failure)?.reason ?? "Could not run the diagnostic app or validate its marker"
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
