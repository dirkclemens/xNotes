//
//  SyncModels.swift
//  xNotes
//
//  Data model and merge rules of the iCloud Drive sync (see `CloudSyncManager`).
//
//  Every Mac writes only its own file (`<device id>.json`) into the sync folder and reads
//  the files of the other Macs, so iCloud never has to resolve write conflicts. Each file
//  holds the complete state as the writing Mac knows it: one record per note / expansion
//  with the time of its last change. Merging takes the newer record; deletions are kept
//  as records without payload ("tombstones") so they win over older versions.
//

import Foundation

/// The synced part of a note tab (selection and clipboard stay local).
nonisolated struct SyncedNote: Codable, Equatable, Sendable {
    var content: String
    var title: String?
    var color: Double
    var isLocked: Bool
    var lastEditedAt: Date
}

nonisolated struct SyncedExpansion: Codable, Equatable, Sendable {
    var trigger: String
    var replacement: String
    var isEnabled: Bool
}

nonisolated struct SyncRecord<Payload: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    let id: UUID
    /// nil = deleted.
    var payload: Payload?
    var modifiedAt: Date
    /// Device id of the Mac that made this version.
    var modifiedBy: String
    /// `modifiedAt` of the other Mac's version this one was edited from (nil: never saw one).
    /// Used to tell a plain update from two Macs editing the same item independently.
    var baseModifiedAt: Date?
}

nonisolated struct SyncCollection<Payload: Codable & Equatable & Sendable>: Codable, Equatable, Sendable {
    var records: [UUID: SyncRecord<Payload>] = [:]
    /// Order of the items as last arranged on any Mac.
    var order: [UUID] = []
    var orderModifiedAt: Date = .distantPast

    struct Conflict {
        let id: UUID
        /// This Mac's version that was replaced by the other Mac's.
        let localPayload: Payload
    }

    init() {}

    private enum CodingKeys: String, CodingKey {
        case records, order, orderModifiedAt
    }

    // Records are stored as an array; JSONEncoder would write a UUID-keyed dictionary
    // as a flat [key, value, key, value] list.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let list = try c.decodeIfPresent([SyncRecord<Payload>].self, forKey: .records) ?? []
        records = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { $0.modifiedAt >= $1.modifiedAt ? $0 : $1 })
        order = try c.decodeIfPresent([UUID].self, forKey: .order) ?? []
        orderModifiedAt = try c.decodeIfPresent(Date.self, forKey: .orderModifiedAt) ?? .distantPast
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let list = records.values.sorted { $0.id.uuidString < $1.id.uuidString }
        try c.encode(list, forKey: .records)
        try c.encode(order, forKey: .order)
        try c.encode(orderModifiedAt, forKey: .orderModifiedAt)
    }

    /// Items that are not deleted, in the synced order (unordered ones at the end, oldest first).
    var liveItems: [(id: UUID, payload: Payload)] {
        var result: [(id: UUID, payload: Payload)] = []
        var seen = Set<UUID>()
        for id in order {
            guard seen.insert(id).inserted, let payload = records[id]?.payload else { continue }
            result.append((id, payload))
        }
        let rest = records.values
            .filter { !seen.contains($0.id) && $0.payload != nil }
            .sorted { ($0.modifiedAt, $0.id.uuidString) < ($1.modifiedAt, $1.id.uuidString) }
        result += rest.map { ($0.id, $0.payload!) }
        return result
    }

    /// Brings the records up to date with the items as they are on this Mac now.
    /// Items whose `isExpired` returns true were removed by auto-delete: their deletion
    /// keeps the old timestamp, so a newer edit from another Mac brings them back.
    /// `lastChanged` dates items seen for the first time (e.g. when sync is turned on),
    /// so the version that was really edited last wins over the other Mac's.
    /// Returns true if anything changed.
    @discardableResult
    mutating func recordLocalState(
        _ items: [(id: UUID, payload: Payload)],
        device: String,
        now: Date = Date(),
        lastChanged: (Payload) -> Date? = { _ in nil },
        isExpired: (Payload) -> Bool = { _ in false }
    ) -> Bool {
        var changed = false
        var present = Set<UUID>()
        for item in items {
            present.insert(item.id)
            if let record = records[item.id], record.payload == item.payload { continue }
            let firstSeen = records[item.id] == nil
            let date = firstSeen ? min(now, lastChanged(item.payload) ?? now) : now
            records[item.id] = edited(records[item.id], id: item.id, payload: item.payload, device: device, now: date)
            changed = true
        }
        for (id, record) in records where !present.contains(id) {
            guard let payload = record.payload else { continue }
            if isExpired(payload) {
                records[id]?.payload = nil
            } else {
                records[id] = edited(record, id: id, payload: nil, device: device, now: now)
            }
            changed = true
        }
        let ids = items.map(\.id)
        if ids != order {
            order = ids
            orderModifiedAt = max(now, orderModifiedAt.addingTimeInterval(0.001))
            changed = true
        }
        return changed
    }

    /// Takes over everything the other Mac changed more recently. Items this Mac changed
    /// in the meantime as well are returned as conflicts (the newer version wins) if
    /// `isConflict(local, remote)` says the replaced version is worth keeping.
    /// `duplicateKey` removes items another Mac created with the same content as an
    /// existing one (e.g. the same expansion set up on both Macs before syncing).
    mutating func merge(
        _ remote: SyncCollection<Payload>,
        device: String,
        now: Date = Date(),
        isConflict: (Payload, Payload?) -> Bool = { $0 != $1 },
        duplicateKey: ((Payload) -> String?)? = nil
    ) -> (changed: Bool, conflicts: [Conflict]) {
        var changed = false
        var conflicts: [Conflict] = []
        var newIds: [UUID] = []

        for (id, theirs) in remote.records {
            guard let ours = records[id] else {
                records[id] = theirs
                newIds.append(id)
                changed = true
                continue
            }
            guard theirs != ours else { continue }
            let newer = theirs.modifiedAt > ours.modifiedAt
            // Equal timestamps: a deletion by auto-delete on the other Mac.
            let tieDeletion = theirs.modifiedAt == ours.modifiedAt && theirs.payload == nil && ours.payload != nil
            guard newer || tieDeletion else { continue }
            if newer,
               let local = ours.payload,
               isConflict(local, theirs.payload),
               ours.modifiedBy == device,
               ours.modifiedAt > (theirs.baseModifiedAt ?? .distantPast) {
                conflicts.append(Conflict(id: id, localPayload: local))
            }
            records[id] = theirs
            changed = true
        }

        if remote.orderModifiedAt > orderModifiedAt {
            order = remote.order
            orderModifiedAt = remote.orderModifiedAt
            changed = true
        }

        if let duplicateKey, !newIds.isEmpty {
            changed = removeDuplicates(of: newIds, key: duplicateKey, device: device, now: now) || changed
        }
        return (changed, conflicts)
    }

    /// Of two live items with the same key, the one with the smaller id survives, so
    /// every Mac removes the same one.
    private mutating func removeDuplicates(
        of newIds: [UUID],
        key: (Payload) -> String?,
        device: String,
        now: Date
    ) -> Bool {
        var changed = false
        for id in newIds {
            guard let record = records[id], let payload = record.payload, let k = key(payload) else { continue }
            let twin = records.values.first { other in
                other.id != id && other.payload.flatMap(key) == k
            }
            guard let twin else { continue }
            let loser = id.uuidString < twin.id.uuidString ? twin : record
            records[loser.id] = edited(loser, id: loser.id, payload: nil, device: device, now: now)
            changed = true
        }
        return changed
    }

    /// Drops deletions older than `age`; by then every active Mac has seen them.
    mutating func pruneTombstones(olderThan age: TimeInterval, now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-age)
        records = records.filter { $0.value.payload != nil || $0.value.modifiedAt >= cutoff }
    }

    private func edited(
        _ old: SyncRecord<Payload>?,
        id: UUID,
        payload: Payload?,
        device: String,
        now: Date
    ) -> SyncRecord<Payload> {
        let base: Date?
        if let old {
            base = old.modifiedBy == device ? old.baseModifiedAt : old.modifiedAt
        } else {
            base = nil
        }
        // Never go back in time, even if this Mac's clock is behind the other's.
        let modifiedAt = max(now, (old?.modifiedAt ?? .distantPast).addingTimeInterval(0.001))
        return SyncRecord(id: id, payload: payload, modifiedAt: modifiedAt, modifiedBy: device, baseModifiedAt: base)
    }
}

/// Content of `<device id>.json` in the sync folder (and of the local `sync-state.json`).
nonisolated struct SyncDeviceFile: Codable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int = SyncDeviceFile.currentSchemaVersion
    var deviceId: String
    var deviceName: String
    var updatedAt: Date
    var notes = SyncCollection<SyncedNote>()
    var expansions = SyncCollection<SyncedExpansion>()
    /// Added later; nil in files of older versions.
    var settings: SyncCollection<SyncedSetting>?
}
