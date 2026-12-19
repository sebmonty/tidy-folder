import SwiftUI

@main
struct TidyFolderApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var storage = StorageVolumeModel()

    var body: some Scene {
        WindowGroup("Tidy Folder") {
            ContentView()
                .environmentObject(model)
                .environmentObject(storage)
                .frame(minWidth: 1180, minHeight: 760)
        }
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Choose Folder...") {
                    model.chooseFolder()
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("Scan") {
                    model.scanSelectedFolder()
                }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(model.selectedRoot == nil || model.isScanning)
            }
        }
    }
}
