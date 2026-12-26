import XCTest
@testable import RFBTransport
@testable import rootshellVNC

@MainActor
final class VNCFileTransferControllerTests: XCTestCase {
    private typealias P = AppleFileTransferProtocol

    // MARK: - Drag-out

    func testTargetAppearsOnlyWhenTheMacAnnouncesAFileDrag() {
        let controller = VNCFileTransferController()
        controller.updateSupport(upload: true, download: true)
        controller.observePointer(buttonMask: 1, x: 100, y: 100)
        controller.observePointer(buttonMask: 1, x: 160, y: 100)
        XCTAssertTrue(controller.remoteDragInProgress)
        XCTAssertFalse(controller.showsDragOutTarget, "A window drag is not a file drag")

        controller.handle(reply(paths: ["/Users/x/Desktop/a.txt"]))
        XCTAssertTrue(controller.showsDragOutTarget)
        XCTAssertEqual(controller.remoteDraggedNames, ["a.txt"])

        controller.observePointer(buttonMask: 0, x: 160, y: 100)
        XCTAssertFalse(controller.showsDragOutTarget)
        XCTAssertTrue(controller.remoteDraggedNames.isEmpty)
        XCTAssertTrue(controller.transfers.isEmpty, "Released outside the target")
    }

    func testReleaseOverTargetDownloadsWhicheverHandleTheMacUses() {
        let controller = VNCFileTransferController()
        controller.updateSupport(upload: true, download: true)
        controller.dragOutTarget = CGRect(x: 0, y: 0, width: 200, height: 50)
        controller.observePointer(buttonMask: 1, x: 300, y: 300)
        controller.observePointer(buttonMask: 1, x: 100, y: 20)
        controller.handle(reply(paths: ["/Users/x/a.txt"], handle: 1))
        controller.observePointer(buttonMask: 1, x: 100, y: 21)
        XCTAssertTrue(controller.remoteDragOverTarget)
        controller.observePointer(buttonMask: 0, x: 100, y: 21)

        // The Mac answers with its own handle; empty replies are skipped.
        controller.handle(reply(paths: [], handle: 1))
        XCTAssertTrue(controller.transfers.isEmpty)
        controller.handle(reply(paths: ["/Users/x/a.txt"], handle: 1))
        XCTAssertEqual(controller.transfers.map(\.direction), [.download])
        XCTAssertEqual(controller.transfers.first?.name, "a.txt")

        // Only the first reply after a request starts a download.
        controller.handle(reply(paths: ["/Users/x/a.txt"], handle: 1))
        XCTAssertEqual(controller.transfers.count, 1)
        controller.remove(controller.transfers[0].id)
    }

    func testEitherWindowCanReceiveADropAndOnlyItHighlights() {
        for x: UInt16 in [100, 2980] {
            let controller = VNCFileTransferController()
            controller.updateSupport(upload: true, download: true)
            let first = VNCFileTransferController.DragOutTargetID.window(UUID())
            let second = VNCFileTransferController.DragOutTargetID.window(UUID())
            let rect = CGRect(x: 0, y: 0, width: 200, height: 50)
            controller.setDragOutTarget(rect, for: first)
            controller.setDragOutTarget(rect.offsetBy(dx: 2880, dy: 0), for: second)

            controller.observePointer(buttonMask: 1, x: 300, y: 300)
            controller.observePointer(buttonMask: 1, x: 100, y: 20)
            controller.handle(reply(paths: ["/Users/x/a.txt"]))
            XCTAssertEqual(controller.hoveredDragOutTarget, first)
            controller.observePointer(buttonMask: 1, x: 2980, y: 20)
            XCTAssertEqual(controller.hoveredDragOutTarget, second)

            // Use the release location even if the last move was in another window.
            controller.observePointer(buttonMask: 0, x: x, y: 20)
            XCTAssertFalse(controller.remoteDragOverTarget)
            controller.handle(reply(paths: ["/Users/x/a.txt"]))
            XCTAssertEqual(controller.transfers.map(\.direction), [.download])
            if let transfer = controller.transfers.first { controller.remove(transfer.id) }
        }
    }

    func testMovingAndRemovingATargetLeavesTheOtherWindowIntact() {
        let controller = VNCFileTransferController()
        controller.updateSupport(upload: true, download: true)
        let first = VNCFileTransferController.DragOutTargetID.window(UUID())
        let second = VNCFileTransferController.DragOutTargetID.window(UUID())
        let rect = CGRect(x: 0, y: 0, width: 200, height: 50)
        controller.setDragOutTarget(rect, for: first)
        controller.setDragOutTarget(rect.offsetBy(dx: 2880, dy: 0), for: second)
        controller.observePointer(buttonMask: 1, x: 300, y: 300)
        controller.observePointer(buttonMask: 1, x: 100, y: 20)
        controller.handle(reply(paths: ["/Users/x/a.txt"]))

        controller.setDragOutTarget(rect.offsetBy(dx: 300, dy: 0), for: first)
        XCTAssertFalse(controller.remoteDragOverTarget)
        controller.observePointer(buttonMask: 1, x: 400, y: 20)
        XCTAssertEqual(controller.hoveredDragOutTarget, first)
        controller.setDragOutTarget(nil, for: first)
        XCTAssertFalse(controller.remoteDragOverTarget)
        controller.observePointer(buttonMask: 1, x: 2980, y: 20)
        XCTAssertEqual(controller.hoveredDragOutTarget, second)
        controller.observePointer(buttonMask: 0, x: 400, y: 20)
        controller.handle(reply(paths: ["/Users/x/a.txt"]))
        XCTAssertTrue(controller.transfers.isEmpty)
    }

    // MARK: - Upload drag

    func testCancelledUploadDragLeavesNothingBehind() {
        let session = VNCSession()
        let controller = session.fileTransfers
        controller.updateSupport(upload: true, download: true)
        XCTAssertTrue(controller.beginUploadDrag(names: ["a.txt"], x: 10, y: 10))
        XCTAssertEqual(controller.transfers.first?.state, .dragging)
        XCTAssertFalse(controller.beginUploadDrag(names: ["b.txt"], x: 10, y: 10), "One drag at a time")
        controller.cancelUploadDrag()
        XCTAssertTrue(controller.transfers.isEmpty)
    }

    func testUploadRequestForAnotherDragIsIgnored() {
        let session = VNCSession()
        let controller = session.fileTransfers
        controller.updateSupport(upload: true, download: false)
        XCTAssertTrue(controller.beginUploadDrag(names: ["a.txt"], x: 10, y: 10))
        controller.dropUpload(itemProviders: [], x: 10, y: 10)
        controller.handle(P.UploadRequest(handle: 0, destinationPath: "/Users/x/Desktop"))
        XCTAssertNil(controller.transfers.first?.remoteFolder)
        controller.remove(controller.transfers[0].id)
    }

    // MARK: - Download writer

    func testUploadIntoANewFolderIsOneTree() throws {
        let local = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: local) }
        try FileManager.default.createDirectory(
            at: local.appendingPathComponent("b/inner"), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: local.appendingPathComponent("a.txt"))
        try Data("four".utf8).write(to: local.appendingPathComponent("b/inner/c.txt"))

        let roots = try UploadPlan.make([
            local.appendingPathComponent("a.txt"), local.appendingPathComponent("b"),
        ])
        let tree = UploadPlan.folder(named: "new", holding: roots)
        XCTAssertEqual(tree.items.map(\.item.name), ["new", "a.txt", "b", "inner", "c.txt"])
        XCTAssertEqual(tree.items.map(\.item.level), [0, 1, 1, 2, 3])
        XCTAssertEqual(tree.items[0].item.mode, 0o040700)
        XCTAssertEqual(tree.bytes, 7)
        XCTAssertEqual(tree.fileCount, 2)
        XCTAssertEqual(tree.folderCount, 3)
    }

    func testWriterRecreatesTreePermissionsAndLinks() async throws {
        let folder = try temporaryFolder()
        let events = WriterEvents()
        let writer = DownloadWriter(folder: folder) { events.append($0) }
        writer.addSession(1, requestedName: "top")
        feed(writer, [
            .item(session: 1, .init(kind: .folder, name: "top", level: 0)),
            .item(session: 1, .init(kind: .file, name: "run.sh", level: 1, dataSize: 3, mode: 0o100755)),
            .fileData(session: 1, Data("ok\n".utf8)),
            .item(session: 1, .init(kind: .symbolicLink, name: "link", level: 1, symbolicLinkTarget: "run.sh")),
            .item(session: 1, .init(kind: .file, name: "empty", level: 1)),
            .end(session: 1, status: 0),
        ])
        let finished = try await events.finished()
        XCTAssertNil(finished.error)
        let top = try XCTUnwrap(finished.url)
        XCTAssertEqual(try String(contentsOf: top.appendingPathComponent("run.sh"), encoding: .utf8), "ok\n")
        let mode = try FileManager.default.attributesOfItem(
            atPath: top.appendingPathComponent("run.sh").path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o755)
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: top.appendingPathComponent("link").path),
            "run.sh")
        XCTAssertTrue(FileManager.default.fileExists(atPath: top.appendingPathComponent("empty").path))
    }

    /// A dangling link followed by a file of the same name must not write
    /// through the link.
    func testWriterNeverWritesThroughALink() async throws {
        let folder = try temporaryFolder()
        let events = WriterEvents()
        let writer = DownloadWriter(folder: folder) { events.append($0) }
        writer.addSession(1, requestedName: "top")
        feed(writer, [
            .item(session: 1, .init(kind: .folder, name: "top", level: 0)),
            .item(session: 1, .init(kind: .symbolicLink, name: "x", level: 1, symbolicLinkTarget: "escaped")),
            .item(session: 1, .init(kind: .file, name: "x", level: 1, dataSize: 4)),
            .fileData(session: 1, Data("evil".utf8)),
            .end(session: 1, status: 0),
        ])
        let finished = try await events.finished()
        let top = try XCTUnwrap(finished.url)
        XCTAssertFalse(FileManager.default.fileExists(atPath: top.appendingPathComponent("escaped").path))
        XCTAssertEqual(try String(contentsOf: top.appendingPathComponent("x 2"), encoding: .utf8), "evil")
    }

    func testWriterKeepsLinksFromClimbingOutThroughOtherLinks() async throws {
        let folder = try temporaryFolder()
        let events = WriterEvents()
        let writer = DownloadWriter(folder: folder) { events.append($0) }
        writer.addSession(1, requestedName: "top")
        feed(writer, [
            .item(session: 1, .init(kind: .folder, name: "top", level: 0)),
            .item(session: 1, .init(kind: .folder, name: "sub", level: 1)),
            .item(session: 1, .init(kind: .symbolicLink, name: "here", level: 2, symbolicLinkTarget: ".")),
            .item(session: 1, .init(kind: .symbolicLink, name: "up", level: 2, symbolicLinkTarget: "../sibling")),
            .item(session: 1, .init(kind: .symbolicLink, name: "out", level: 2, symbolicLinkTarget: "here/../..")),
            .item(session: 1, .init(kind: .symbolicLink, name: "around", level: 2, symbolicLinkTarget: "here/..")),
            .end(session: 1, status: 0),
        ])
        let finished = try await events.finished()
        let sub = try XCTUnwrap(finished.url).appendingPathComponent("sub")
        let manager = FileManager.default
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: sub.appendingPathComponent("here").path), ".")
        XCTAssertEqual(try manager.destinationOfSymbolicLink(atPath: sub.appendingPathComponent("up").path), "../sibling")
        XCTAssertNil(try? manager.destinationOfSymbolicLink(atPath: sub.appendingPathComponent("out").path))
        XCTAssertNil(try? manager.destinationOfSymbolicLink(atPath: sub.appendingPathComponent("around").path))
        XCTAssertNotNil(finished.error)
    }

    /// A file promise moves the folder to whatever name Finder gives it, so
    /// a link must not find its way back in by the name it was staged under.
    func testWriterKeepsLinksInsideAFolderSavedUnderAnotherName() async throws {
        let events = WriterEvents()
        let writer = DownloadWriter(folder: try temporaryFolder()) { events.append($0) }
        writer.addSession(1, requestedName: "top")
        feed(writer, [
            .item(session: 1, .init(kind: .folder, name: "top", level: 0)),
            .item(session: 1, .init(kind: .folder, name: "sub", level: 1)),
            .item(session: 1, .init(
                kind: .symbolicLink, name: "back", level: 2, symbolicLinkTarget: "../../top/secret")),
            .item(session: 1, .init(kind: .symbolicLink, name: "self", level: 1, symbolicLinkTarget: "../top")),
            .end(session: 1, status: 0),
        ])
        let finished = try await events.finished()
        let staged = try XCTUnwrap(finished.url)

        // Saved as "renamed", next to a "top" that is not part of the download.
        let manager = FileManager.default
        let destination = try temporaryFolder()
        let sibling = destination.appendingPathComponent("top")
        try manager.createDirectory(at: sibling, withIntermediateDirectories: false)
        try Data("private".utf8).write(to: sibling.appendingPathComponent("secret"))
        let saved = destination.appendingPathComponent("renamed")
        try manager.moveItem(at: staged, to: saved)

        // fileExists follows links: neither may lead into the sibling.
        let back = saved.appendingPathComponent("sub/back").path
        let own = saved.appendingPathComponent("self").path
        XCTAssertFalse(manager.fileExists(atPath: back))
        XCTAssertFalse(manager.fileExists(atPath: own))
        XCTAssertNil(try? manager.destinationOfSymbolicLink(atPath: back))
        XCTAssertNil(try? manager.destinationOfSymbolicLink(atPath: own))
        XCTAssertNotNil(finished.error)
    }

    func testOnlyLeadingStepsUpAreTakenInALink() {
        let top = URL(fileURLWithPath: "/tmp/download/top", isDirectory: true)
        let sub = top.appendingPathComponent("sub", isDirectory: true)
        let safe = { (target: String, parent: URL) in
            DownloadWriter.isSafeLinkTarget(target, in: parent, within: top)
        }
        XCTAssertTrue(safe("file", sub))
        XCTAssertTrue(safe("./file", sub))
        XCTAssertTrue(safe("../other/file", sub))
        XCTAssertTrue(safe("..", sub))
        XCTAssertFalse(safe("../..", sub))
        XCTAssertFalse(safe("../../top/file", sub), "Back in by a name the saved folder may not keep")
        XCTAssertFalse(safe("../top", top))
        XCTAssertFalse(safe("file", top.deletingLastPathComponent()), "A link beside the folder")
        XCTAssertFalse(safe("d/..", top))
        XCTAssertFalse(safe("a/../b", sub))
        XCTAssertFalse(safe("/etc/hosts", sub))
        XCTAssertFalse(safe("", sub))
        XCTAssertFalse(safe("d/../\u{0301}x", sub), "A slash hidden inside a character")
    }

    func testWriterReportsMacErrors() async throws {
        let events = WriterEvents()
        let writer = DownloadWriter(folder: try temporaryFolder()) { events.append($0) }
        writer.addSession(1, requestedName: "top")
        feed(writer, [.end(session: 1, status: 0xffff_ffd5)])
        let finished = try await events.finished()
        XCTAssertNil(finished.url)
        XCTAssertNotNil(finished.error)
    }

    // MARK: - Only what was asked for

    func testRequestedNameIsTheEndOfThePath() {
        let name = VNCFileTransferController.requestedName(ofPath:)
        XCTAssertEqual(name("/Users/x/report.pdf"), "report.pdf")
        XCTAssertEqual(name("/Users/x/folder//"), "folder")
        XCTAssertEqual(name("/Users/x/folder/./"), "folder")
        XCTAssertEqual(name("/Users/x/a:b"), "a:b")
        XCTAssertEqual(name("/Users/x/.zshenv/"), ".zshenv")
        XCTAssertEqual(name("/Users/x/\u{0301}up"), "\u{0301}up", "The slash ends a component here too")
        for path in ["", "/", "//", "/.", "/..", "/Users/x/..", "/Users/x/../."] {
            XCTAssertNil(name(path), path)
        }
    }

    func testWriterRefusesATopLevelItemWithAnotherName() async throws {
        let kinds: [P.ItemKind] = [.file, .folder, .symbolicLink]
        for kind in kinds {
            for name in [".zshenv", "report.txt.command", "report.tx", "../report.txt", "", "report\u{200D}.txt"] {
                let result = try await download("report.txt", [
                    .item(session: 1, .init(
                        kind: kind, name: name, level: 0, dataSize: 4, symbolicLinkTarget: "a")),
                    .fileData(session: 1, Data("evil".utf8)),
                    .end(session: 1, status: 0),
                ])
                XCTAssertNil(result.url, name)
                XCTAssertNotNil(result.error, name)
                XCTAssertEqual(try contents(result.folder), [], name)
            }
        }
        // A path that tells no name takes nothing.
        let nameless = try await download(nil, [
            .item(session: 1, .init(kind: .folder, name: "File", level: 0)),
            .end(session: 1, status: 0),
        ])
        XCTAssertNil(nameless.url)
        XCTAssertEqual(try contents(nameless.folder), [])
    }

    func testWriterRefusesASecondTopLevelItem() async throws {
        for name in ["top", ".zshenv"] {
            let result = try await download("top", [
                .item(session: 1, .init(kind: .folder, name: "top", level: 0)),
                .item(session: 1, .init(kind: .file, name: "a", level: 1)),
                .item(session: 1, .init(kind: .file, name: name, level: 0, dataSize: 4)),
                .fileData(session: 1, Data("evil".utf8)),
                .end(session: 1, status: 0),
            ])
            XCTAssertNil(result.url)
            XCTAssertNotNil(result.error)
            XCTAssertEqual(try contents(result.folder), [])
        }
        // A link in the first place leaves nothing, but counts.
        let link = try await download("top", [
            .item(session: 1, .init(kind: .symbolicLink, name: "top", level: 0, symbolicLinkTarget: "/etc")),
            .item(session: 1, .init(kind: .folder, name: "top", level: 0)),
            .end(session: 1, status: 0),
        ])
        XCTAssertNil(link.url)
        XCTAssertEqual(try contents(link.folder), [])
    }

    func testWriterKeepsNestedItemsInTheirFolder() async throws {
        let result = try await download("top", [
            .item(session: 1, .init(kind: .folder, name: "top", level: 0)),
            .item(session: 1, .init(kind: .folder, name: "..", level: 1)),
            .item(session: 1, .init(kind: .file, name: "../../up", level: 2)),
            .item(session: 1, .init(kind: .file, name: "../\u{0301}up", level: 1)),
            .item(session: 1, .init(kind: .symbolicLink, name: "d", level: 1, symbolicLinkTarget: "File")),
            .item(session: 1, .init(kind: .folder, name: "D", level: 1)),
            .item(session: 1, .init(kind: .file, name: "through", level: 2)),
            .end(session: 1, status: 0),
        ])
        let top = try XCTUnwrap(result.url)
        XCTAssertEqual(try contents(result.folder), ["top"])
        XCTAssertEqual(try contents(top.appendingPathComponent("File")), ["..:..:up"], "Nothing came through the link")
        XCTAssertTrue(try contents(top).contains("..:\u{0301}up"))
    }

    func testOneRefusedItemEndsItsSessionAndLeavesTheOthers() async throws {
        let store = VNCDownloadStore(root: try temporaryFolder())
        let controller = VNCFileTransferController(downloadStore: store)
        let id = controller.startDownload(paths: ["/Users/x/a.txt", "/Users/x/b.txt"])
        // No end for the second: the Mac could go on without one.
        let messages: [P.ServerMessage] = [
            .item(session: 1, .init(kind: .file, name: "a.txt", level: 0)),
            .end(session: 1, status: 0),
            .item(session: 2, .init(kind: .file, name: ".zshenv", level: 0, dataSize: 4)),
            .fileData(session: 2, Data("evil".utf8)),
        ]
        for message in messages { controller.handle(message) { _ in } }
        for _ in 0..<200 where controller.transfers[0].isActive {
            try await Task.sleep(for: .milliseconds(10))
        }
        let transfer = try XCTUnwrap(controller.transfers.first)
        guard case .failed = transfer.state else { return XCTFail("\(transfer.state)") }
        XCTAssertEqual(transfer.localURLs.map(\.lastPathComponent), ["a.txt"])
        XCTAssertEqual(try contents(transfer.localURLs[0].deletingLastPathComponent()), ["a.txt"])
        controller.remove(id)
    }

    func testOrdinaryDownloadsStillWork() async throws {
        let composed = "Їжак й.txt".precomposedStringWithCanonicalMapping
        let decomposed = composed.decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(composed.utf8), Array(decomposed.utf8))
        let names = [
            // What was asked for, and what the Mac calls it.
            (composed, composed), (composed, decomposed), (decomposed, composed), (decomposed, decomposed),
            ("it's \"$x\".txt", "it's \"$x\".txt"), ("a:b", "a:b"), ("a:b", "a/b"),
            (".zshenv", ".zshenv"), ("REPORT.TXT", "Report.txt"),
        ]
        for (requested, sent) in names {
            let path = "/Users/x/\(requested)"
            let result = try await download(VNCFileTransferController.requestedName(ofPath: path), [
                .item(session: 1, .init(kind: .file, name: sent, level: 0, dataSize: 2)),
                .fileData(session: 1, Data("ok".utf8)),
                .end(session: 1, status: 0),
            ])
            XCTAssertNil(result.error, requested)
            XCTAssertEqual(try String(contentsOf: XCTUnwrap(result.url), encoding: .utf8), "ok")
        }
        let tree = try await download("папка", [
            .item(session: 1, .init(kind: .folder, name: "папка", level: 0)),
            .item(session: 1, .init(kind: .folder, name: "inner", level: 1)),
            .item(session: 1, .init(kind: .file, name: "empty", level: 2)),
            .item(session: 1, .init(kind: .symbolicLink, name: "link", level: 2, symbolicLinkTarget: "empty")),
            .item(session: 1, .init(kind: .file, name: ".hidden", level: 1)),
            .end(session: 1, status: 0),
        ])
        XCTAssertNil(tree.error)
        let top = try XCTUnwrap(tree.url)
        XCTAssertEqual(try contents(top), [".hidden", "inner"])
        XCTAssertEqual(try contents(top.appendingPathComponent("inner")), ["empty", "link"])
    }

    // MARK: - Quarantine

    #if os(macOS)
    func testEveryItemIsMarkedAsDownloaded() async throws {
        let result = try await download("Some.app", [
            .item(session: 1, .init(kind: .folder, name: "Some.app", level: 0)),
            .item(session: 1, .init(kind: .folder, name: "Contents", level: 1)),
            .item(session: 1, .init(kind: .file, name: "run", level: 2, dataSize: 2, mode: 0o107555)),
            .fileData(session: 1, Data("ok".utf8)),
            .item(session: 1, .init(kind: .file, name: "empty", level: 2, mode: 0o100400)),
            .item(session: 1, .init(kind: .symbolicLink, name: "link", level: 2, symbolicLinkTarget: "run")),
            .end(session: 1, status: 0),
        ])
        XCTAssertNil(result.error)
        let top = try XCTUnwrap(result.url)
        for path in ["", "Contents", "Contents/run", "Contents/empty", "Contents/link"] {
            let mark = quarantine(top.appendingPathComponent(path))
            XCTAssertTrue(mark?.hasPrefix("0081;") == true, "\(path): \(mark ?? "no mark")")
        }
        let attributes = try FileManager.default.attributesOfItem(
            atPath: top.appendingPathComponent("Contents/run").path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o555, "Executable, without setuid, setgid and sticky")
    }

    func testMarkingALinkLeavesItsTargetAlone() throws {
        let folder = try temporaryFolder()
        let file = folder.appendingPathComponent("local")
        try Data().write(to: file)
        let link = folder.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        try DownloadWriter.quarantine(link)
        XCTAssertNotNil(quarantine(link))
        XCTAssertNil(quarantine(file))
    }

    func testNothingUnmarkedIsHandedOver() async throws {
        struct NoMark: Error {}
        for unmarked in ["top", "inner", "file", "link"] {
            let result = try await download("top", [
                .item(session: 1, .init(kind: .folder, name: "top", level: 0)),
                .item(session: 1, .init(kind: .folder, name: "inner", level: 1)),
                .item(session: 1, .init(kind: .file, name: "file", level: 2, dataSize: 2)),
                .fileData(session: 1, Data("ok".utf8)),
                .item(session: 1, .init(kind: .symbolicLink, name: "link", level: 1, symbolicLinkTarget: "inner")),
                .end(session: 1, status: 0),
            ], mark: { if $0.lastPathComponent == unmarked { throw NoMark() } })
            XCTAssertNil(result.url, unmarked)
            XCTAssertNotNil(result.error, unmarked)
            XCTAssertEqual(try contents(result.folder), [], unmarked)
        }
    }

    private func quarantine(_ url: URL) -> String? {
        var value = [UInt8](repeating: 0, count: 256)
        let count = getxattr(url.path, "com.apple.quarantine", &value, value.count, 0, XATTR_NOFOLLOW)
        return count < 0 ? nil : String(decoding: value.prefix(count), as: UTF8.self)
    }
    #endif

    // MARK: - Helpers

    private func download(
        _ requestedName: String?,
        _ messages: [P.ServerMessage],
        mark: @escaping (URL) throws -> Void = DownloadWriter.quarantine
    ) async throws -> (folder: URL, url: URL?, error: String?) {
        let folder = try temporaryFolder()
        let events = WriterEvents()
        let writer = DownloadWriter(folder: folder, mark: mark) { events.append($0) }
        writer.addSession(1, requestedName: requestedName)
        feed(writer, messages)
        let finished = try await events.finished()
        return (folder, finished.url, finished.error)
    }

    private func contents(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private func reply(paths: [String], handle: UInt32 = 1) -> P.DragOutReply {
        P.DragOutReply(handle: handle, paths: paths, dragImagePNG: nil)
    }

    private func feed(_ writer: DownloadWriter, _ messages: [P.ServerMessage]) {
        for message in messages { writer.handle(message) {} }
    }

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("rootshell-transfer-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }
}

@MainActor
private final class WriterEvents {
    private var events: [DownloadWriter.Event] = []

    func append(_ event: DownloadWriter.Event) { events.append(event) }

    func finished() async throws -> (url: URL?, error: String?) {
        for _ in 0..<200 {
            for event in events {
                if case .finished(_, let url, let error) = event { return (url, error) }
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        struct Timeout: Error {}
        XCTFail("Writer never finished")
        throw Timeout()
    }
}
