import AppKit
import Combine
import FileIntakeNativeCore

@MainActor
final class StorageVolumeModel: ObservableObject {
    @Published private(set) var volumes: [StorageVolume] = []
    private var subscriptions = Set<AnyCancellable>()
    @Published private(set) var reading = false
    @Published private(set) var lastUpdated: Date?
    private var pending = false
    private let readVolumes: @Sendable () -> [StorageVolume]

    init(readVolumes: @escaping @Sendable () -> [StorageVolume] = { StorageVolumeReader.read() },
         center: NotificationCenter = NSWorkspace.shared.notificationCenter,
         ticks: AnyPublisher<Date, Never> = Timer.publish(every: 3600, on: .main, in: .common)
            .autoconnect().eraseToAnyPublisher()) {
        self.readVolumes = readVolumes
        for event in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                      NSWorkspace.didRenameVolumeNotification, NSWorkspace.didWakeNotification] {
            center.publisher(for: event).sink { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }.store(in: &subscriptions)
        }
        ticks.sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        refresh()
    }

    func refresh() {
        guard !reading else { pending = true; return }
        reading = true
        Task { [weak self, readVolumes] in
            let result = await Task.detached(priority: .utility) { readVolumes() }.value
            guard let self else { return }
            #if FIXTURE_QA
            volumes = result.filter { FixtureVolumeScope.allows($0.url) }
            #else
            volumes = result
            #endif
            lastUpdated = Date()
            reading = false
            if pending { pending = false; refresh() }
        }
    }
}
