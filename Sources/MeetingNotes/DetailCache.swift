import Foundation

struct DetailRevision:Equatable {
    var record:MeetingRecord
    var files:[String]
    init(_ record:MeetingRecord) {
        self.record = record
        var paths = [URL(fileURLWithPath:record.archiveDir).appendingPathComponent("归档信息.json")]
        if let minutes = record.minutesPath { paths.append(URL(fileURLWithPath:minutes)) }
        if let job = record.jobId {
            let url = NativeLibrary().jobDirectory().appendingPathComponent("\(job).json")
            paths.append(url)
            if let data = try? Data(contentsOf:url),let object = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
                let output = object["output_dir"] as? String {
                paths.append(URL(fileURLWithPath:output).appendingPathComponent("transcript.json"))
            }
        }
        files = paths.map { url in
            let values = try? url.resourceValues(forKeys:[.contentModificationDateKey,.fileSizeKey])
            return "\(url.path)|\(values?.contentModificationDate?.timeIntervalSince1970 ?? -1)|\(values?.fileSize ?? -1)"
        }
    }
}

struct DetailCache {
    private var entries:[String:(revision:DetailRevision,detail:MeetingDetail)] = [:]
    private var order:[String] = []
    mutating func value(for revision:DetailRevision)->MeetingDetail? {
        let id = revision.record.id
        guard let entry = entries[id],entry.revision == revision else { return nil }
        order.removeAll { $0 == id };order.append(id)
        return entry.detail
    }
    mutating func insert(_ detail:MeetingDetail,revision:DetailRevision) {
        let id = revision.record.id
        entries[id] = (revision,detail);order.removeAll { $0 == id };order.append(id)
        while order.count > 12 { entries.removeValue(forKey:order.removeFirst()) }
    }
    mutating func retain(_ ids:Set<String>) {
        entries = entries.filter { ids.contains($0.key) };order.removeAll { !ids.contains($0) }
    }
    mutating func remove(_ id:String) { entries.removeValue(forKey:id);order.removeAll { $0 == id } }
}
