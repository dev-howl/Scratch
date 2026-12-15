import SwiftUI

@main
struct ScratchApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        Window("Scratch", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 900, minHeight: 660)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1060, height: 840)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { Task { await model.openProject() } }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save") { Task { await model.saveProject() } }.keyboardShortcut("s")
                Button("Save As…") { Task { await model.saveProject(saveAs: true) } }.keyboardShortcut("s", modifiers: [.command, .shift])
                Divider()
                Button("Export…") { model.openExport() }.keyboardShortcut("e")
            }
        }

        Settings {
            SettingsView().environment(model)
        }
    }
}
