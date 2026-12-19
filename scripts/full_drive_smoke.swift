// Standalone: --fixture-only (no AX). For UI checks use scripts/test_full_drive_ui.sh.
import AppKit
import ApplicationServices
import Darwin

struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

func run(_ args: String...) throws -> Data {
    let p = Process(), out = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
    p.arguments = args
    p.standardOutput = out
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw Failure("hdiutil \(args[0]) failed") }
    return data
}

func plist(_ data: Data) throws -> [String: Any] {
    guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    else { throw Failure("Invalid hdiutil plist") }
    return dict
}

func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(e, key as CFString, &value)
    return value
}
func tree(_ root: AXUIElement, depth: Int = 0) -> [AXUIElement] {
    guard depth < 24 else { return [] }
    return [root] + (attr(root, kAXChildrenAttribute) as? [AXUIElement] ?? []).flatMap { tree($0, depth: depth + 1) }
}
func role(_ e: AXUIElement) -> String { attr(e, kAXRoleAttribute) as? String ?? "" }
func names(_ e: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(e, $0) as? String }
}
func one(_ elements: [AXUIElement]) -> AXUIElement? { elements.count == 1 ? elements[0] : nil }
func wait(_ label: String, _ match: () -> AXUIElement?) throws -> AXUIElement {
    let end = Date().addingTimeInterval(6)
    repeat {
        if let e = match() { return e }
        Thread.sleep(forTimeInterval: 0.1)
    } while Date() < end
    throw Failure("Missing or ambiguous AX element: \(label)")
}
func press(_ e: AXUIElement) throws {
    let label = names(e)
    let result = AXUIElementPerformAction(e, kAXPressAction as CFString)
    guard result == .success else { throw Failure("AXPress \(label) returned \(result.rawValue)") }
}

func smoke() throws {
    let arg = CommandLine.arguments.dropFirst()
    guard arg.count == 1 else { throw Failure("Expected --fixture-only or a dedicated Tidy Folder PID") }
    let app: AXUIElement?
    func verifiedQAProcess() -> Bool {
        guard let pid = arg.first.flatMap({ Int32($0) }), pid > 0, pid != 17049,
              let exe = ProcessInfo.processInfo.environment["TIDY_FIXTURE_QA_EXECUTABLE"],
              let process = NSRunningApplication(processIdentifier: pid), !process.isTerminated,
              process.bundleIdentifier == "local.tidy-folder.fixture-qa",
              process.executableURL?.resolvingSymlinksInPath().path == URL(fileURLWithPath: exe).resolvingSymlinksInPath().path
        else { return false }
        return true
    }
    if arg.first != "--fixture-only" {
        guard verifiedQAProcess(), let pid = Int32(arg.first!), AXIsProcessTrusted()
        else { throw Failure("Expected the launcher's isolated fixture executable, QA bundle ID, and AX access") }
        app = AXUIElementCreateApplication(pid)
    } else { app = nil }

    let fm = FileManager.default
    let token = UUID().uuidString
    let name = "TidyFixture-" + token
    let tmp = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(name)
    let src = tmp.appendingPathComponent("source")
    let image = tmp.appendingPathComponent("fixture.dmg")
    let mount = URL(fileURLWithPath: "/Volumes/" + name)
    try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    var attachAttempted = false
    func mountedDevice() throws -> String? {
        let images = try plist(run("info", "-plist"))["images"] as? [[String: Any]]
        guard let images else { throw Failure("Cannot verify image inventory") }
        let matches = images.filter { ($0["image-path"] as? String).map {
            URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == image.path
        } == true }
        guard matches.count == 1, let entities = matches[0]["system-entities"] as? [[String: Any]],
              let entity = entities.first(where: { $0["mount-point"] as? String == mount.path })
        else { return nil }
        return entity["dev-entry"] as? String
    }
    func cleanup() throws {
        if attachAttempted {
            guard let dev = try mountedDevice() else { throw Failure("Fixture attachment not verified; retained \(tmp.path)") }
            _ = try run("detach", dev)
        }
        try fm.removeItem(at: tmp)
    }
    // On interruption leave the private image alone; never guess which device to detach.
    print("Fixture: \(image.path) -> \(mount.path)")
    do {
        try fm.createDirectory(at: src, withIntermediateDirectories: false)
        for (dir, mib) in [("Heavy/Inside", 4), ("node_modules", 2), ("Light", 1)] {
            let folder = src.appendingPathComponent(dir)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try FileHandle(forReadingFrom: URL(fileURLWithPath: "/dev/urandom"))
            defer { try? data.close() }
            let bytes = try data.read(upToCount: mib << 20)
            guard let bytes, bytes.count == mib << 20 else { throw Failure("Short fixture data") }
            let payload = folder.appendingPathComponent("payload")
            try bytes.write(to: payload)
            if dir == "node_modules" {
                try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -365 * 86_400)],
                                     ofItemAtPath: payload.path)
            }
        }
        _ = try run("create", "-quiet", "-fs", "HFS+", "-format", "UDRO", "-volname", name, "-srcfolder", src.path, image.path)
        guard !fm.fileExists(atPath: mount.path) else { throw Failure("Mount path collision") }
        attachAttempted = true
        _ = try run("attach", "-readonly", "-noautoopen", "-mountpoint", mount.path, "-plist", image.path)
        guard try mountedDevice() != nil else { throw Failure("Fixture backing image mismatch") }
        for (path, mib) in [("Heavy/Inside", 4), ("node_modules", 2), ("Light", 1)] {
            var s = stat()
            guard lstat(mount.appendingPathComponent(path + "/payload").path, &s) == 0,
                  s.st_blocks * 512 == mib << 20 else { throw Failure("Unexpected allocated size: \(path)") }
        }
        print("Verified mounted read-only fixture and allocated sizes: 4, 2, 1 MiB.")
        if let app {
            guard let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement], let window = one(windows)
            else { throw Failure("Expected one dedicated QA window") }
            func button(_ root: AXUIElement, _ texts: [String]) throws -> AXUIElement {
                try wait(texts.joined(separator: " / ")) {
                    one(tree(root).filter { role($0) == kAXButtonRole && !Set(names($0)).isDisjoint(with: texts) })
                }
            }
            func sheet() throws -> AXUIElement {
                try wait("single QA sheet") { one(tree(window).filter { role($0) == kAXSheetRole }) }
            }
            func openSheet() throws -> AXUIElement {
                let opener = try wait("Full Drive Scan opener") {
                    tree(window).first { role($0) == kAXButtonRole &&
                        !Set(names($0)).isDisjoint(with: ["Full Drive Scan", "Full Drive Scan…"]) }
                }
                try press(opener)
                return try sheet()
            }
            func checkTrash() throws {
                guard verifiedQAProcess(), ProcessInfo.processInfo.environment["TIDY_FIXTURE_TRASH_PREVIEW"] == "partial",
                      ProcessInfo.processInfo.environment["TIDY_FIXTURE_TRASH_RESULT"] == "denied"
                else { throw Failure("Refusing Trash UI without isolated partial/denied fixture") }
                try press(button(window, ["Empty Trash…"]))
                let preview = try sheet()
                let allocated = ByteCountFormatter.string(fromByteCount: 15 << 20, countStyle: .file)
                let counts = [("Files", 1234.formatted()), ("Folders", "5"), ("Other items", "1"),
                              ("Estimated disk allocation", allocated)]
                func fixtureCountsMatch() -> Bool {
                    let elements = tree(preview), labels = elements.flatMap(names)
                    guard labels.contains(where: { $0.contains("Partial preview: 2 skipped") }) else { return false }
                    return counts.allSatisfy { label, value in
                        // LabeledContent can be a single AX element or adjacent text siblings.
                        elements.contains {
                            let fields = names($0)
                            return (fields.contains(label) && fields.contains(value))
                                || fields.contains(label + ", " + value) || fields.contains(label + ": " + value)
                        } || zip(labels, labels.dropFirst()).contains { $0 == label && $1 == value }
                    }
                }
                _ = try wait("exact synthetic Trash counts, allocation, and two skipped") {
                    fixtureCountsMatch() ? preview : nil
                }
                print("PASS: synthetic Trash preview shows 1234 files, 5 folders, 1 other item, \(allocated), and 2 skipped.")
                let fixtureConfirm = try button(preview, ["Yes, Empty Trash"])
                guard verifiedQAProcess(), CFEqual(preview, try sheet()), fixtureCountsMatch()
                else { throw Failure("Fixture preview identity changed; refusing simulated denial") }
                try press(fixtureConfirm)
                let help = try wait("mock denial presented Finder Automation help") {
                    guard let help = one(tree(window).filter { role($0) == kAXSheetRole }),
                          tree(help).contains(where: { names($0).contains("Finder Automation") }),
                          tree(window).contains(where: { names($0).contains("Finder permission was denied. Trash was not emptied.") })
                    else { return nil }
                    return help
                }
                _ = try button(help, ["Request Access…"])
                _ = try button(help, ["Open Automation Settings"])
                try press(button(help, ["Done"]))
                _ = try wait("denial help dismissed") {
                    tree(window).contains(where: { role($0) == kAXSheetRole }) ? nil : window
                }
                print("PASS: fixture denial presented Finder Automation help; dismissed without requesting access or opening Settings.")
            }
            for title in ["Projects", "Local Models", "History"] {
                guard verifiedQAProcess() else { throw Failure("QA identity changed") }
                try press(button(window, [title]))
                let tool = try sheet()
                try press(button(tool, ["Done"]))
                _ = try wait(title + " closed") {
                    tree(window).contains(where: { role($0) == kAXSheetRole }) ? nil : window
                }
                print("PASS: opened and closed \(title).")
            }
            try checkTrash()
            let panel: AXUIElement
            if tree(window).contains(where: { role($0) == kAXSheetRole }) {
                panel = try sheet()
                guard ["Full Drive Scan", "Selected drive disconnected."].allSatisfy({ label in
                    tree(panel).contains { role($0) == kAXStaticTextRole && names($0).contains(label) }
                }) else { throw Failure("Refusing to reuse unrelated or active sheet") }
            } else { panel = try openSheet() }
            func drivePicker(in scope: AXUIElement) -> AXUIElement? {
                one(tree(scope).filter { e in
                    guard role(e) == kAXPopUpButtonRole, let label = attr(e, kAXTitleUIElementAttribute),
                          CFGetTypeID(label) == AXUIElementGetTypeID() else { return false }
                    return names(label as! AXUIElement).contains("Drive")
                })
            }
            func picker() -> AXUIElement? { drivePicker(in: panel) }
            try press(wait("single volume picker", picker))
            let item = try wait(name) { one(tree(app).filter { role($0) == kAXMenuItemRole && names($0).contains(name) }) }
            try press(item)
            let start = try button(panel, ["Start Scan"])
            _ = try wait("exact selected fixture AXValue") {
                guard let selected = picker(), attr(selected, kAXValueAttribute) as? String == name else { return nil }
                return selected
            }
            guard verifiedQAProcess(), try mountedDevice() != nil else { throw Failure("QA process or backing image no longer verified") }
            guard CFEqual(panel, try sheet()) else { throw Failure("Scan sheet identity changed") }
            guard let selected = picker(), attr(selected, kAXValueAttribute) as? String == name
            else { throw Failure("Fixture selection changed; refusing Start Scan") }
            try press(start)
            func selectTab(_ title: String, in panel: AXUIElement) throws {
                func tab() -> AXUIElement? {
                    one(tree(panel).filter { [kAXRadioButtonRole, kAXButtonRole].contains(role($0))
                        && names($0).contains(title) })
                }
                let control = try wait(title + " tab", tab)
                try press(control)
                _ = try wait(title + " tab selected") {
                    guard let selected = tab(), (attr(selected, kAXValueAttribute) as? NSNumber)?.boolValue == true
                    else { return nil }
                    return selected
                }
            }
            func ranked(_ panel: AXUIElement) throws {
                try selectTab("Largest Folders", in: panel)
                _ = try wait("Inside before Light, with redundant Heavy parent hidden") {
                    let elements = tree(panel)
                    guard !elements.contains(where: { names($0).contains("Heavy") }),
                          let heavy = elements.firstIndex(where: { names($0).contains("Inside") }),
                          let light = elements.firstIndex(where: { names($0).contains("Light") }), heavy < light
                    else { return nil }
                    return elements[heavy]
                }
            }
            try ranked(panel)
            try press(button(panel, ["Done"]))
            let reopened = try openSheet()
            try ranked(reopened)
            print("PASS: scan results ranked and persisted after sheet dismissal/reopen.")
            let candidate = mount.appendingPathComponent("node_modules").path
            func exactText(_ text: String) -> AXUIElement? {
                tree(reopened).first { role($0) == kAXStaticTextRole && names($0).contains(text) }
            }
            func report(_ path: String) -> AXUIElement? { exactText("Last completed report: " + path) }
            _ = try wait("exact report scope") { report(mount.path) }
            func rowWithPath(_ path: String) -> AXUIElement? {
                one(tree(reopened).filter { role($0) == kAXRowRole && tree($0).contains {
                    role($0) == kAXStaticTextRole && names($0).contains(path)
                } })
            }
            try selectTab("Largest Files", in: reopened)
            let heavyPayload = mount.appendingPathComponent("Heavy/Inside/payload").path
            _ = try wait("exact Heavy/Inside/payload row in Largest Files") { rowWithPath(heavyPayload) }
            print("PASS: Largest Files lists the fixture's Heavy/Inside/payload.")
            try selectTab("Cleanup Candidates", in: reopened)
            func candidateRow() -> AXUIElement? { rowWithPath(candidate) }
            let row = try wait("exact fixture cleanup candidate row", candidateRow)
            let oldSize = ByteCountFormatter.string(fromByteCount: 2 << 20, countStyle: .file)
            func olderFileMetric() -> AXUIElement? {
                tree(reopened).first {
                    let metric = names($0).joined(separator: " ")
                    return metric.contains("Not modified in 180 days") && metric.contains(oldSize)
                }
            }
            if olderFileMetric() == nil {
                if AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) != .success {
                    try press(row)
                }
            }
            _ = try wait("node_modules folder details") { exactText("Folder details: node_modules") }
            _ = try wait("node_modules older-file allocation: " + oldSize, olderFileMetric)
            func advice(_ label: String) -> String? {
                tree(reopened).flatMap(names).first {
                    $0.hasPrefix(label + ":") && !$0.dropFirst(label.count + 1).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            }
            _ = try wait("dependency-specific next step and recovery for node_modules") {
                guard let next = advice("Next step"), let recovery = advice("Recovery"),
                      ["manifest", "lockfile", "package.json", "package manager", "reinstall", "npm"].contains(where: {
                          (next + " " + recovery).localizedCaseInsensitiveContains($0)
                      }) else { return nil }
                return candidateRow()
            }
            print("PASS: node_modules shows its aged payload (\(oldSize)) and dependency-specific next step and recovery.")
            guard let currentRow = candidateRow(),
                  let actions = one(tree(currentRow).filter { names($0).contains("Folder actions") }) else {
                throw Failure("Missing folder actions on verified candidate row")
            }
            try press(actions)
            let drill = try wait("Scan This Folder") {
                one(tree(app).filter { role($0) == kAXMenuItemRole && names($0).contains("Scan This Folder") })
            }
            guard verifiedQAProcess(), try mountedDevice() != nil, report(mount.path) != nil,
                  let drive = drivePicker(in: reopened),
                  attr(drive, kAXValueAttribute) as? String == name else {
                throw Failure("Fixture scope changed; refusing drill")
            }
            try press(drill)
            _ = try wait("drilled report") { report(candidate) }
            try press(button(reopened, ["Back to previous report"]))
            _ = try wait("previous report") { report(mount.path) }
            print("PASS: verified cleanup candidate, drilled into node_modules, and returned to fixture report.")
            guard verifiedQAProcess(), report(mount.path) != nil else { throw Failure("Lost QA scope") }
            func captureFixture(_ suffix: String) throws {
            if let file = ProcessInfo.processInfo.environment["TIDY_FIXTURE_CAPTURE"],
               let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]],
               let sheet = windows.first(where: { ($0[kCGWindowOwnerPID as String] as? Int32) == Int32(arg.first!) &&
                   ($0[kCGWindowLayer as String] as? Int) == 0 }),
               let number = sheet[kCGWindowNumber as String] as? Int {
                let capture = Process()
                capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                capture.arguments = ["-x", "-o", "-l", String(number), file + suffix]
                try capture.run()
                capture.waitUntilExit()
            }
            }
            try captureFixture("")
            try press(button(reopened, ["Save Scan"]))
            _ = try button(reopened, ["Saved"])
            try press(button(reopened, ["Saved Scans"]))
            let library = try wait("fixture saved scans") {
                one(tree(window).filter { role($0) == kAXSheetRole && !CFEqual($0, reopened)
                    && tree($0).contains { names($0).contains(mount.path) } })
            }
            try press(button(library, ["Open"]))
            _ = try wait("read-only saved scan") { exactText("Read-only snapshot") }
            guard exactText(mount.path) != nil, !tree(reopened).contains(where: { names($0).contains("Review Files") })
            else { throw Failure("Saved result scope or read-only state is wrong") }
            try press(button(reopened, ["Back to Scan"]))
            _ = try wait("live scan restored") { report(mount.path) }
            print("PASS: saved and reopened a read-only snapshot, then restored the live report.")
            let export = try button(reopened, ["Export Report…"])
            if let pid = Int32(arg.first!), verifiedQAProcess() {
                NSRunningApplication(processIdentifier: pid)?.activate(options: [])
                Thread.sleep(forTimeInterval: 0.5)
            }
            guard verifiedQAProcess(), CFEqual(reopened, try sheet()), report(mount.path) != nil else {
                throw Failure("QA report identity changed; refusing export")
            }
            // runModal can open the panel but time out the originating AX request.
            // Never press twice: the unique Export/Cancel panel below is the postcondition.
            let exportResult = AXUIElementPerformAction(export, kAXPressAction as CFString)
            guard exportResult == .success || exportResult == .cannotComplete
            else { throw Failure("Export Report AXPress returned \(exportResult.rawValue)") }
            func savePanel() -> AXUIElement? {
                // A native save panel can be a nested sheet or a separate modal QA window.
                let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
                return one(windows.flatMap { tree($0) }.filter { e in
                    guard [kAXWindowRole, kAXSheetRole].contains(role(e)), !CFEqual(e, window), !CFEqual(e, reopened)
                    else { return false }
                    let buttons = tree(e).filter { role($0) == kAXButtonRole }
                    return buttons.contains { names($0).contains("Export") } && buttons.contains { names($0).contains("Cancel") }
                })
            }
            let save: AXUIElement
            do { save = try wait("QA Save panel with Export and Cancel", savePanel) }
            catch {
                try captureFixture(".export.png")
                let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement] ?? []
                let containers = windows.flatMap { tree($0) }.filter { [kAXWindowRole, kAXSheetRole].contains(role($0)) }
                for e in containers {
                    let buttons = tree(e).filter { role($0) == kAXButtonRole }
                    print("QA container \(role(e)), title \(names(e)), Export: \(buttons.contains { names($0).contains("Export") }), Cancel: \(buttons.contains { names($0).contains("Cancel") })")
                }
                throw Failure("\(error); Export AXPress \(exportResult.rawValue), QA windows: \(windows.count)")
            }
            try press(button(save, ["Cancel"]))
            _ = try wait("Save panel cancelled; original fixture report restored") {
                guard let windows = attr(app, kAXWindowsAttribute) as? [AXUIElement],
                      let onlyWindow = one(windows), CFEqual(onlyWindow, window),
                      let active = one(tree(window).filter { role($0) == kAXSheetRole }), CFEqual(active, reopened)
                else { return nil }
                return report(mount.path)
            }
            print("PASS: Export Report opened a local Save panel; cancelled without saving.")
            guard CFEqual(reopened, try sheet()), report(mount.path) != nil else {
                throw Failure("QA sheet identity changed; refusing dismissal")
            }
            try press(button(reopened, ["Done"]))
            _ = try wait("verified QA sheet dismissal") {
                tree(window).contains(where: { role($0) == kAXSheetRole }) ? nil : window
            }
        }
    } catch {
        do { try cleanup() } catch { fputs("Cleanup: \(error)\n", stderr) }
        throw error
    }
    try cleanup()
    print("Detached exact fixture and removed its temporary files.")
}
do { try smoke() } catch { fputs("\(error)\n", stderr); exit(1) }
