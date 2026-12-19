// swift scripts/sidebar_smoke.swift <PID of freshly launched Tidy Folder>
// Never starts a drive search or accepts the destructive confirmation.
import AppKit
import ApplicationServices

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, key as CFString, &value)
    return value
}

func find(_ element: AXUIElement, _ title: String, role: String?, depth: Int = 0) -> AXUIElement? {
    let names = [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attribute(element, $0) as? String }
    if names.contains(title), role == nil || attribute(element, kAXRoleAttribute) as? String == role {
        return element
    }
    guard depth < 24 else { return nil }
    for child in attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
        if let match = find(child, title, role: role, depth: depth + 1) { return match }
    }
    return nil
}

guard CommandLine.arguments.count == 2, let pid = Int32(CommandLine.arguments[1]),
      let process = NSRunningApplication(processIdentifier: pid),
      process.bundleIdentifier == "local.tidy-folder", AXIsProcessTrusted()
else { throw Failure("Expected a running Tidy Folder PID and Accessibility access.") }
let app = AXUIElementCreateApplication(pid)
func waitFor(_ title: String, role: String? = kAXButtonRole) throws -> AXUIElement {
    let end = Date().addingTimeInterval(5)
    repeat {
        if let match = find(app, title, role: role) { return match }
        Thread.sleep(forTimeInterval: 0.1)
    } while Date() < end
    throw Failure("Missing: \(title)")
}
func press(_ title: String) throws {
    guard ["Disk Space", "Refresh disk space", "Search Drives…", "Done", "Empty Trash…", "Cancel"].contains(title)
    else { throw Failure("Not on smoke-test allowlist: \(title)") }
    let status = AXUIElementPerformAction(try waitFor(title), kAXPressAction as CFString)
    if title == "Cancel" {
        // SwiftUI can invalidate the alert element before AXPress returns.
        let end = Date().addingTimeInterval(3)
        repeat {
            if find(app, "Yes, Empty Trash", role: kAXButtonRole) == nil { return }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < end
        throw Failure("Confirmation did not close on Cancel (AX status \(status.rawValue)).")
    }
    guard status == .success
    else { throw Failure("Could not press \(title)") }
}

do {
    try press("Disk Space")
    try press("Refresh disk space")
    print("Disk Space and manual refresh opened.")
    // Cancel only the popover (no synthetic global key events).
    if let popover = attribute(try waitFor("Refresh disk space"), kAXWindowAttribute),
       CFGetTypeID(popover) == AXUIElementGetTypeID() {
        _ = AXUIElementPerformAction(popover as! AXUIElement, kAXCancelAction as CFString)
    }
    try press("Search Drives…")
    _ = try waitFor("Search")
    try press("Done")
    print("Search sheet opened and dismissed without searching.")
    try press("Empty Trash…")
    _ = try waitFor("Yes, Empty Trash")
    try press("Cancel")
    _ = try waitFor("Empty Trash…")
    print("Destructive confirmation shown and cancelled.")
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
