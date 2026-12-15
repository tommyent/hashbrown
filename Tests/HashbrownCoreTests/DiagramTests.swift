import XCTest
@testable import HashbrownCore

final class DiagramTests: XCTestCase {
    func testPDFKeepsDiagramWithItsHeading() throws {
        let intro = (1...19).map { "Paragraph \($0)." }.joined(separator: "\n\n")
        let chart = "gantt\ntitle Survey\nsection Work\nSound :2026-01-01, 3d\nVerify :1d\nPublish :2d"
        let source = intro + "\n\n## Schedule\n\n```mermaid\n\(chart)\n```\n"
        let pdf = PDFExporter.document(text: source, filename: "chart.md")
        let pages = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }
        let page = try XCTUnwrap(pages.first { $0.contains("Schedule") })
        XCTAssertTrue(page.contains("Survey") && page.contains("Publish"))
    }

    func testNativeDiagrams() {
        let samples = [
            ("stateDiagram-v2\ndirection LR\n[*] --> Edited\nEdited --> Done : publish\nDone --> [*]", "State diagram", "publish"),
            ("classDiagram\nclass Report {\n+String name\n+send()\n}\nReport *-- Note : contains", "Class diagram", "send()"),
            ("gantt\ntitle Report\nsection Draft\nWrite :a, 2026-01-01, 3d\nReview :after a, 2d", "Gantt", "Review"),
            ("sequenceDiagram\nparticipant B as Bot\nautonumber\nloop Twice\nA->>+B: Send\nNote over A,B: Waiting\nB-->>-A: OK\nend", "Sequence diagram", "Waiting")
        ]
        for (source, kind, label) in samples {
            let diagram = MermaidDiagram.parse(source)
            XCTAssertTrue(diagram.kind.drawable, kind)
            XCTAssertTrue(MermaidArtist.describe(diagram).hasPrefix(kind), kind)
            XCTAssertTrue(MermaidArtist.labels(diagram).contains { $0.contains(label) }, kind)
            XCTAssertEqual(diagram.source, source)
        }
    }

    func testTransitionsAndClassRelations() {
        let states = "stateDiagram\ndirection LR\n[*] --> A\nA --> B : post\nstate \"Under review\" as B\nB --> A : revise\nB --> [*]"
        guard case .state(let direction, let nodes, let edges) = MermaidDiagram.parse(states).kind else { return XCTFail() }
        XCTAssertEqual(direction, .LR)
        XCTAssertEqual(nodes.map(\.shape), [.initial, .round, .round, .final])
        XCTAssertEqual(nodes[2].label, "Under review")
        XCTAssertEqual(edges[2].label, "revise")
        let classes = "classDiagram\nLog \"1\" *-- \"many\" Reading : contains\nReading : +Float value\nReading <|-- Depth"
        guard case .classes(_, let boxes, let links) = MermaidDiagram.parse(classes).kind else { return XCTFail() }
        XCTAssertEqual(boxes.map(\.label), ["Log", "Reading\n+Float value", "Depth"])
        XCTAssertEqual(links.map(\.marker), [.composition, .inheritance])
        XCTAssertTrue(links.allSatisfy(\.markerAtStart))
        XCTAssertEqual(links.first?.label, "contains (1 to many)")
    }

    func testClassNamesAndRelationshipDescriptions() {
        let source = "classDiagram\nclass Photo\nPhoto--Album\nAlbum *-- Page : includes\nPage <|-- Cover\nLibrary o-- Album"
        let diagram = MermaidDiagram.parse(source)
        guard case .classes(_, let nodes, let edges) = diagram.kind else { return XCTFail() }
        XCTAssertEqual(nodes.map(\.id), ["Photo", "Album", "Page", "Cover", "Library"])
        XCTAssertEqual(edges.map(\.marker), [nil, .composition, .inheritance, .aggregation])
        let description = MermaidArtist.describe(diagram)
        XCTAssertTrue(description.contains("Album contains Page"), description)
        XCTAssertTrue(description.contains("Cover inherits from Page"), description)
    }

    func testSequenceParticipantsAndTwoWayMessages() {
        let source = "sequenceDiagram\nparticipant Web Server\nparticipant C as Web Client\nC->>Web Server: Hello"
        let diagram = MermaidDiagram.parse(source)
        XCTAssertTrue(diagram.kind.drawable)
        XCTAssertTrue(MermaidArtist.describe(diagram).contains("Web Client to Web Server: Hello"))
        let exchange = MermaidDiagram.parse("sequenceDiagram\nA<<-->>B: Exchange")
        XCTAssertEqual(MermaidArtist.labels(exchange), ["A", "B", "Exchange"])
        XCTAssertTrue(MermaidArtist.describe(exchange).contains("A and B exchange"))
    }

    func testScheduleUsesLastDependencyAndWholeDays() {
        let source = "gantt\ntitle Chart\nsection Work\nA :done, a, 2024-02-28, 2d\nB :b, 2024-02-28, 1d\nC :crit, after a b, 1w\nD :milestone, 0d"
        guard case .gantt(_, let tasks) = MermaidDiagram.parse(source).kind else { return XCTFail() }
        XCTAssertEqual(tasks.map(\.label), ["A", "B", "C", "D"])
        XCTAssertEqual(MermaidDiagram.ScheduledTask.date(tasks[2].start), "2024-03-01")
        XCTAssertEqual(MermaidDiagram.ScheduledTask.date(tasks[3].end), "2024-03-08")
        XCTAssertEqual(tasks[3].tags, ["milestone"])
        XCTAssertEqual(DocumentStats.count(diagram: source).words, 6)
    }

    func testSequenceMessagesKeepNotesBranchesAndArrowTypes() {
        let source = "sequenceDiagram\nautonumber\npar Data\nA->>+B: Send -> request\nNote over A,B: Ready\nand Status\nB--x-A: Lost\nend\nA-)B: Retry"
        guard case .sequence(let actors, let messages) = MermaidDiagram.parse(source).kind else { return XCTFail() }
        XCTAssertEqual(actors, ["A", "B"])
        XCTAssertEqual(messages.map(\.event), [.group, .message, .note("over"), .branch, .cross, .end, .openArrow])
        XCTAssertEqual(messages.compactMap(\.activation), [true, false])
        XCTAssertEqual(messages.last?.text, "3. Retry")
    }

    func testIncompleteOrUnsupportedDiagramsKeepAllTheirSource() {
        for source in ["gantt\nA :after missing, 2d", "gantt\nA :2024-02-31, 2d", "gantt\nA :2024-01-01, 999999999999999999999d",
                       "stateDiagram-v2\n[*] --> A\nstate B {\nA --> B\n}", "classDiagram\nclass A {\n+name",
                       "sequenceDiagram\nloop Forever\nA->>B: Ping"] {
            let diagram = MermaidDiagram.parse(source)
            XCTAssertFalse(diagram.kind.drawable, source)
            XCTAssertEqual(MermaidArtist.labels(diagram), [source])
            XCTAssertTrue(MermaidArtist.describe(diagram).contains(source))
        }
    }
}
