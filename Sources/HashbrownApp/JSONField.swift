import Foundation

/// A field in the read-only, indented JSON page. Ranges refer to the displayed text.
struct JSONField: Equatable {
    let key: String
    let pointer: String
    let keyRange: NSRange
    var valueRange: NSRange

    static func fields(in text: String) -> [JSONField] {
        guard (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) != nil else { return [] }
        let source = text as NSString
        struct Parent { var pointer: String; var array: Bool; var nextIndex = 0; var field: Int? }
        var parents: [Parent] = []
        var fields: [JSONField] = []
        var position = 0
        while position < source.length {
            let line = source.lineRange(for: NSRange(location: position, length: 0))
            position = NSMaxRange(line)
            var end = position
            while end > line.location && (source.character(at: end - 1) == 10 || source.character(at: end - 1) == 13) { end -= 1 }
            var at = line.location
            while at < end && source.character(at: at) == 32 { at += 1 }
            guard at < end else { continue }
            let first = source.character(at: at)
            if parents.isEmpty {
                if first == 123 || first == 91 { parents.append(Parent(pointer: "", array: first == 91, field: nil)) }
                continue
            }
            if first == 125 || first == 93 {
                let parent = parents.removeLast()
                if let field = parent.field {
                    fields[field].valueRange.length = at + 1 - fields[field].valueRange.location
                }
                continue
            }
            guard let parent = parents.last else { continue }
            let key: String
            let keyRange: NSRange
            if parent.array {
                key = String(parent.nextIndex)
                keyRange = NSRange(location: at, length: 1)
                parents[parents.count - 1].nextIndex += 1
            } else {
                guard first == 34 else { continue }
                let start = at
                at += 1
                while at < end {
                    if source.character(at: at) == 92 { at += 2; continue }
                    if source.character(at: at) == 34 { break }
                    at += 1
                }
                guard at < end,
                      let decoded = try? JSONSerialization.jsonObject(with: Data(source.substring(with: NSRange(location: start, length: at + 1 - start)).utf8), options: [.fragmentsAllowed]) as? String else { continue }
                key = decoded
                keyRange = NSRange(location: start, length: at + 1 - start)
                at += 1
                while at < end && source.character(at: at) == 32 { at += 1 }
                guard at < end && source.character(at: at) == 58 else { continue }
                at += 1
            }
            while at < end && source.character(at: at) == 32 { at += 1 }
            guard at < end else { continue }
            let escaped = key.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
            let pointer = parent.pointer + "/" + escaped
            let valueStart = at
            var valueEnd = end
            if source.character(at: end - 1) == 44 { valueEnd -= 1 }
            fields.append(JSONField(key: key, pointer: pointer, keyRange: keyRange,
                                    valueRange: NSRange(location: valueStart, length: valueEnd - valueStart)))
            if (source.character(at: valueStart) == 123 || source.character(at: valueStart) == 91) && valueEnd == valueStart + 1 {
                parents.append(Parent(pointer: pointer, array: source.character(at: valueStart) == 91, field: fields.count - 1))
            }
        }
        return fields
    }
}
