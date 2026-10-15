import Foundation

/// Extracts useful text through component wrappers without serializing the whole design tree.
/// The limits bound both work and outgoing context. A partial extraction never claims completeness.
public enum AIOrganizationEvidence {
    public struct Excerpt: Equatable, Sendable {
        public let text: String
        public let visitedNodes: Int
        public let includedTextBlocks: Int
        public let truncated: Bool
    }

    public static func extract(roots: [SourceNode], maximumNodes: Int = 3_000,
                               maximumCharacters: Int = 8_800,
                               lookup: (String) -> SourceNode?) -> Excerpt {
        let nodeLimit = max(1, min(maximumNodes, 3_000))
        let characterLimit = max(1, min(maximumCharacters, 8_800))
        var seen = Set<String>(), seenText = Set<String>()
        var blocks: [String] = [], usedCharacters = 0, textCount = 0
        var incomplete = false

        func append(_ value: String) {
            let needed = value.unicodeScalars.count + (blocks.isEmpty ? 0 : 1)
            guard needed <= characterLimit - usedCharacters else { incomplete = true; return }
            blocks.append(value); usedCharacters += needed
        }

        // Preserve all top-level screen/annotation names before spending the budget on bodies.
        for root in roots.prefix(160) { append(root.type + ": " + String(root.name.prefix(300))) }
        if roots.count > 160 { incomplete = true }
        for (rootIndex, root) in roots.prefix(160).enumerated() {
            var queue = [root], cursor = 0
            while cursor < queue.count {
                if seen.count >= nodeLimit { incomplete = true; break }
                let node = queue[cursor]; cursor += 1
                guard seen.insert(node.id).inserted else { continue }
                // Nested sections are independently managed items, not this item's evidence.
                if node.type == "SECTION" && node.id != root.id { continue }
                if let raw = node.properties["characters"] ?? node.properties["text"] {
                    let plain = (try? JSONDecoder().decode(String.self, from: Data(raw.utf8))) ?? raw
                    let text = plain.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty, seenText.insert(text).inserted {
                        if textCount < 160 {
                            let clipped = String(text.prefix(1_000))
                            let block = "TEXT [" + String(root.name.prefix(150)) + "] " + String(node.name.prefix(150)) + ":\n" + clipped
                            let before = blocks.count
                            append(block)
                            if blocks.count > before { textCount += 1 }
                            if clipped != text { incomplete = true }
                        } else { incomplete = true }
                    }
                }
                for id in node.children {
                    if queue.count >= nodeLimit { incomplete = true; break }
                    if !seen.contains(id) {
                        if let child = lookup(id) { queue.append(child) }
                        else { incomplete = true }
                    }
                }
            }
            if seen.count >= nodeLimit {
                if rootIndex + 1 < roots.count { incomplete = true }
                break
            }
        }
        return Excerpt(text: blocks.joined(separator: "\n"), visitedNodes: seen.count,
                       includedTextBlocks: textCount, truncated: incomplete)
    }
}
