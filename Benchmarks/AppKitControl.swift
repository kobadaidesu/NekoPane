import AppKit
import Darwin

enum Mode: String {
    case bare = "--measure-bare"
    case status = "--measure-status"
    case idle = "--measure-idle"
}

@MainActor
final class Control: NSObject, NSApplicationDelegate {
    private let mode: Mode
    private let marker: URL
    private var status: NSStatusItem?
    private var panel: NSPanel?
    private var stop: DispatchSourceSignal?

    init(mode: Mode, marker: URL) {
        self.mode = mode
        self.marker = marker
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if mode != .bare {
            status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            status?.button?.title = "•"
        }
        if mode == .idle {
            let window = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 652, height: 64),
                styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.isRestorable = false
            window.isFloatingPanel = true
            let editor = NSTextView(usingTextLayoutManager: true)
            window.contentView = editor
            guard !window.isVisible, editor.textLayoutManager != nil else { exit(1) }
            panel = window
        }

        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.panel?.close()
                if let item = self?.status { NSStatusBar.system.removeStatusItem(item) }
                exit(0)
            }
        }
        stop = source
        source.resume()

        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS, info.phys_footprint > 0 else { exit(1) }
        let state: [String: Any] = [
            "pid": getpid(), "ready": true, "footprintBytes": info.phys_footprint, "streamedCharacters": 0,
        ]
        do {
            try JSONSerialization.data(withJSONObject: state).write(to: marker, options: .atomic)
        } catch { exit(1) }
    }
}

guard CommandLine.arguments.count == 3, let mode = Mode(rawValue: CommandLine.arguments[1]) else { exit(2) }
let marker = URL(fileURLWithPath: CommandLine.arguments[2])

let app = NSApplication.shared
guard app.setActivationPolicy(.accessory) else { exit(1) }
let control = Control(mode: mode, marker: marker)
app.delegate = control
withExtendedLifetime(control) { app.run() }
