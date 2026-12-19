import Foundation
import Testing
@testable import FileIntakeNativeActions
@testable import FileIntakeNativeApp
@testable import FileIntakeNativeCore

@MainActor
struct RecursiveFolderReviewTests {
    private func fixture(_ body: (AppModel, URL) async throws -> Void) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let input = root.appendingPathComponent("Input", isDirectory: true)
        let deep = input.appendingPathComponent("Trips/Summer/Day One", isDirectory: true)
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: input.appendingPathComponent("notes.txt"))
        let movie = deep.appendingPathComponent("clip.mov")
        try Data().write(to: movie)
        let handle = try FileHandle(forWritingTo: movie)
        try handle.truncate(atOffset: 100 * 1_024 * 1_024)
        try handle.close()

        let store = try FileActionStore(supportDirectory: root.appendingPathComponent("Store"))
        let model = AppModel(store: store)
        model.selectedRoot = input
        try await body(model, movie)
    }

    private func waitForScan(_ model: AppModel) async throws {
        for _ in 0..<500 where model.isScanning {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(!model.isScanning)
        try #require(model.errorMessage == nil)
        try #require(model.result != nil)
    }

    @Test func selectedRootIncludesDeepLargeFilesByDefault() async throws {
        try await fixture { model, movie in
            #expect(model.includeSubfolders)
            model.scanSelectedFolder()
            try await waitForScan(model)

            model.selectedBucket = .large
            #expect(model.filteredRecords.map(\.path) == [movie.standardizedFileURL.path])
            #expect(model.summary.largeFiles == 1)
        }
    }

    @Test func shallowLargeReviewKeepsItsScopeUntilRecursiveRescan() async throws {
        try await fixture { model, movie in
            model.includeSubfolders = false
            model.scanSelectedFolder()
            try await waitForScan(model)

            #expect(model.records.contains { $0.name == "notes.txt" })
            model.selectedBucket = .large
            #expect(model.filteredRecords.isEmpty)
            #expect(model.summary.largeFiles == 0)
            #expect(model.scannedSubfolders == false)

            model.includeSubfolders = true
            #expect(model.scannedSubfolders == false)
            #expect(model.filteredRecords.isEmpty)
            #expect(model.summary.largeFiles == 0)

            model.scanIncludingSubfolders()
            try await waitForScan(model)
            #expect(model.scannedSubfolders == true)
            #expect(model.selectedBucket == .large)
            #expect(model.filteredRecords.map(\.path) == [movie.standardizedFileURL.path])
            #expect(model.summary.largeFiles == 1)
        }
    }

    @Test func selectingAnotherFolderRestoresRecursiveDefault() async throws {
        try await fixture { model, movie in
            model.includeSubfolders = false
            model.selectedRoot = movie.deletingLastPathComponent()
            #expect(model.includeSubfolders)
        }
    }

    @Test func overLimitReviewCanRankOnlyTheSelectedTree() async throws {
        try await fixture { model, _ in
            let input = try #require(model.selectedRoot)
            let limited = AppModel(store: model.store, scanner: FileScanner(recordLimit: 1))
            limited.selectedRoot = input
            limited.scanSelectedFolder()
            for _ in 0..<500 where limited.isScanning {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(limited.exceededReviewLimit == 1)
            #expect(limited.result == nil && limited.errorMessage == nil)
            #expect(limited.scannedSubfolders == nil)

            let project = input.appendingPathComponent("Project")
            try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
            try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
            try Data(repeating: 21, count: 64_000).write(to: project.appendingPathComponent(".hidden"))
            try Data(repeating: 18, count: 96_000).write(to: input.deletingLastPathComponent().appendingPathComponent("outside"))
            let deep = FullDriveScanModel()
            let volumes = StorageVolumeReader.inventory([]) { _ in ("Test", nil, nil) }
            deep.explore(input, volumes: volumes, protectedPaths: [], showLargestFiles: true)
            for _ in 0..<500 where deep.isRunning {
                try await Task.sleep(for: .milliseconds(10))
            }
            let page = try #require(deep.page)
            #expect(page.isFolder && page.scope == input)
            #expect(deep.tab == .files)
            #expect(page.report.largestFiles.contains { $0.path.hasSuffix("/Project/.hidden") })
            #expect(!page.report.largestFiles.contains { $0.path.hasSuffix("/outside") })
            limited.selectedRoot = project
            #expect(limited.exceededReviewLimit == nil)
        }
    }
}
