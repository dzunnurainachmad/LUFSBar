import AppKit
import Foundation

@main
@MainActor
final class LUFSBarAppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: MeterViewModel?
    private var statusBarController: StatusBarController?

    static func main() {
        let app = NSApplication.shared
        let delegate = LUFSBarAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let vm = MeterViewModel()
        let controller = StatusBarController(viewModel: vm)
        self.viewModel = vm
        self.statusBarController = controller

        // Start measuring immediately on launch
        vm.startMonitoring()
    }

    func applicationWillTerminate(_ notification: Notification) {
        viewModel?.stopMonitoring()
    }
}
