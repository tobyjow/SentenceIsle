import CloudKit
import Foundation

enum CloudReviewError: LocalizedError {
    case accountUnavailable, accountChanged, recordMismatch

    var errorDescription: String? {
        switch self {
        case .accountUnavailable: "iCloud 账户不可用。学习进度仍保存在本机。"
        case .accountChanged: "检测到不同的 Apple 账户，已暂停同步以免混合两边的进度。"
        case .recordMismatch: "发现不能合并的云端记录。本机进度未被覆盖。"
        }
    }
}

@MainActor
struct CloudReviews {
    let identifier: String

    static var configured: CloudReviews? {
        guard let name = Bundle.main.object(forInfoDictionaryKey: "DegreeCloudContainer") as? String,
              name.hasPrefix("iCloud.") else { return nil }
        return CloudReviews(identifier: name)
    }

    func exchange(local: [ReviewEvent]) async throws -> [ReviewEvent] {
        let container = CKContainer(identifier: identifier)
        guard try await container.accountStatus() == .available else { throw CloudReviewError.accountUnavailable }
        let account = try await container.userRecordID().recordName
        let key = "cloud.boundAccount.\(identifier)"
        if let previous = UserDefaults.standard.string(forKey: key), previous != account {
            throw CloudReviewError.accountChanged
        }
        UserDefaults.standard.set(account, forKey: key)

        let database = container.privateCloudDatabase
        let zone = CKRecordZone(zoneName: "SentenceReviews-v1")
        let remote: [ReviewEvent]
        do {
            remote = try await pull(database, zone: zone.zoneID)
        } catch let error as CKError where error.code == .zoneNotFound {
            _ = try await database.save(zone)
            remote = try await pull(database, zone: zone.zoneID)
        }
        let known = Dictionary(uniqueKeysWithValues: remote.map { ($0.id, $0) })
        for event in local {
            if let existing = known[event.id] {
                guard existing == event else { throw CloudReviewError.recordMismatch }
                continue
            }
            let recordID = CKRecord.ID(recordName: event.id, zoneID: zone.zoneID)
            let record = CKRecord(recordType: "SentenceReview", recordID: recordID)
            record["event"] = try JSONEncoder().encode(event) as NSData
            do {
                _ = try await database.save(record)
            } catch let error as CKError where error.code == .serverRecordChanged {
                guard try decode(try await database.record(for: recordID)) == event else {
                    throw CloudReviewError.recordMismatch
                }
            }
        }
        guard try await container.userRecordID().recordName == account else { throw CloudReviewError.accountChanged }
        return remote
    }

    private func pull(_ database: CKDatabase, zone: CKRecordZone.ID) async throws -> [ReviewEvent] {
        var token: CKServerChangeToken?
        var events: [String: ReviewEvent] = [:]
        repeat {
            let page = try await database.recordZoneChanges(inZoneWith: zone, since: token, desiredKeys: ["event"])
            for (_, result) in page.modificationResultsByID {
                let record = try result.get().record
                if record.recordType == "SentenceReview" {
                    let event = try decode(record)
                    events[event.id] = event
                }
            }
            for removal in page.deletions { events[removal.recordID.recordName] = nil }
            if !page.moreComing { return Array(events.values) }
            token = page.changeToken
        } while true
    }

    private func decode(_ record: CKRecord) throws -> ReviewEvent {
        guard let payload = record["event"] as? Data else { throw CloudReviewError.recordMismatch }
        let event = try JSONDecoder().decode(ReviewEvent.self, from: payload)
        guard event.id == record.recordID.recordName else { throw CloudReviewError.recordMismatch }
        return event
    }
}
