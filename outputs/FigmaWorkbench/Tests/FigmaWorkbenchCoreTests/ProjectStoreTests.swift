import Foundation
import Darwin
import XCTest
@testable import FigmaWorkbenchCore

final class ProjectStoreTests: XCTestCase {
    private var temporary: URL!
    private var root: URL!
    private var store: ProjectStore!

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory.appendingPathComponent("figman-project-tests-\(UUID().uuidString)", isDirectory: true)
        root = temporary.appendingPathComponent("workspace", isDirectory: true)
        store = ProjectStore(root: root)
    }

    override func tearDownWithError() throws {
        if let root, FileManager.default.fileExists(atPath: root.path) { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        if let temporary, FileManager.default.fileExists(atPath: temporary.path) { try FileManager.default.removeItem(at: temporary) }
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ url: URL) throws -> String { try String(contentsOf: url, encoding: .utf8) }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    private func backupDirectories() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("backups"), includingPropertiesForKeys: nil)
    }
    private func backupProject(_ backup: URL) throws -> WorkspaceProject {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(WorkspaceProject.self, from: Data(contentsOf: backup.appendingPathComponent("project.json")))
    }

    private func writeCache(_ text: String, to url: URL, modifiedAt: Date) throws {
        try write(text, to: url)
        try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
    }

    func testBootstrapCreatesOneStableEmptyProjectAndIndex() throws {
        let catalog = try store.bootstrap()
        XCTAssertEqual(catalog.projects.count, 1)
        XCTAssertEqual(catalog.projects[0].name, "我的项目")
        XCTAssertNotNil(UUID(uuidString: catalog.projects[0].id))
        XCTAssertEqual(catalog.selectedProjectID, catalog.projects[0].id)
        let directory = try store.directory(for: catalog.selectedProjectID)
        XCTAssertEqual(directory.lastPathComponent, catalog.selectedProjectID)
        XCTAssertEqual(directory.deletingLastPathComponent().lastPathComponent, "projects")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        XCTAssertTrue(exists(root.appendingPathComponent("projects.json")))
        XCTAssertEqual(try store.bootstrap(), catalog)
        XCTAssertTrue(try backupDirectories().isEmpty)
    }

    func testPrivateContainerPermissionsTightenWithoutChangingDataOrExternalFolders() throws {
        let catalog = try store.bootstrap()
        let project = try store.directory(for: catalog.selectedProjectID)
        let managed = [root!, root.appendingPathComponent("projects"), root.appendingPathComponent("backups"), project]
        for directory in managed { XCTAssertEqual(try permissions(directory), 0o700) }
        try write("keep private project content", to: project.appendingPathComponent("workspace.json"))
        let external = temporary.appendingPathComponent("shared-export")
        try write("keep shared content", to: external.appendingPathComponent("readme.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: external.path)
        for directory in [root!, root.appendingPathComponent("projects"), project] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        }
        XCTAssertEqual(try store.bootstrap(), catalog)
        for directory in managed { XCTAssertEqual(try permissions(directory), 0o700) }
        XCTAssertEqual(try read(project.appendingPathComponent("workspace.json")), "keep private project content")
        XCTAssertEqual(try permissions(external), 0o755)
        XCTAssertEqual(try read(external.appendingPathComponent("readme.txt")), "keep shared content")
    }

    func testPrivateRootSymlinkCannotChangeTargetPermissionsOrContents() throws {
        let outside = temporary.appendingPathComponent("outside")
        try write("untouched", to: outside.appendingPathComponent("keep.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: outside.path)
        let alias = temporary.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: outside)
        XCTAssertThrowsError(try ProjectStore(root: alias).bootstrap()) {
            XCTAssertEqual($0 as? ProjectStoreError, .unsafePath)
        }
        XCTAssertEqual(try permissions(outside), 0o755)
        XCTAssertEqual(try read(outside.appendingPathComponent("keep.txt")), "untouched")
        XCTAssertFalse(exists(outside.appendingPathComponent("projects.json")))
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue & 0o7777
    }

    func testCreateSelectAndRenameKeepProjectsIsolatedAndRejectDuplicateNames() throws {
        let first = try store.bootstrap().projects[0]
        let firstDirectory = try store.directory(for: first.id)
        try write("first progress", to: firstDirectory.appendingPathComponent("workspace.json"))
        let created = try store.create(name: "  Android 改版  ")
        let second = try XCTUnwrap(created.projects.last)
        XCTAssertEqual(second.name, "Android 改版")
        XCTAssertEqual(created.selectedProjectID, second.id)
        let secondDirectory = try store.directory(for: second.id)
        XCTAssertNotEqual(firstDirectory, secondDirectory)
        XCTAssertFalse(exists(secondDirectory.appendingPathComponent("workspace.json")))
        try write("second progress", to: secondDirectory.appendingPathComponent("workspace.json"))
        XCTAssertEqual(try store.select(id: first.id).selectedProjectID, first.id)
        let renamed = try store.rename(id: second.id, name: " iOS 改版 ")
        XCTAssertEqual(renamed.projects.last?.name, "iOS 改版")
        XCTAssertEqual(renamed.projects.last?.createdAt, second.createdAt)
        XCTAssertEqual(renamed.selectedProjectID, first.id)
        XCTAssertEqual(try read(firstDirectory.appendingPathComponent("workspace.json")), "first progress")
        XCTAssertEqual(try read(secondDirectory.appendingPathComponent("workspace.json")), "second progress")
        XCTAssertThrowsError(try store.create(name: "ios 改版"))
        XCTAssertThrowsError(try store.rename(id: first.id, name: "iOS 改版"))
        for invalid in ["  ", String(repeating: "字", count: 61), "项目\n名称"] { XCTAssertThrowsError(try store.create(name: invalid)) }
        XCTAssertEqual(try store.bootstrap().projects.count, 2)
    }

    func testLegacyMigrationCopiesOnlyKnownDataAndKeepsOriginalsAndBackup() throws {
        let files = ["workspace.json": "legacy progress", "settings.json": "legacy settings", "previews/cover.png": "pixels", "AIExports/context.json": "design context", "organization/folders.json": "local folder links", "requirements/items.json": "linked PRDs", "requirements/tasks.json": "requirements and versions"]
        for (path, content) in files { try write(content, to: root.appendingPathComponent(path)) }
        try write("unrelated local file", to: root.appendingPathComponent("not-project-data.txt"))
        let catalog = try store.bootstrap()
        let project = catalog.projects[0]
        let destination = try store.directory(for: project.id)
        let backups = try backupDirectories()
        XCTAssertEqual(backups.count, 1)
        let backup = try XCTUnwrap(backups.first)
        XCTAssertEqual(try backupProject(backup), project)
        XCTAssertTrue(try read(backup.appendingPathComponent("reason.txt")).contains("legacy"))
        for (path, content) in files {
            XCTAssertEqual(try read(root.appendingPathComponent(path)), content)
            XCTAssertEqual(try read(destination.appendingPathComponent(path)), content)
            XCTAssertEqual(try read(backup.appendingPathComponent("data").appendingPathComponent(path)), content)
        }
        XCTAssertFalse(exists(destination.appendingPathComponent("not-project-data.txt")))
        XCTAssertFalse(exists(backup.appendingPathComponent("data/not-project-data.txt")))
        XCTAssertEqual(try store.bootstrap(), catalog)
        XCTAssertEqual(try backupDirectories().count, 1)
    }

    func testResetRetainsIdentitySelectionAndOtherProjectsWithRecoverableBackup() throws {
        let first = try store.bootstrap().projects[0]
        let firstDirectory = try store.directory(for: first.id)
        try write("old progress", to: firstDirectory.appendingPathComponent("workspace.json"))
        try write("old preview", to: firstDirectory.appendingPathComponent("previews/cover.png"))
        let second = try XCTUnwrap(store.create(name: "其他项目").projects.last)
        let secondDirectory = try store.directory(for: second.id)
        try write("other progress", to: secondDirectory.appendingPathComponent("workspace.json"))
        let backup = try store.reset(id: first.id)
        XCTAssertEqual(try backupProject(backup), first)
        XCTAssertTrue(try read(backup.appendingPathComponent("reason.txt")).contains("重置"))
        XCTAssertEqual(try read(backup.appendingPathComponent("data/workspace.json")), "old progress")
        XCTAssertEqual(try read(backup.appendingPathComponent("data/previews/cover.png")), "old preview")
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: firstDirectory.path).isEmpty)
        let catalog = try store.bootstrap()
        XCTAssertEqual(catalog.projects.first, first)
        XCTAssertEqual(catalog.selectedProjectID, second.id)
        XCTAssertEqual(try read(secondDirectory.appendingPathComponent("workspace.json")), "other progress")
    }

    func testRemoveSwitchesSelectionPreservesBackupAndGuardsLastProject() throws {
        let first = try store.bootstrap().projects[0]
        let second = try XCTUnwrap(store.create(name: "待移除").projects.last)
        let directory = try store.directory(for: second.id)
        try write("retain me", to: directory.appendingPathComponent("workspace.json"))
        let result = try store.remove(id: second.id)
        XCTAssertEqual(result.catalog.projects, [first])
        XCTAssertEqual(result.catalog.selectedProjectID, first.id)
        XCTAssertFalse(exists(directory))
        XCTAssertEqual(try backupProject(result.backupURL), second)
        XCTAssertEqual(try read(result.backupURL.appendingPathComponent("data/workspace.json")), "retain me")
        XCTAssertThrowsError(try store.directory(for: second.id))
        let count = try backupDirectories().count
        XCTAssertThrowsError(try store.remove(id: first.id)) { error in
            XCTAssertEqual(error as? ProjectStoreError, .cannotRemoveLastProject)
        }
        XCTAssertEqual(try backupDirectories().count, count)
        XCTAssertEqual(try store.bootstrap(), result.catalog)
    }

    func testClearPreviewsTouchesOnlyCacheAndAbsentCacheDoesNothing() throws {
        let id = try store.bootstrap().selectedProjectID
        let directory = try store.directory(for: id)
        for (path, value) in ["workspace.json": "progress", "settings.json": "settings", "AIExports/spec.json": "context", "previews/a.png": "image"] {
            try write(value, to: directory.appendingPathComponent(path))
        }
        let backup = try XCTUnwrap(store.clearPreviews(id: id))
        XCTAssertFalse(exists(directory.appendingPathComponent("previews")))
        XCTAssertEqual(try read(backup.appendingPathComponent("data/previews/a.png")), "image")
        XCTAssertFalse(exists(backup.appendingPathComponent("data/workspace.json")))
        XCTAssertEqual(try read(directory.appendingPathComponent("workspace.json")), "progress")
        XCTAssertEqual(try read(directory.appendingPathComponent("settings.json")), "settings")
        XCTAssertEqual(try read(directory.appendingPathComponent("AIExports/spec.json")), "context")
        XCTAssertTrue(try read(backup.appendingPathComponent("reason.txt")).contains("仅移出 previews"))
        let count = try backupDirectories().count
        XCTAssertNil(try store.clearPreviews(id: id))
        XCTAssertEqual(try backupDirectories().count, count)
    }

    func testPreviewCacheAgeCutoffsAreStrictAndUnknownDatesAreRetained() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(PreviewCacheAge.allCases.map(\.id), ["all", "olderThan7Days", "olderThan30Days", "olderThan90Days"])
        XCTAssertNil(PreviewCacheAge.all.cutoff(now: now))
        XCTAssertTrue(PreviewCacheAge.all.includes(modificationDate: nil, now: now), "显式清全部保持原有行为")
        for (age, days) in [(PreviewCacheAge.olderThan7Days, 7), (.olderThan30Days, 30), (.olderThan90Days, 90)] {
            let cutoff = try XCTUnwrap(age.cutoff(now: now))
            XCTAssertEqual(now.timeIntervalSince(cutoff), Double(days * 24 * 60 * 60))
            XCTAssertTrue(age.includes(modificationDate: cutoff.addingTimeInterval(-1), now: now))
            XCTAssertFalse(age.includes(modificationDate: cutoff, now: now))
            XCTAssertFalse(age.includes(modificationDate: cutoff.addingTimeInterval(1), now: now))
            XCTAssertFalse(age.includes(modificationDate: nil, now: now))
            XCTAssertFalse(age.includes(modificationDate: Date(timeIntervalSince1970: .nan), now: now))
            XCTAssertFalse(age.includes(modificationDate: now.addingTimeInterval(3600), now: now))
            XCTAssertEqual(try JSONDecoder().decode(PreviewCacheAge.self, from: JSONEncoder().encode(age)), age)
        }
    }

    func testEveryAgeOptionMovesOnlyFilesStrictlyBeforeCutoff() throws {
        _ = try store.bootstrap()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for age in [PreviewCacheAge.olderThan7Days, .olderThan30Days, .olderThan90Days] {
            let id = try store.create(name: age.title).selectedProjectID
            let previews = try store.directory(for: id).appendingPathComponent("previews")
            let cutoff = try XCTUnwrap(age.cutoff(now: now))
            try writeCache("old", to: previews.appendingPathComponent("old.png"), modifiedAt: cutoff.addingTimeInterval(-1))
            try writeCache("boundary", to: previews.appendingPathComponent("boundary.png"), modifiedAt: cutoff)
            try writeCache("recent", to: previews.appendingPathComponent("recent.png"), modifiedAt: cutoff.addingTimeInterval(1))
            XCTAssertEqual(try store.cacheSummary(id: id, age: age, now: now), PreviewCacheSummary(count: 1, bytes: 3))
            let backup = try XCTUnwrap(store.clearPreviews(id: id, age: age, now: now))
            XCTAssertEqual(try read(backup.appendingPathComponent("data/previews/old.png")), "old")
            XCTAssertFalse(exists(previews.appendingPathComponent("old.png")))
            XCTAssertEqual(try read(previews.appendingPathComponent("boundary.png")), "boundary")
            XCTAssertEqual(try read(previews.appendingPathComponent("recent.png")), "recent")
            XCTAssertEqual(try store.cacheSummary(id: id, age: age, now: now), PreviewCacheSummary())
            XCTAssertNil(try store.clearPreviews(id: id, age: age, now: now))
        }
    }

    func testAgeCleanupBacksUpNestedMatchesAndPreservesAllOtherProjectData() throws {
        let first = try store.bootstrap().projects[0]
        let directory = try store.directory(for: first.id)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-91 * 24 * 60 * 60)
        for (path, body) in ["workspace.json": "status and notes", "settings.json": "local settings", "AIExports/spec.json": "exported design"] {
            try write(body, to: directory.appendingPathComponent(path))
        }
        try writeCache("old", to: directory.appendingPathComponent("previews/old.png"), modifiedAt: old)
        try writeCache("nested", to: directory.appendingPathComponent("previews/nested/old.png"), modifiedAt: old)
        try writeCache("recent", to: directory.appendingPathComponent("previews/nested/new.png"), modifiedAt: now)
        let second = try XCTUnwrap(store.create(name: "无关项目").projects.last)
        let otherDirectory = try store.directory(for: second.id)
        try writeCache("unrelated cache", to: otherDirectory.appendingPathComponent("previews/old.png"), modifiedAt: old)
        let indexBefore = try Data(contentsOf: root.appendingPathComponent("projects.json"))
        XCTAssertEqual(try store.cacheSummary(id: first.id, age: .olderThan30Days, now: now), PreviewCacheSummary(count: 2, bytes: 9))

        let backup = try XCTUnwrap(store.clearPreviews(id: first.id, age: .olderThan30Days, now: now))
        XCTAssertEqual(try backupProject(backup), first)
        XCTAssertTrue(try read(backup.appendingPathComponent("reason.txt")).contains(PreviewCacheAge.olderThan30Days.title))
        XCTAssertEqual(try read(backup.appendingPathComponent("data/previews/old.png")), "old")
        XCTAssertEqual(try read(backup.appendingPathComponent("data/previews/nested/old.png")), "nested")
        XCTAssertFalse(exists(backup.appendingPathComponent("data/previews/nested/new.png")))
        XCTAssertFalse(exists(backup.appendingPathComponent("data/workspace.json")))
        XCTAssertEqual(try read(directory.appendingPathComponent("previews/nested/new.png")), "recent")
        XCTAssertEqual(try read(directory.appendingPathComponent("workspace.json")), "status and notes")
        XCTAssertEqual(try read(directory.appendingPathComponent("settings.json")), "local settings")
        XCTAssertEqual(try read(directory.appendingPathComponent("AIExports/spec.json")), "exported design")
        XCTAssertEqual(try read(otherDirectory.appendingPathComponent("previews/old.png")), "unrelated cache")
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("projects.json")), indexBefore)
        XCTAssertEqual(try store.cacheSummary(id: first.id), PreviewCacheSummary(count: 1, bytes: 6))
    }

    func testMissingAndUnmatchedCachesProduceNoBackupAndAllRemainsCompatible() throws {
        let id = try store.bootstrap().selectedProjectID
        let directory = try store.directory(for: id)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(try store.cacheSummary(id: id), PreviewCacheSummary())
        XCTAssertNil(try store.clearPreviews(id: id, age: .olderThan7Days, now: now))
        try writeCache("new", to: directory.appendingPathComponent("previews/new.png"), modifiedAt: now)
        XCTAssertEqual(try store.cacheSummary(id: id, age: .olderThan7Days, now: now), PreviewCacheSummary())
        XCTAssertNil(try store.clearPreviews(id: id, age: .olderThan7Days, now: now))
        XCTAssertTrue(try backupDirectories().isEmpty)
        let backup = try XCTUnwrap(store.clearPreviews(id: id))
        XCTAssertEqual(try read(backup.appendingPathComponent("data/previews/new.png")), "new")
        XCTAssertFalse(exists(directory.appendingPathComponent("previews")))
        XCTAssertEqual(try store.cacheSummary(id: id), PreviewCacheSummary())
    }

    func testCachePreflightRejectsLinksAndSpecialFilesBeforeMovingAnyCache() throws {
        let id = try store.bootstrap().selectedProjectID
        let directory = try store.directory(for: id)
        let previews = directory.appendingPathComponent("previews")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-100 * 24 * 60 * 60)
        try writeCache("inside", to: previews.appendingPathComponent("a-old.png"), modifiedAt: old)
        let outside = temporary.appendingPathComponent("outside.png")
        try writeCache("outside", to: outside, modifiedAt: old)
        let link = previews.appendingPathComponent("linked.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        XCTAssertThrowsError(try store.cacheSummary(id: id, age: .olderThan7Days, now: now))
        XCTAssertThrowsError(try store.clearPreviews(id: id, age: .olderThan7Days, now: now))
        XCTAssertThrowsError(try store.clearPreviews(id: id))
        XCTAssertTrue(try backupDirectories().isEmpty)
        XCTAssertEqual(try read(outside), "outside")
        XCTAssertEqual(try read(previews.appendingPathComponent("a-old.png")), "inside")
        try FileManager.default.removeItem(at: link)
        let fifo = previews.appendingPathComponent("special.pipe")
        XCTAssertEqual(mkfifo(fifo.path, mode_t(0o600)), 0)
        XCTAssertThrowsError(try store.cacheSummary(id: id))
        XCTAssertThrowsError(try store.clearPreviews(id: id, age: .olderThan7Days, now: now))
        XCTAssertTrue(try backupDirectories().isEmpty)
        XCTAssertEqual(try read(previews.appendingPathComponent("a-old.png")), "inside")
    }

    func testAgeCleanupRollsBackEarlierMovesWhenLaterFileCannotMove() throws {
        let id = try store.bootstrap().selectedProjectID
        let previews = try store.directory(for: id).appendingPathComponent("previews")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let old = now.addingTimeInterval(-100 * 24 * 60 * 60)
        try writeCache("first", to: previews.appendingPathComponent("a-old.png"), modifiedAt: old)
        let locked = previews.appendingPathComponent("locked")
        try writeCache("second", to: locked.appendingPathComponent("b-old.png"), modifiedAt: old)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path) }
        XCTAssertThrowsError(try store.clearPreviews(id: id, age: .olderThan7Days, now: now))
        XCTAssertEqual(try read(previews.appendingPathComponent("a-old.png")), "first")
        XCTAssertEqual(try read(locked.appendingPathComponent("b-old.png")), "second")
        XCTAssertTrue(try backupDirectories().isEmpty)
    }

    func testCorruptOrMissingIndexCannotSilentlyRecreateProjects() throws {
        let id = try store.bootstrap().selectedProjectID
        let directory = try store.directory(for: id)
        try write("keep", to: directory.appendingPathComponent("workspace.json"))
        let index = root.appendingPathComponent("projects.json")
        let corrupt = Data("{ corrupt project index".utf8)
        try corrupt.write(to: index)
        XCTAssertThrowsError(try store.bootstrap())
        XCTAssertThrowsError(try store.create(name: "不该创建"))
        XCTAssertEqual(try Data(contentsOf: index), corrupt)
        XCTAssertEqual(try read(directory.appendingPathComponent("workspace.json")), "keep")
        try FileManager.default.removeItem(at: index)
        XCTAssertThrowsError(try store.bootstrap())
        XCTAssertFalse(exists(index))
        XCTAssertEqual(try read(directory.appendingPathComponent("workspace.json")), "keep")
    }

    func testInvalidAndUnknownIDsCannotEscapeProjectDirectory() throws {
        let catalog = try store.bootstrap()
        let invalidIDs = ["..", "../projects.json", "/tmp", catalog.selectedProjectID + "/../other", UUID().uuidString]
        let indexBefore = try Data(contentsOf: root.appendingPathComponent("projects.json"))
        for id in invalidIDs {
            XCTAssertThrowsError(try store.directory(for: id))
            XCTAssertThrowsError(try store.select(id: id))
            XCTAssertThrowsError(try store.rename(id: id, name: "renamed"))
            XCTAssertThrowsError(try store.reset(id: id))
            XCTAssertThrowsError(try store.remove(id: id))
            XCTAssertThrowsError(try store.clearPreviews(id: id))
            XCTAssertThrowsError(try store.clearPreviews(id: id, age: .olderThan7Days))
            XCTAssertThrowsError(try store.cacheSummary(id: id))
        }
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("projects.json")), indexBefore)
        XCTAssertTrue(try backupDirectories().isEmpty)
    }

    func testManagedSymlinkCannotRedirectReadsOrCleanupOutsideProject() throws {
        let id = try store.bootstrap().selectedProjectID
        let directory = try store.directory(for: id)
        let outside = temporary.appendingPathComponent("outside", isDirectory: true)
        try write("outside content", to: outside.appendingPathComponent("keep.txt"))
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("previews"), withDestinationURL: outside)
        XCTAssertThrowsError(try store.clearPreviews(id: id))
        XCTAssertThrowsError(try store.clearPreviews(id: id, age: .olderThan30Days))
        XCTAssertThrowsError(try store.cacheSummary(id: id))
        XCTAssertEqual(try read(outside.appendingPathComponent("keep.txt")), "outside content")
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: outside)
        XCTAssertThrowsError(try store.directory(for: id))
        XCTAssertThrowsError(try store.reset(id: id))
        XCTAssertEqual(try read(outside.appendingPathComponent("keep.txt")), "outside content")
    }

    func testFailedIndexWriteRollsBackMovedProjectData() throws {
        _ = try store.bootstrap()
        let second = try XCTUnwrap(store.create(name: "回滚项目").projects.last)
        let directory = try store.directory(for: second.id)
        try write("must survive", to: directory.appendingPathComponent("workspace.json"))
        let originalIndex = try Data(contentsOf: root.appendingPathComponent("projects.json"))
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        XCTAssertThrowsError(try store.remove(id: second.id))
        XCTAssertEqual(try Data(contentsOf: root.appendingPathComponent("projects.json")), originalIndex)
        XCTAssertEqual(try read(directory.appendingPathComponent("workspace.json")), "must survive")
        XCTAssertEqual(try store.bootstrap().projects.count, 2)
        XCTAssertTrue(try backupDirectories().isEmpty)
    }
}
