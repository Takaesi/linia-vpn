import AppKit
import SwiftUI

@main
struct LiniaApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor(TerminationHandler.self) private var termination

    var body: some Scene {
        Window("Линия VPN", id: "main") {
            RootView(model: model)
                .onAppear { termination.model = model }
                .task { await model.load() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 860, height: 554)
        .windowResizability(.contentMinSize)
    }
}

@MainActor
final class TerminationHandler: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.active else { return .terminateNow }
        Task {
            await model.disconnect()
            sender.reply(toApplicationShouldTerminate: !model.active)
        }
        return .terminateLater
    }
}
