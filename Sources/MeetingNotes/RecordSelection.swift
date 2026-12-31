import Foundation

enum RecordSelection {
    static func reconcile(_ selected:Set<String>,visible:[String],chooseFirst:Bool)->Set<String> {
        let retained = selected.intersection(Set(visible))
        if retained.isEmpty,chooseFirst,let first = visible.first { return [first] }
        return retained
    }
    static func contextTargets(clicked:String,selected:Set<String>)->Set<String> {
        selected.contains(clicked) ? selected : [clicked]
    }
}
