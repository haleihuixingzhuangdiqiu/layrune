import Foundation

/// A browsing order derived only from acquired page-space geometry, never layer names,
/// relative transforms or inferred parent positions. Source nodes remain unchanged.
public enum VisualOrder {
    public static func sorted(_ items: [SourceNode]) -> [SourceNode] {
        var pages: [[Entry]] = []
        var pagePositions: [String: Int] = [:]
        for (index, node) in items.enumerated() {
            let position: Int
            if let existing = pagePositions[node.pageID] { position = existing }
            else {
                position = pages.count
                pagePositions[node.pageID] = position
                pages.append([])
            }
            pages[position].append(Entry(node: node, originalIndex: index, bounds: Bounds.read(node)))
        }
        // Figma pages have independent coordinate spaces. Preserve page first-occurrence order,
        // including pages that contain only sources without usable geometry.
        return pages.flatMap { sortPage($0).map(\.node) }
    }

    private struct Bounds: Decodable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double

        static func read(_ node: SourceNode) -> Bounds? {
            guard let raw = node.properties["absoluteBoundingBox"],
                  let bounds = try? JSONDecoder().decode(Bounds.self, from: Data(raw.utf8)),
                  [bounds.x, bounds.y, bounds.width, bounds.height].allSatisfy(\.isFinite),
                  bounds.width >= 0, bounds.height >= 0 else { return nil }
            // Bare metadata x/y can be parent-relative. Without an explicit absolute box,
            // keep that source in stable fallback order rather than guessing page coordinates.
            return bounds
        }
    }

    private struct Entry {
        let node: SourceNode
        let originalIndex: Int
        let bounds: Bounds?
    }
    private struct Row {
        let anchorY: Double
        var minimumHeight: Double
        var entries: [Entry]
    }

    private static func tolerance(height: Double) -> Double {
        // Two points absorb rounding noise; 10% of the smaller height permits slight top-edge
        // misalignment. The 24-point cap prevents very tall cards from joining another row.
        min(24, max(2, height * 0.1))
    }

    private static func sortPage(_ entries: [Entry]) -> [Entry] {
        let positioned = entries.filter { $0.bounds != nil }.sorted {
            let first = $0.bounds!, second = $1.bounds!
            return first.y == second.y ? $0.originalIndex < $1.originalIndex : first.y < second.y
        }
        var rows: [Row] = []
        var markers: [Entry] = []
        for entry in positioned {
            let bounds = entry.bounds!
            // Zero-sized and subpixel/one-point markers keep their real positions, but must
            // not anchor a screen row or reduce its alignment tolerance to zero.
            guard bounds.width > 1, bounds.height > 1 else { markers.append(entry); continue }
            if let last = rows.indices.last,
               bounds.y - rows[last].anchorY <= tolerance(height: min(rows[last].minimumHeight, bounds.height)) {
                rows[last].entries.append(entry)
                rows[last].minimumHeight = min(rows[last].minimumHeight, bounds.height)
            } else {
                rows.append(Row(anchorY: bounds.y, minimumHeight: bounds.height, entries: [entry]))
            }
            // anchorY is never updated by later members. For example, y=0/20/40 with a
            // 24-point tolerance forms two rows, rather than chaining all three together.
        }

        var markerRows: [Row] = []
        for entry in markers {
            let y = entry.bounds!.y
            // Locate the nearest regular row without scanning every row for each small marker.
            var lower = 0, upper = rows.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if rows[middle].anchorY < y { lower = middle + 1 } else { upper = middle }
            }
            let candidates = [lower - 1, lower].filter { rows.indices.contains($0) }
            let nearest = candidates.filter {
                abs(rows[$0].anchorY - y) <= tolerance(height: rows[$0].minimumHeight)
            }.min {
                let first = abs(rows[$0].anchorY - y), second = abs(rows[$1].anchorY - y)
                return first == second ? rows[$0].anchorY < rows[$1].anchorY : first < second
            }
            if let nearest { rows[nearest].entries.append(entry) }
            else if let last = markerRows.indices.last, markerRows[last].anchorY == y {
                markerRows[last].entries.append(entry)
            } else {
                markerRows.append(Row(anchorY: y, minimumHeight: 0, entries: [entry]))
            }
        }

        let ordered = (rows + markerRows).sorted { $0.anchorY < $1.anchorY }.flatMap { row in
            row.entries.sorted {
                let first = $0.bounds!, second = $1.bounds!
                if first.x != second.x { return first.x < second.x }
                if first.y != second.y { return first.y < second.y }
                return $0.originalIndex < $1.originalIndex
            }
        }
        // Missing, malformed and nonfinite boxes stay at the end of their own page in
        // original layer order, so they remain accessible and cannot mix page coordinates.
        return ordered + entries.filter { $0.bounds == nil }
    }
}
