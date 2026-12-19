import SwiftUI
import FileIntakeNativeCore

struct StorageVolumePopover: View {
    @ObservedObject var model: StorageVolumeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Disk Space").font(.headline)
                Spacer()
                Button(action: model.refresh) { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("Refresh disk space").help("Refresh disk space")
                    .disabled(model.reading)
            }
            if model.volumes.isEmpty {
                ProgressView().controlSize(.small)
            } else {
                ViewThatFits(in: .vertical) {
                    rows.fixedSize(horizontal: false, vertical: true)
                    ScrollView { rows }
                }.frame(maxHeight: 340)
            }
            if let date = model.lastUpdated {
                Divider()
                Text(model.reading ? "Refreshing…" : "Updated \(date.formatted(date: .omitted, time: .shortened)) · Hourly")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding().frame(width: 320).fixedSize(horizontal: true, vertical: true)
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(model.volumes) { volume in
                VStack(alignment: .leading, spacing: 4) {
                    Label(volume.name, systemImage: volume.isStartup ? "internaldrive" : "externaldrive")
                        .lineLimit(1).help(volume.url.path)
                    if let free = volume.availableBytes, let total = volume.totalBytes, total > 0, free <= total {
                        ProgressView(value: Double(total - free) / Double(total))
                            .accessibilityLabel("Space used")
                    }
                    Text([volume.availableBytes.map { "\(format($0)) free" } ?? "Free space unavailable",
                          volume.totalBytes.map { "\(format($0)) total" }].compactMap { $0 }.joined(separator: " / "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
