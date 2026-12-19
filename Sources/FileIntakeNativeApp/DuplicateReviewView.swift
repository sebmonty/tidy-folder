import FileIntakeNativeActions
import FileIntakeNativeCore
import SwiftUI

struct DuplicateReviewView: View {
    let plan: DuplicateCleanupPlan
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var checks: [String: DuplicateRevalidation] = [:]
    @State private var failures: [String: String] = [:]
    @State private var selected: Set<String> = []
    @State private var confirming = false
    @State private var finished = false

    var body: some View {
        let allocation = plan.pairs.reduce(Int64(0)) {
            $0 + (selected.contains($1.id) ? ($1.copy.allocatedBytes ?? 0) : 0)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Review duplicate copies").font(.title2.bold())
            if !finished {
                let count = checks.count + failures.count
                ProgressView("Checking contents and extended attributes: \(count) of \(plan.pairs.count)",
                             value: Double(count), total: Double(plan.pairs.count))
            } else {
                HStack {
                    Button("Select All Verified") { selected = Set(checks.keys) }
                    Button("Clear") { selected.removeAll() }
                    Spacer()
                    Text("\(checks.count) verified · \(failures.count) skipped")
                }
            }
            List(plan.pairs) { pair in
                HStack(alignment: .top) {
                    Toggle("Select \(pair.copy.name)", isOn: Binding(
                        get: { selected.contains(pair.id) },
                        set: { if $0 { selected.insert(pair.id) } else { selected.remove(pair.id) } }
                    )).labelsHidden().disabled(!finished || checks[pair.id] == nil)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(pair.copy.path).fontWeight(.medium)
                        Label("Keep: \(pair.keeper.path)", systemImage: "lock")
                            .foregroundStyle(.secondary)
                        if let reason = failures[pair.id] { Text(reason).foregroundStyle(.orange) }
                    }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text(pair.copy.sizeBytes.tidyHumanSize).monospacedDigit()
                }.padding(.vertical, 5)
            }.listStyle(.inset)
            Text("\(selected.count) selected · \(allocation.tidyHumanSize) allocated. Shared blocks may reduce savings. Trash still occupies disk space.")
                .foregroundStyle(.secondary)
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Move Selected to Trash…", role: .destructive) { confirming = true }
                    .disabled(!finished || selected.isEmpty)
                    .confirmationDialog("Move \(selected.count) verified copies to Trash?", isPresented: $confirming) {
                        Button("Move \(selected.count) to Trash", role: .destructive) {
                            model.moveDuplicateCopiesToTrash(plan, checks: checks.filter { selected.contains($0.key) })
                            dismiss()
                        }
                    } message: { Text("Only checked copies will be moved. Files marked Keep stay in place.") }
            }
        }
        .padding(20).frame(width: 700, height: 510)
        .task {
            for pair in plan.pairs {
                guard !Task.isCancelled else { return }
                do {
                    checks[pair.id] = try await Self.verify(pair)
                } catch is CancellationError { return }
                catch { failures[pair.id] = error.localizedDescription }
            }
            selected = Set(checks.keys)
            finished = true
        }
    }

    nonisolated static func verify(_ pair: DuplicateCleanupPlan.Pair) async throws -> DuplicateRevalidation {
        try DuplicateRevalidation(keeper: pair.keeper.path, copy: pair.copy.path, expectedHash: pair.hash,
                                  keeperIdentity: pair.keeper.scanIdentity, copyIdentity: pair.copy.scanIdentity)
    }
}
