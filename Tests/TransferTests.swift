import Foundation
import Testing

/// A throw-away "source" and "destination" folder pair.
final class Sandbox {
    let root: String
    let src: String
    let dst: String
    let now = Date(timeIntervalSince1970: 1_780_000_000)

    init(destinationRoot: String? = nil) throws {
        root = NSTemporaryDirectory().appendingPath("dwupanel-\(UUID().uuidString)")
        src = root.appendingPath("src")
        dst = (destinationRoot ?? root).appendingPath("dst-\(UUID().uuidString.prefix(6))")
        for p in [src, dst] { try FileManager.default.createDirectory(atPath: p, withIntermediateDirectories: true) }
    }

    deinit {
        try? FileManager.default.removeItem(atPath: root)
        try? FileManager.default.removeItem(atPath: dst)
    }

    func write(_ base: String, _ path: String, _ text: String, age: TimeInterval = 0) throws {
        let full = base.appendingPath(path)
        try FileManager.default.createDirectory(atPath: full.parentPath, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: URL(fileURLWithPath: full))
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: full)
    }

    func read(_ base: String, _ path: String) -> String? {
        FileManager.default.contents(atPath: base.isEmpty ? path : base.appendingPath(path)).map { String(decoding: $0, as: UTF8.self) }
    }

    func exists(_ base: String, _ path: String) -> Bool { (try? Sys.info(base.appendingPath(path)))??.kind != nil }

    func plan(_ names: [String] = ["2026"], _ kind: TransferKind = .copy) throws -> TransferPlan {
        try Planner.makePlan(sources: names.map { src.appendingPath($0) }, destination: dst, kind: kind)
    }

    func transfer(_ policy: ConflictPolicy = .onlyNewer, _ kind: TransferKind = .copy,
                  names: [String] = ["2026"], trash: Bool = false, verify: Bool = false) throws -> TransferReport {
        TransferEngine.run(try plan(names, kind), options: TransferOptions(policy: policy, keepReplacedInTrash: trash, verify: verify))
    }

    /// No temporary files may survive an operation.
    func leftovers() -> [String] {
        (FileManager.default.enumerator(atPath: dst)?.allObjects as? [String] ?? []).filter { $0.contains(".dwupanel-") }
    }

    /// The scenario the app was made for.
    func gallery() throws {
        try write(src, "2026/Styczeń/nowe.jpg", "nowe")
        try write(src, "2026/Styczeń/zmienione.jpg", "po edycji", age: 10)
        try write(src, "2026/Styczeń/bez zmian.jpg", "takie samo", age: 500)
        try write(src, "2026/Luty/starsze.jpg", "stara wersja", age: 900)
        try write(src, "2026/Marzec/a.jpg", "marzec")
        try write(dst, "2026/Styczeń/zmienione.jpg", "przed", age: 1000)
        try write(dst, "2026/Styczeń/bez zmian.jpg", "takie samo", age: 500)
        try write(dst, "2026/Styczeń/tylko na dysku.jpg", "unikat")
        try write(dst, "2026/Luty/starsze.jpg", "nowsza na dysku", age: 5)
        try write(dst, "2026/Grudzień/tylko na dysku.jpg", "unikat 2")
    }
}

@Suite struct OnlyNewerTests {
    @Test func mergesGalleryFolder() throws {
        let s = try Sandbox()
        try s.gallery()
        let plan = try s.plan()
        #expect(plan.count(.missing) == 2)
        #expect(plan.count(.newer) == 1)
        #expect(plan.count(.same) == 1)
        #expect(plan.count(.older) == 1)

        let report = TransferEngine.run(plan, options: TransferOptions(keepReplacedInTrash: false))
        #expect(report.created == 2 && report.replaced == 1 && report.skipped == 2)
        #expect(report.issues.isEmpty)
        #expect(s.read(s.dst, "2026/Styczeń/nowe.jpg") == "nowe")
        #expect(s.read(s.dst, "2026/Styczeń/zmienione.jpg") == "po edycji")
        #expect(s.read(s.dst, "2026/Marzec/a.jpg") == "marzec")
        #expect(s.read(s.dst, "2026/Luty/starsze.jpg") == "nowsza na dysku")
        #expect(s.read(s.dst, "2026/Styczeń/tylko na dysku.jpg") == "unikat")
        #expect(s.read(s.dst, "2026/Grudzień/tylko na dysku.jpg") == "unikat 2")
        #expect(s.leftovers().isEmpty)
    }

    @Test func planningChangesNothing() throws {
        let s = try Sandbox()
        try s.gallery()
        _ = try s.plan()
        #expect(!s.exists(s.dst, "2026/Marzec"))
        #expect(s.read(s.dst, "2026/Styczeń/zmienione.jpg") == "przed")
    }

    @Test func secondRunHasNothingToDo() throws {
        let s = try Sandbox()
        try s.gallery()
        _ = try s.transfer()
        let summary = try s.plan().summary(.onlyNewer)
        #expect(!summary.hasWork)
    }

    @Test func keepsDatesAndPermissions() throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/a.sh", "x", age: 12345)
        chmod(s.src.appendingPath("2026/a.sh"), 0o750)
        try FileManager.default.setAttributes([.modificationDate: s.now.addingTimeInterval(-777)], ofItemAtPath: s.src.appendingPath("2026"))
        _ = try s.transfer()
        for p in ["2026", "2026/a.sh"] {
            let a = try #require(try Sys.info(s.src.appendingPath(p))), b = try #require(try Sys.info(s.dst.appendingPath(p)))
            #expect(abs(a.modified - b.modified) < 0.01)
        }
        let mode = try FileManager.default.attributesOfItem(atPath: s.dst.appendingPath("2026/a.sh"))[.posixPermissions] as? Int
        #expect(mode == 0o750)
    }

    @Test func dateToleranceAndSuspiciousSize() throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/a", "abc", age: 0)
        try s.write(s.dst, "2026/a", "xyz", age: 1.5)
        try s.write(s.src, "2026/b", "długi plik", age: 0)
        try s.write(s.dst, "2026/b", "urwany", age: 0)
        let plan = try s.plan()
        #expect(plan.count(.same) == 1 && plan.count(.sameDateOtherSize) == 1)
        _ = TransferEngine.run(plan, options: TransferOptions())
        #expect(s.read(s.dst, "2026/a") == "xyz")
        #expect(s.read(s.dst, "2026/b") == "urwany")
    }

    @Test func emptyFoldersAndLinks() throws {
        let s = try Sandbox()
        try FileManager.default.createDirectory(atPath: s.src.appendingPath("2026/pusty"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: s.src.appendingPath("2026/link"), withDestinationPath: "nie/ma/takiego")
        let report = try s.transfer()
        #expect(report.issues.isEmpty)
        #expect(s.exists(s.dst, "2026/pusty"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: s.dst.appendingPath("2026/link")) == "nie/ma/takiego")
    }
}

@Suite struct PolicyTests {
    @Test func onlyMissing() throws {
        let s = try Sandbox()
        try s.gallery()
        let r = try s.transfer(.onlyMissing)
        #expect(r.created == 2 && r.replaced == 0)
        #expect(s.read(s.dst, "2026/Styczeń/zmienione.jpg") == "przed")
    }

    @Test func keepBoth() throws {
        let s = try Sandbox()
        try s.gallery()
        let r = try s.transfer(.keepBoth)
        #expect(r.replaced == 0)
        #expect(s.read(s.dst, "2026/Styczeń/zmienione.jpg") == "przed")
        #expect(s.read(s.dst, "2026/Styczeń/zmienione 2.jpg") == "po edycji")
        #expect(s.read(s.dst, "2026/Luty/starsze 2.jpg") == "stara wersja")
        #expect(!s.exists(s.dst, "2026/Styczeń/bez zmian 2.jpg"))
    }

    @Test func overwriteAllStillKeepsExtraFiles() throws {
        let s = try Sandbox()
        try s.gallery()
        let r = try s.transfer(.overwriteAll)
        #expect(r.replaced == 3 && r.issues.isEmpty)
        #expect(s.read(s.dst, "2026/Luty/starsze.jpg") == "stara wersja")
        #expect(s.read(s.dst, "2026/Grudzień/tylko na dysku.jpg") == "unikat 2")
    }

    @Test(arguments: ConflictPolicy.allCases)
    func folderNeverReplacesFileOrViceVersa(policy: ConflictPolicy) throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/x", "plik")
        try s.write(s.dst, "2026/x/w środku.txt", "ważne", age: 9999)
        try s.write(s.src, "2026/y/w środku.txt", "nowe")
        try s.write(s.dst, "2026/y", "plik na dysku", age: 9999)
        _ = try s.transfer(policy)
        #expect(s.read(s.dst, "2026/x/w środku.txt") == "ważne")
        #expect(s.read(s.dst, "2026/y") == "plik na dysku")
        #expect(s.leftovers().isEmpty)
    }
}

@Suite struct SafetyTests {
    @Test func cancelledCopyLeavesOldVersion() throws {
        let s = try Sandbox()
        try s.write(s.dst, "2026/a", "stara", age: 100)
        try s.write(s.src, "2026/a", "nowa")
        let plan = try s.plan(), token = CancelToken()
        let r = TransferEngine.run(plan, options: TransferOptions(keepReplacedInTrash: false), token: token) { _ in token.cancel() }
        #expect(r.cancelled && r.replaced == 0)
        #expect(s.read(s.dst, "2026/a") == "stara")
        #expect(s.leftovers().isEmpty)
    }

    @Test func targetChangedAfterPlanningIsNotReplaced() throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/a", "nowa")
        try s.write(s.dst, "2026/a", "stara", age: 100)
        try s.write(s.src, "2026/b", "nowa")
        let plan = try s.plan()
        try s.write(s.dst, "2026/a", "zmieniona w międzyczasie", age: 1)
        try s.write(s.dst, "2026/b", "pojawił się")
        let r = TransferEngine.run(plan, options: TransferOptions())
        #expect(r.issues.map(\.reason).contains(.targetChanged))
        #expect(r.issues.map(\.reason).contains(.targetAppeared))
        #expect(s.read(s.dst, "2026/a") == "zmieniona w międzyczasie")
        #expect(s.read(s.dst, "2026/b") == "pojawił się")
    }

    @Test func unreadableFileIsReportedAndRestContinues() throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/a", "tajne")
        try s.write(s.src, "2026/b", "ok")
        try s.write(s.dst, "2026/a", "stara", age: 100)
        chmod(s.src.appendingPath("2026/a"), 0)
        let r = try s.transfer()
        #expect(r.issues.count == 1)
        #expect(r.created == 1)
        #expect(s.read(s.dst, "2026/a") == "stara")
        #expect(s.leftovers().isEmpty)
    }

    @Test func lockedFiles() throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/nowy", "zablokowany")
        try s.write(s.src, "2026/a", "nowa")
        try s.write(s.dst, "2026/a", "zablokowana na dysku", age: 100)
        lchflags(s.src.appendingPath("2026/nowy"), UInt32(UF_IMMUTABLE))
        lchflags(s.dst.appendingPath("2026/a"), UInt32(UF_IMMUTABLE))
        let r = try s.transfer()
        #expect(s.read(s.dst, "2026/nowy") == "zablokowany")
        #expect(s.read(s.dst, "2026/a") == "zablokowana na dysku")
        #expect(r.issues.count == 1)
        #expect(s.leftovers().isEmpty)
        for p in [s.src.appendingPath("2026/nowy"), s.dst.appendingPath("2026/nowy"), s.dst.appendingPath("2026/a")] { lchflags(p, 0) }
    }

    @Test func refusesDangerousTargets() throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/sub/a", "x")
        let folder = s.src.appendingPath("2026")
        #expect(throws: PlanError.intoItself) {
            try Planner.makePlan(sources: [folder], destination: folder.appendingPath("sub"), kind: .copy)
        }
        #expect(throws: PlanError.sameFolder) {
            try Planner.makePlan(sources: [folder], destination: s.src, kind: .move)
        }
        #expect(throws: PlanError.destinationNotFolder) {
            try Planner.makePlan(sources: [folder], destination: s.root.appendingPath("brak"), kind: .copy)
        }
    }

    @Test func packageIsReplacedOnlyAsAWhole() throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/A.app/Contents/x", "nowe")
        try s.write(s.dst, "2026/A.app/Contents/x", "stare", age: 1000)
        try s.write(s.dst, "2026/A.app/Contents/tylko tu", "y", age: 1000)
        let plan = try s.plan()
        #expect(plan.items.count == 1 && plan.items[0].isBundle && plan.items[0].relation == .newer)
        // Without a Trash the old package could not be recovered, so it must stay.
        let r = TransferEngine.run(plan, options: TransferOptions(keepReplacedInTrash: false))
        #expect(r.issues.map(\.reason) == [.bundleNeedsTrash])
        #expect(s.read(s.dst, "2026/A.app/Contents/x") == "stare")
    }

    @Test func largeFileReportsProgress() throws {
        let image = try DiskImage(format: "APFS", megabytes: 80)
        let s = try Sandbox(destinationRoot: image.mount)
        let data = Data((0..<(20 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try FileManager.default.createDirectory(atPath: s.src.appendingPath("2026"), withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: s.src.appendingPath("2026/film.mov")))
        var last: Int64 = 0
        var monotonic = true
        let r = TransferEngine.run(try s.plan(), options: TransferOptions(verify: true)) {
            if $0.doneBytes < last { monotonic = false }
            last = $0.doneBytes
        }
        #expect(r.created == 1 && r.issues.isEmpty && monotonic && last == Int64(data.count))
        #expect(FileManager.default.contents(atPath: s.dst.appendingPath("2026/film.mov")) == data)
    }
}

@Suite struct MoveTests {
    @Test func sameVolumeMergeLeavesSkippedFilesInPlace() throws {
        let s = try Sandbox()
        try s.gallery()
        let r = try s.transfer(.onlyNewer, .move)
        #expect(r.issues.isEmpty)
        #expect(s.read(s.dst, "2026/Styczeń/zmienione.jpg") == "po edycji")
        #expect(!s.exists(s.src, "2026/Styczeń/zmienione.jpg"))
        #expect(!s.exists(s.src, "2026/Marzec"))
        #expect(s.read(s.src, "2026/Styczeń/bez zmian.jpg") == "takie samo")
        #expect(s.read(s.src, "2026/Luty/starsze.jpg") == "stara wersja")
        #expect(s.read(s.dst, "2026/Grudzień/tylko na dysku.jpg") == "unikat 2")
    }

    @Test func wholeFolderIsRenamed() throws {
        let s = try Sandbox()
        try s.write(s.src, "2026/a/b", "x")
        let r = try s.transfer(.onlyNewer, .move)
        #expect(r.created == 1)
        #expect(s.read(s.dst, "2026/a/b") == "x")
        #expect(!s.exists(s.src, "2026"))
    }
}

/// External drives are often exFAT, which has coarse dates and no atomic swap.
final class DiskImage {
    let mount: String
    private let file: String

    init(format: String, megabytes: Int) throws {
        let base = NSTemporaryDirectory().appendingPath("dwupanel-dmg-\(UUID().uuidString)")
        file = base + ".dmg"
        mount = base + "-mnt"
        try Self.hdiutil(["create", "-size", "\(megabytes)m", "-fs", format, "-volname", "KOMTEST", file])
        try Self.hdiutil(["attach", "-nobrowse", "-mountpoint", mount, file])
    }

    var trash: String { mount.appendingPath(".Trashes/\(getuid())") }

    deinit {
        try? Self.hdiutil(["detach", "-force", mount])
        unlink(file)
    }

    private static func hdiutil(_ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        if p.terminationStatus != 0 { throw PosixError(code: p.terminationStatus) }
    }
}

@Suite(.serialized) struct OtherVolumeTests {
    @Test(arguments: ["ExFAT", "MS-DOS FAT32", "APFS", "HFS+"], [false, true])
    func galleryOnExternalDisk(format: String, trash: Bool) throws {
        let image = try DiskImage(format: format, megabytes: 60)
        let s = try Sandbox(destinationRoot: image.mount)
        try s.gallery()
        let r = try s.transfer(trash: trash, verify: true)
        #expect(r.created == 2 && r.replaced == 1 && r.skipped == 2, "\(r)")
        #expect(r.issues.isEmpty, "\(r.issues)")
        #expect(s.read(s.dst, "2026/Styczeń/zmienione.jpg") == "po edycji")
        #expect(s.read(s.dst, "2026/Luty/starsze.jpg") == "nowsza na dysku")
        #expect(s.read(s.dst, "2026/Styczeń/tylko na dysku.jpg") == "unikat")
        #expect(s.leftovers().isEmpty)
        #expect(try !s.plan().summary(.onlyNewer).hasWork)
        if trash {
            let old = image.trash.appendingPath("zmienione.jpg")
            #expect(s.read("", old) == "przed", "old version should be in the volume's Trash")
        }
    }

    @Test(arguments: ["ExFAT", "APFS"])
    func replacedPackageIsRecoverable(format: String) throws {
        let image = try DiskImage(format: format, megabytes: 60)
        let s = try Sandbox(destinationRoot: image.mount)
        try s.write(s.src, "2026/A.app/Contents/x", "nowe")
        try s.write(s.dst, "2026/A.app/Contents/x", "stare", age: 1000)
        try s.write(s.dst, "2026/A.app/Contents/tylko tu", "y", age: 1000)
        let r = try s.transfer(trash: true, verify: true)
        #expect(r.replaced == 1 && r.issues.isEmpty, "\(r.issues)")
        #expect(s.read(s.dst, "2026/A.app/Contents/x") == "nowe")
        #expect(s.read(image.trash, "A.app/Contents/tylko tu") == "y")
    }

    @Test func moveToOtherVolumeRemovesOnlyVerifiedOriginals() throws {
        let image = try DiskImage(format: "ExFAT", megabytes: 60)
        let s = try Sandbox(destinationRoot: image.mount)
        try s.gallery()
        let r = try s.transfer(.onlyNewer, .move)
        #expect(r.issues.isEmpty, "\(r.issues)")
        #expect(s.read(s.dst, "2026/Marzec/a.jpg") == "marzec")
        #expect(!s.exists(s.src, "2026/Marzec"))
        #expect(s.read(s.src, "2026/Styczeń/bez zmian.jpg") == "takie samo")
    }

    @Test func fullDiskKeepsEverything() throws {
        let image = try DiskImage(format: "ExFAT", megabytes: 20)
        let s = try Sandbox(destinationRoot: image.mount)
        try s.write(s.dst, "2026/film", "stara wersja", age: 100)
        try FileManager.default.createDirectory(atPath: s.src.appendingPath("2026"), withIntermediateDirectories: true)
        try Data(count: 40 << 20).write(to: URL(fileURLWithPath: s.src.appendingPath("2026/film")))
        let plan = try s.plan()
        #expect(plan.lacksSpace(.onlyNewer))
        let r = TransferEngine.run(plan, options: TransferOptions())
        #expect(r.issues.map(\.reason) == [.system(ENOSPC)])
        #expect(s.read(s.dst, "2026/film") == "stara wersja")
        #expect(s.leftovers().isEmpty)
    }
}
