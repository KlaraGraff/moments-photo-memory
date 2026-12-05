import Foundation

/// One unbroken line through several route segments that meet end to end.
public struct RouteTrail: Equatable, Hashable, Sendable, Identifiable {
    /// The id of the trail's first segment. Each segment is in exactly one
    /// trail, so ids are unique within one `RouteTrails.trails` result.
    public let id: String
    /// Place centres in drawing order: segment `i` joins `points[i]` and
    /// `points[i + 1]`.
    public let points: [GeoPoint]
    /// The segments drawn, in drawing order.
    public let segmentIDs: [String]
}

/// Joins route segments that share a place into as few lines as it cheaply
/// can, so a map draws a few overlays instead of one per segment.
///
/// Apple's map engine can freeze when it draws hundreds of separate
/// polylines; one polyline through several places is drawn the same way
/// (each pair of points still on its own great circle) but costs one overlay.
/// No segment is drawn twice and no line joins two places that had no
/// segment between them.
public enum RouteTrails {
    public static func trails(_ segments: [RouteSegment]) -> [RouteTrail] {
        // Only segments with both ends on the map are drawn.
        var edges: [(from: String, to: String, id: String)] = []
        var centre: [String: GeoPoint] = [:]
        var nodeOrder: [String] = []
        var adjacency: [String: [Int]] = [:]

        for segment in segments {
            guard let fromPoint = segment.from.center, let toPoint = segment.to.center else { continue }
            let index = edges.count
            edges.append((from: segment.from.id, to: segment.to.id, id: segment.id))
            for (node, point) in [(segment.from.id, fromPoint), (segment.to.id, toPoint)] {
                if centre[node] == nil {
                    centre[node] = point
                    nodeOrder.append(node)
                }
                adjacency[node, default: []].append(index)
            }
        }
        guard !edges.isEmpty else { return [] }

        var used = [Bool](repeating: false, count: edges.count)
        var cursor: [String: Int] = [:]

        func nextEdge(at node: String) -> Int? {
            guard let list = adjacency[node] else { return nil }
            var position = cursor[node] ?? 0
            while position < list.count, used[list[position]] { position += 1 }
            cursor[node] = position
            return position < list.count ? list[position] : nil
        }

        /// Walks unused segments from `start` until none is left at the
        /// current place. Returns the places visited and the segments taken.
        func walk(from start: String) -> (nodes: [String], edges: [Int]) {
            var nodes = [start]
            var taken: [Int] = []
            var node = start
            while let edge = nextEdge(at: node) {
                used[edge] = true
                taken.append(edge)
                node = edges[edge].from == node ? edges[edge].to : edges[edge].from
                nodes.append(node)
            }
            return (nodes, taken)
        }

        var trails: [(nodes: [String], edges: [Int])] = []

        // A line can only end at a place with an odd number of segments, so
        // start there first: each walk then ends at another such place.
        for node in nodeOrder where (adjacency[node]?.count ?? 0) % 2 == 1 {
            guard nextEdge(at: node) != nil else { continue }
            trails.append(walk(from: node))
        }

        // What is left are closed loops. Splice each into a line that passes
        // one of its places, else draw it as a line of its own.
        for edge in edges.indices where !used[edge] {
            let loop = walk(from: edges[edge].from)
            if !splice(loop, into: &trails) {
                trails.append(loop)
            }
        }

        return trails.map { trail in
            RouteTrail(
                id: edges[trail.edges[0]].id,
                points: trail.nodes.compactMap { centre[$0] },
                segmentIDs: trail.edges.map { edges[$0].id }
            )
        }
    }

    /// Inserts a closed loop into the first trail that visits one of its
    /// places. Returns false when no trail does.
    private static func splice(
        _ loop: (nodes: [String], edges: [Int]),
        into trails: inout [(nodes: [String], edges: [Int])]
    ) -> Bool {
        // A loop's last place repeats its first.
        let loopPlaces = Array(loop.nodes.dropLast())
        guard !loopPlaces.isEmpty else { return false }
        var offsetInLoop: [String: Int] = [:]
        for (offset, node) in loopPlaces.enumerated() where offsetInLoop[node] == nil {
            offsetInLoop[node] = offset
        }

        for trailIndex in trails.indices {
            let trail = trails[trailIndex]
            guard let position = trail.nodes.firstIndex(where: { offsetInLoop[$0] != nil }),
                  let offset = offsetInLoop[trail.nodes[position]] else { continue }
            // The loop, turned to start and end at the shared place.
            let rotatedNodes = Array(loopPlaces[offset...] + loopPlaces[..<offset]) + [loopPlaces[offset]]
            let rotatedEdges = Array(loop.edges[offset...] + loop.edges[..<offset])
            var nodes = Array(trail.nodes[..<position])
            nodes += rotatedNodes
            nodes += trail.nodes[(position + 1)...]
            var spliced = Array(trail.edges[..<position])
            spliced += rotatedEdges
            spliced += trail.edges[position...]
            trails[trailIndex] = (nodes, spliced)
            return true
        }
        return false
    }
}
