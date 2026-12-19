import Darwin
import Foundation

public struct FolderAdvice: Sendable, Codable {
    public let category: String
    public let reason: String
    public let nextStep: String
    public let recovery: String
}

// A ranked project child holds its parent's flags until readdir finishes. No list
// of sibling names, manifest reads, or second directory pass is needed.
final class ManifestSignals {
    var packageJSON = false, jsLock = false, swiftPackage = false, swiftLock = false
    var pyvenv = false, pythonSpec = false

    func observe(_ name: UnsafePointer<CChar>) {
        switch name.pointee {
        case 80: // P
            if strcmp(name, "Package.swift") == 0 { swiftPackage = true }
            else if strcmp(name, "Package.resolved") == 0 { swiftLock = true }
            else if strcmp(name, "Pipfile.lock") == 0 { pythonSpec = true }
        case 112: // p
            if strcmp(name, "package.json") == 0 { packageJSON = true }
            else if strcmp(name, "package-lock.json") == 0 || strcmp(name, "pnpm-lock.yaml") == 0 { jsLock = true }
            else if strcmp(name, "pyvenv.cfg") == 0 { pyvenv = true }
            else if strcmp(name, "pyproject.toml") == 0 || strcmp(name, "poetry.lock") == 0 { pythonSpec = true }
        case 121: if strcmp(name, "yarn.lock") == 0 { jsLock = true }
        case 98: if strcmp(name, "bun.lock") == 0 || strcmp(name, "bun.lockb") == 0 { jsLock = true }
        case 114: if strcmp(name, "requirements.txt") == 0 { pythonSpec = true }
        case 117: if strcmp(name, "uv.lock") == 0 { pythonSpec = true }
        default: break
        }
    }
}

enum AdviceRule {
    case caches, appCache, downloads, node, python, swiftBuild, nextBuild, xcode, gradleCaches, personal

    var hint: String {
        switch self {
        case .caches, .appCache: "Application cache location. Check the owning app's storage controls."
        case .downloads: "Review individual old download packages, not the entire folder."
        case .node, .python: "Possible dependency environment. Verify that the exact environment can be reproduced."
        case .swiftBuild, .nextBuild, .xcode, .gradleCaches: "Possible generated artifacts. Verify the project and its rebuild process."
        case .personal: "Personal files. Consider archiving only after verifying a backup."
        }
    }

    func qualifies(bytes: Int64, older: Int64, packages: Int64, local: ManifestSignals) -> Bool {
        guard bytes > 0 else { return false }
        switch self {
        case .downloads: return packages > 0
        case .python: return local.pyvenv
        case .personal: return older >= 256 * 1024 * 1024 && older >= bytes - older
        default: return true
        }
    }

    func advice(older: Int64, packages: Int64, parent: ManifestSignals?) -> FolderAdvice {
        func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) }
        switch self {
        case .downloads:
            return .init(category: "Old download packages",
                         reason: "\(size(packages)) in installer or archive files modified at least 180 days ago.",
                         nextStep: "Inspect individual packages. Keep personal archives and any installer you cannot obtain again.",
                         recovery: "Verify a working backup or the exact trusted download before removing a copy.")
        case .caches, .appCache:
            return .init(category: self == .appCache ? "App cache" : "Application caches",
                         reason: self == .appCache ? "Direct child of a user Library/Caches directory." : "User Library/Caches groups app-specific storage.",
                         nextStep: "Identify the owning app and prefer its cache controls. Check for offline downloads and unsynced work first.",
                         recovery: "The app may rebuild or download cached data. Keep a verified backup for anything it cannot reproduce.")
        case .node, .nextBuild:
            let evidence = [
                parent?.packageJSON == true ? "package.json" : nil,
                parent?.jsLock == true ? "a package-manager lockfile" : nil
            ].compactMap { $0 }
            let manifest = evidence.isEmpty ? "No adjacent JS manifest or lockfile observed." : "Observed " + evidence.joined(separator: " and ") + " beside it."
            return .init(category: self == .node ? "Installed dependencies" : "Generated build output",
                         reason: (self == .node ? "Named node_modules. " : "Named .next. ") + manifest,
                         nextStep: "Check for local edits and verify a clean install and build from the project's source and locked dependencies.",
                         recovery: "Reinstall with the project's package manager and rebuild only if the exact dependencies and toolchain remain available.")
        case .python:
            return .init(category: "Python environment",
                         reason: "Contains pyvenv.cfg. " + (parent?.pythonSpec == true ? "An adjacent dependency specification was observed." : "No adjacent dependency specification observed."),
                         nextStep: "Verify pinned dependencies, interpreter version and any local packages in a separate environment.",
                         recovery: "Recreate from the verified specification and interpreter; retain a backup for anything not reproducible.")
        case .swiftBuild:
            let manifest = parent?.swiftPackage == true ? "Adjacent Package.swift observed." : "No adjacent Package.swift observed."
            let lock = parent?.swiftLock == true ? " Package.resolved was also observed." : ""
            return .init(category: "Generated build output", reason: "Named .build. " + manifest + lock,
                         nextStep: "Inspect checkouts for edits. Verify a fresh build from source with the intended Swift toolchain.",
                         recovery: "SwiftPM can recreate build products only if sources, plugins and dependencies are still available.")
        case .xcode, .gradleCaches:
            return .init(category: "Developer cache", reason: self == .xcode ? "Located in Xcode's DerivedData tree." : "Located in Gradle's caches subfolder, not the entire Gradle settings directory.",
                         nextStep: "Check for locally changed or unpublished artifacts, then use the developer tool's clean or cache controls.",
                         recovery: "A rebuild may require time, network access, source and the original toolchain. Back up anything unique first.")
        case .personal:
            return .init(category: "Personal archive review", reason: "\(size(older)) was last modified at least 180 days ago and accounts for at least half the allocation. Age does not indicate value.",
                         nextStep: "Review these personal files individually. Archive or back up anything you want to keep; do not treat it as junk.",
                         recovery: "Open and verify a separate backup or archive before removing any local original.")
        }
    }
}
