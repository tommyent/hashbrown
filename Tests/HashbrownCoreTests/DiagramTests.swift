import XCTest
@testable import HashbrownCore

final class DiagramTests: XCTestCase {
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
