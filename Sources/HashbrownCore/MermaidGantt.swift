import Foundation

extension MermaidDiagram {
    public struct ScheduledTask: Equatable, Sendable {
        public let section: String?
        public let label: String
        public let tags: [String]
        public let start: Int
        public let end: Int

        private static let iso = Date.ISO8601FormatStyle().year().month().day()

        static func date(_ day: Int) -> String {
            Date(timeIntervalSince1970: Double(day) * 86400).formatted(iso)
        }

        static func day(_ text: String) -> Int? {
            guard text.utf8.count == 10, let parsed = try? iso.parse(text) else { return nil }
            let day = Int(parsed.timeIntervalSince1970 / 86400)
            return date(day) == text ? day : nil
        }
    }

    static func scheduleLabels(_ title: String?, _ tasks: [ScheduledTask]) -> [String] {
        [title].compactMap { $0 } + tasks.flatMap { [$0.section, $0.label].compactMap { $0 } }
    }

    // Whole UTC days keep a daylight-saving change from shortening a bar.
    static func parseGantt(_ lines: ArraySlice<String>) -> Kind? {
        var title: String?, section: String?
        var tasks = [ScheduledTask]()
        var ends = [String: Int]()
        for line in lines {
            if line.hasPrefix("title ") { title = String(line.dropFirst(6)); continue }
            if line.hasPrefix("section ") { section = String(line.dropFirst(8)); continue }
            if line.wholeMatch(of: #/dateFormat\s+YYYY-MM-DD/#) != nil { continue }
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let label = line[..<colon].trimmingCharacters(in: .whitespaces)
            var fields = line[line.index(after: colon)...].components(separatedBy: ",").map {
                $0.trimmingCharacters(in: .whitespaces)
            }[...]
            let tags = Array(fields.prefix { ["done", "active", "crit", "milestone"].contains($0) })
            fields = fields.dropFirst(tags.count)
            guard !label.isEmpty, (1...3).contains(fields.count), !fields.contains("") else { return nil }
            let id = fields.count == 3 ? fields.removeFirst() : nil
            let start: Int
            if fields.count == 1 {
                guard let previous = tasks.last else { return nil }
                start = previous.end
            } else {
                let first = fields.removeFirst()
                if first.hasPrefix("after ") {
                    let ids = first.dropFirst(6).split(whereSeparator: \.isWhitespace)
                    let dates = ids.compactMap { ends[String($0)] }
                    guard dates.count == ids.count, let last = dates.max() else { return nil }
                    start = last
                } else if let day = ScheduledTask.day(first) { start = day }
                else { return nil }
            }
            guard let last = fields.first else { return nil }
            let end: Int
            if let day = ScheduledTask.day(last) { end = day }
            else if let m = last.wholeMatch(of: #/([0-9]+)(d|w)/#), let count = Int(m.1), count <= 365_000 {
                end = start + count * (m.2 == "w" ? 7 : 1)
            } else { return nil }
            guard end >= start, end <= 2_932_896 else { return nil } // 9999-12-31
            if let id {
                guard ends[id] == nil else { return nil }
                ends[id] = end
            }
            tasks.append(ScheduledTask(section: section, label: label, tags: tags, start: start, end: end))
            section = nil
        }
        guard !tasks.isEmpty, section == nil else { return nil }
        return .gantt(title: title, tasks: tasks)
    }
}

#if canImport(AppKit)
import AppKit

extension MermaidArtist {
    static func scheduleHeight(_ title: String?, _ tasks: [MermaidDiagram.ScheduledTask]) -> CGFloat {
        tasks.reduce(title == nil ? 30 : 58) { $0 + ($1.section == nil ? 28 : 54) }
    }

    static func drawSchedule(_ title: String?, _ tasks: [MermaidDiagram.ScheduledTask], in rect: NSRect,
                             theme: HBTheme, scale: CGFloat, highlight: (Int) -> NSColor?) {
        guard let start = tasks.map(\.start).min(), let end = tasks.map(\.end).max() else { return }
        drawRows(in: rect, scale: scale, height: scheduleHeight(title, tasks), minWidth: 400) { area in
            let left = min(200, area.width * 0.37)
            let width = area.width - left - 38
            let duration = max(1, end - start)
            func x(_ day: Int) -> CGFloat { left + width * CGFloat(day - start) / CGFloat(duration) }
            var y = area.maxY, index = 0
            if let title {
                y -= 28
                rowLabel(title, in: NSRect(x: 0, y: y, width: area.width, height: 28), theme: theme, found: highlight(index), bold: true, centered: true)
                index += 1
            }
            y -= 26
            let ticks = min(duration, max(1, Int(width / 92)))
            for i in 0...ticks {
                let day = start + duration * i / ticks
                rowLabel(MermaidDiagram.ScheduledTask.date(day), in: NSRect(x: x(day) - 38, y: y, width: 76, height: 24),
                         theme: theme, centered: true)
                theme.rule.setStroke()
                NSBezierPath.strokeLine(from: NSPoint(x: x(day), y: y), to: NSPoint(x: x(day), y: 4))
            }
            for task in tasks {
                if let section = task.section {
                    y -= 26
                    let band = NSRect(x: 0, y: y, width: area.width, height: 24)
                    theme.diagramNode.setFill()
                    SafePath.rounded(band, radius: 4).fill()
                    rowLabel(section, in: band.insetBy(dx: 4, dy: 0), theme: theme, found: highlight(index), bold: true)
                    index += 1
                }
                y -= 28
                let done = task.tags.contains("done")
                rowLabel((done ? "✓ " : "") + task.label, in: NSRect(x: 4, y: y, width: left - 16, height: 28),
                         theme: theme, found: highlight(index), bold: task.tags.contains("crit"))
                index += 1
                let color = task.tags.contains("crit") ? theme.keyword : theme.accent
                if task.tags.contains("milestone") {
                    let mid = (x(task.start) + x(task.end)) / 2
                    let diamond = NSBezierPath()
                    diamond.move(to: NSPoint(x: mid, y: y + 22))
                    diamond.line(to: NSPoint(x: mid + 8, y: y + 14))
                    diamond.line(to: NSPoint(x: mid, y: y + 6))
                    diamond.line(to: NSPoint(x: mid - 8, y: y + 14))
                    diamond.close()
                    color.setFill()
                    diamond.fill()
                } else {
                    let bar = SafePath.rounded(NSRect(x: x(task.start), y: y + 7, width: max(3, x(task.end) - x(task.start)), height: 14), radius: 4)
                    color.withAlphaComponent(done ? 0.4 : 0.85).setFill()
                    bar.fill()
                    if task.tags.contains("active") { theme.diagramInk.setStroke(); bar.stroke() }
                }
            }
        }
    }
}
#endif
