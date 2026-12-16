enum EventOrder {
    /// Recent additions go first. Previously arranged events keep their positions
    /// relative to one another even if their request windows change.
    static func reconcile(_ current: [String], saved: [String]) -> [String] {
        var remaining = Set(current)
        let retained = saved.filter { remaining.remove($0) != nil }
        let added = current.filter { remaining.remove($0) != nil }
        return added + retained
    }

    /// Both indices refer to row positions, including the final position after the move.
    static func moved(_ ids: [String], from: Int, to: Int) -> [String] {
        guard ids.indices.contains(from), ids.indices.contains(to), from != to else { return ids }
        var result = ids
        let moved = result.remove(at: from)
        result.insert(moved, at: to)
        return result
    }
}
