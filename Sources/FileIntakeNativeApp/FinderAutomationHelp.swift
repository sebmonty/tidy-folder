import AppKit
import CoreServices
import SwiftUI

@MainActor
enum FinderAutomationSettings {
    static func open(using launch: (URL) -> Bool) -> Bool {
        let panes = [
            "com.apple.settings.PrivacySecurity.extension?Privacy_Automation",
            "com.apple.preference.security?Privacy_Automation",
            "com.apple.settings.PrivacySecurity.extension"
        ]
        return panes.contains { pane in
            guard let url = URL(string: "x-apple.systempreferences:" + pane) else { return false }
            return launch(url)
        }
    }

    // This API requests consent without sending the Finder event it describes.
    static func requestAccess() async -> String {
        #if FIXTURE_QA
        return "Fixture only. No Finder permission was requested."
        #else
        return await Task.detached(priority: .userInitiated) {
            let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
            return withExtendedLifetime(target) {
                guard let descriptor = target.aeDesc else { return "Finder is unavailable." }
                switch AEDeterminePermissionToAutomateTarget(descriptor, 0x666E6472, 0x656D7074, true) {
                case noErr: return "Finder access is allowed. Nothing has been emptied."
                case -1743, -1744: return "Access is not allowed. Check the Finder switch in Automation settings."
                case -600: return "Finder is not running. Open Finder and try requesting access again."
                default: return "macOS could not verify access. Check Automation settings."
                }
            }
        }.value
        #endif
    }
}

struct FinderAutomationHelp: View {
    var wasDenied = false
    let onClose: () -> Void
    @State private var response: String?
    @State private var requesting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Finder Automation", systemImage: "lock.shield").font(.title2.bold())
            if wasDenied {
                Text("Finder didn’t allow the request. Your Trash was not emptied.").fontWeight(.semibold)
            }
            Text("Tidy Folder needs permission to ask Finder to empty your Trash. This grants access to control Finder, not just this one command. You can turn it off again here.")
            Text("System Settings › Privacy & Security › Automation").font(.callout.weight(.medium))
            VStack(alignment: .leading, spacing: 8) {
                Label("Tidy Folder", systemImage: "chevron.down").fontWeight(.semibold)
                Divider()
                HStack {
                    Label("Finder", systemImage: "macwindow")
                    Spacer()
                    Text("On").foregroundStyle(.secondary)
                    Toggle("", isOn: .constant(true)).toggleStyle(.switch).labelsHidden()
                        .allowsHitTesting(false).accessibilityHidden(true)
                }.padding(.leading, 20)
            }
            .padding(12)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Example setting: expand Tidy Folder and turn Finder on.")
            Text("Example only. Change the switch in System Settings. If Tidy Folder isn’t listed, request access below. Opening Settings or granting access won’t empty the Trash.")
                .font(.callout).foregroundStyle(.secondary)
            if let response { Text(response).font(.callout).textSelection(.enabled) }
            HStack {
                Button("Done", action: onClose).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Request Access…") {
                    requesting = true
                    Task { @MainActor in
                        response = await FinderAutomationSettings.requestAccess()
                        requesting = false
                    }
                }.disabled(requesting)
                Button("Open Automation Settings") {
                    #if FIXTURE_QA
                    response = "Fixture only. Settings were not opened."
                    #else
                    if !FinderAutomationSettings.open(using: NSWorkspace.shared.open) {
                        response = "Open System Settings manually, then choose Privacy & Security › Automation."
                    }
                    #endif
                }.buttonStyle(.borderedProminent)
            }
        }
        .buttonStyle(.bordered)
        .padding(20)
        .frame(width: 455, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
