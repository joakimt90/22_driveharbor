import SwiftUI
import AppKit

@main
struct DriveHarborApp: App {
    @NSApplicationDelegateAdaptor(HarborDelegate.self) var delegate
    @StateObject private var store = HarborStore()
    var body: some Scene {
        MenuBarExtra { HarborPanel(store: store).onAppear { delegate.store = store } }
            label: { MenuDriveLabel(store: store) }
            .menuBarExtraStyle(.window)
    }
}

final class HarborDelegate: NSObject, NSApplicationDelegate {
    weak var store: HarborStore?
    private var previewWindow: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(CommandLine.arguments.contains("--preview") ? .regular : .accessory)
        if CommandLine.arguments.contains("--preview") {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 432, height: 630), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Drive Harbor · Preview"
            window.contentView = NSHostingView(rootView: HarborPanel(store: HarborStore()))
            window.center(); window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true); previewWindow = window
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store?.busy == true || store?.diskOperation == true {
            let alert = NSAlert(); alert.messageText = "Work is still active"
            alert.informativeText = "Pause the queue and wait for the checkpoint, or wait for the drive operation to finish, then quit."
            alert.runModal(); return .terminateCancel
        }
        return .terminateNow
    }
}
