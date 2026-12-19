import Foundation

public enum DuplicateDetector {
    private static func keeperPriority(_ record: FileRecord) -> Int {
        if record.valueLevel == .neverDelete || record.suggestedAction == .protect { return 0 }
        if record.valueLevel == .valuable || record.tags.contains("kept") { return 1 }
        return 2
    }

    private static func eligibleCopy(_ record: FileRecord) -> Bool {
        keeperPriority(record) == 2 && record.scanIdentity != nil && !record.isPackage
    }

    public static func groups(
        from records: [FileRecord],
        minimumCount: Int = 2
    ) -> [DuplicateGroup] {
        guard minimumCount > 1 else { return [] }

        var grouped: [String: [Int]] = [:]
        for index in records.indices {
            let record = records[index]
            guard let hash = record.contentHash, !hash.isEmpty,
                  !record.tags.contains("hardlink"), !record.tags.contains("dataless") else { continue }
            grouped[hash, default: []].append(index)
        }

        return grouped
            .filter { $0.value.count >= minimumCount }
            .map { sha256, indices in
                let sorted = indices.sorted { left, right in
                    let lhs = records[left], rhs = records[right]
                    let a = keeperPriority(lhs), b = keeperPriority(rhs)
                    if a != b { return a < b }
                    if lhs.modifiedAt != rhs.modifiedAt {
                        return lhs.modifiedAt < rhs.modifiedAt
                    }
                    return lhs.path < rhs.path
                }
                let allocation = sorted.dropFirst().reduce(Int64(0)) { total, index in
                    let record = records[index]
                    return eligibleCopy(record) ? total + (record.allocatedBytes ?? 0) : total
                }
                return DuplicateGroup(
                    id: sha256,
                    fileIDs: sorted.map { records[$0].id },
                    sizeBytesPerFile: records[sorted[0]].sizeBytes,
                    reclaimableBytes: allocation
                )
            }
            .sorted { lhs, rhs in
                if lhs.reclaimableBytes != rhs.reclaimableBytes {
                    return lhs.reclaimableBytes > rhs.reclaimableBytes
                }
                return lhs.id < rhs.id
            }
    }

    public static func annotateDuplicates(
        in records: [FileRecord],
        minimumCount: Int = 2
    ) -> (records: [FileRecord], groups: [DuplicateGroup]) {
        let groups = groups(from: records, minimumCount: minimumCount)
        guard !groups.isEmpty else {
            return (records, [])
        }

        let groupByFileID = Dictionary(
            uniqueKeysWithValues: groups.flatMap { group in
                group.fileIDs.map { fileID in (fileID, group.id) }
            }
        )

        let representativeIDs = Set(groups.compactMap(\.fileIDs.first))
        let annotated = records.map { record -> FileRecord in
            guard let groupID = groupByFileID[record.id] else {
                return record
            }

            var copy = record
            copy.duplicateGroupID = groupID

            if !representativeIDs.contains(record.id), eligibleCopy(record) {
                copy.suggestedAction = .trash
                copy.reasons = appendUnique("matches another file by SHA256", to: copy.reasons)
                copy.tags = appendUnique("duplicate", to: copy.tags)
            }

            return copy
        }

        return (annotated, groups)
    }

    private static func appendUnique(_ value: String, to values: [String]) -> [String] {
        values.contains(value) ? values : values + [value]
    }
}
