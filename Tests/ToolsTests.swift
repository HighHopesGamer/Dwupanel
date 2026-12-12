import Foundation
import Testing

@Suite struct ArchiveTests {
    private func tree() throws -> Sandbox {
        let s = try Sandbox()
        try s.write(s.src, "2026/Styczeń/żółw.jpg", "zdjęcie", age: 100)
        try s.write(s.src, "2026/Luty/b.txt", String(repeating: "tekst ", count: 50_000), age: 200)
        try s.write(s.src, "2026/pusty.txt", "")
        try FileManager.default.createDirectory(atPath: s.src.appendingPath("2026/Pusty folder"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: s.src.appendingPath("2026/skrót"), withDestinationPath: "Luty/b.txt")
        return s
    }

    @Test(arguments: ArchiveFormat.allCases)
    func roundTrip(format: ArchiveFormat) throws {
        let s = try tree()
        let file = s.dst.appendingPath("paczka." + format.suffix)
        let made = try Archive.create(file, from: [s.src.appendingPath("2026")], format: format)
        #expect(made.issues.isEmpty)
        let names = Set(try Archive.list(file).map(\.path))
        #expect(names.isSuperset(of: ["2026", "2026/Styczeń/żółw.jpg", "2026/Pusty folder"]), "\(names)")
        let out = s.dst.appendingPath("out")
        try Sys.makeDirectory(out)
        let issues = try Archive.extract(file, to: out)
        #expect(issues.isEmpty, "\(issues)")
        #expect(try Sys.contentsEqual(s.src.appendingPath("2026"), out.appendingPath("2026"), token: CancelToken()))
        let info = try #require(try Sys.info(out.appendingPath("2026/Styczeń/żółw.jpg")))
        #expect(abs(info.modified - s.now.addingTimeInterval(-100).timeIntervalSince1970) <= 2)
        #expect(s.leftovers().isEmpty)
    }

    @Test func zipOpensWithSystemTools() throws {
        let s = try tree()
        let file = s.dst.appendingPath("a.zip")
        _ = try Archive.create(file, from: [s.src.appendingPath("2026")], format: .zip)
        #expect(try run("/usr/bin/unzip", ["-tq", file]) == 0)
        // Windows and Linux show "ń" properly only as one character, in names flagged as UTF-8.
        let script = """
        import sys, unicodedata, zipfile
        z = zipfile.ZipFile(sys.argv[1]).infolist()
        sys.exit(0 if any(not i.filename.isascii() for i in z) and all(i.filename.isascii() or (i.flag_bits & 0x800 and unicodedata.is_normalized('NFC', i.filename)) for i in z) else 1)
        """
        #expect(try run("/usr/bin/python3", ["-c", script, file]) == 0)
        #expect(try run("/usr/bin/ditto", ["-xk", file, s.dst.appendingPath("ditto")]) == 0)
        #expect(s.read(s.dst, "ditto/2026/Styczeń/żółw.jpg") == "zdjęcie")
    }

    @Test func readsZipMadeBySystem() throws {
        let s = try tree()
        let file = s.dst.appendingPath("a.zip")
        #expect(try run("/usr/bin/ditto", ["-ck", "--sequesterRsrc", "--keepParent", s.src.appendingPath("2026"), file]) == 0)
        let paths = try Archive.list(file).map(\.path)
        #expect(paths.contains("2026/Styczeń/żółw.jpg"))
        #expect(!paths.contains { $0.hasPrefix("__MACOSX") })
    }

    @Test func finderCompanionsAreDropped() throws {
        let s = try tree()
        _ = "x".withCString { setxattr(s.src.appendingPath("2026/pusty.txt"), "com.example.a", $0, 1, 0, 0) }
        let file = s.dst.appendingPath("a.zip"), out = s.dst.appendingPath("out")
        #expect(try run("/usr/bin/ditto", ["-ck", "--rsrc", "--keepParent", s.src.appendingPath("2026"), file]) == 0)
        try Sys.makeDirectory(out)
        _ = try Archive.extract(file, to: out)
        #expect(!(try Archive.list(file).contains { $0.path.fileName.hasPrefix("._") }))
        #expect(!(try Sys.list(out.appendingPath("2026")).contains { $0.hasPrefix("._") }))
        #expect(s.exists(out, "2026/pusty.txt"))
    }

    @Test func password() throws {
        let s = try tree()
        let file = s.dst.appendingPath("tajne.zip")
        _ = try Archive.create(file, from: [s.src.appendingPath("2026")], format: .zip, password: "hasło")
        let out = s.dst.appendingPath("out")
        try Sys.makeDirectory(out)
        #expect(throws: ArchiveError.passwordNeeded(wrong: false)) { try Archive.extract(file, to: out) }
        #expect(throws: ArchiveError.passwordNeeded(wrong: true)) { try Archive.test(file, password: "złe") }
        let good = s.dst.appendingPath("good")
        try Sys.makeDirectory(good)
        #expect(try Archive.extract(file, to: good, password: "hasło").isEmpty)
        #expect(s.read(good, "2026/Styczeń/żółw.jpg") == "zdjęcie")
    }

    @Test func partialExtractionDropsBase() throws {
        let s = try tree()
        let file = s.dst.appendingPath("a.zip"), out = s.dst.appendingPath("out")
        _ = try Archive.create(file, from: [s.src.appendingPath("2026")], format: .zip)
        try Sys.makeDirectory(out)
        _ = try Archive.extract(file, selection: ["2026/Styczeń"], base: "2026", to: out)
        #expect(s.read(out, "Styczeń/żółw.jpg") == "zdjęcie")
        #expect(try Sys.list(out) == ["Styczeń"])
    }

    @Test func neverReplacesExistingArchive() throws {
        let s = try tree()
        try s.write(s.dst, "a.zip", "ważne")
        #expect(throws: PosixError(code: EEXIST)) {
            try Archive.create(s.dst.appendingPath("a.zip"), from: [s.src.appendingPath("2026")], format: .zip)
        }
        #expect(s.read(s.dst, "a.zip") == "ważne")
        #expect(s.leftovers().isEmpty)
    }

    @Test func maliciousArchiveCannotEscape() throws {
        let s = try Sandbox()
        let script = """
        import zipfile, tarfile, io, sys
        z = zipfile.ZipFile(sys.argv[1], 'w')
        z.writestr('../ucieczka.txt', 'x'); z.writestr('/tmp/../../abs.txt', 'x'); z.writestr('ok.txt', 'dobry'); z.close()
        t = tarfile.open(sys.argv[2], 'w')
        l = tarfile.TarInfo('link'); l.type = tarfile.SYMTYPE; l.linkname = '../..'; t.addfile(l)
        f = tarfile.TarInfo('link/przez-link.txt'); f.size = 1; t.addfile(f, io.BytesIO(b'x')); t.close()
        """
        let zip = s.dst.appendingPath("z.zip"), tar = s.dst.appendingPath("t.tar"), out = s.dst.appendingPath("a/b/out")
        #expect(try run("/usr/bin/python3", ["-c", script, zip, tar]) == 0)
        try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let first = try Archive.extract(zip, to: out)
        let second = try Archive.extract(tar, to: out)
        #expect(first.contains { $0.reason == .unsafeName })
        #expect(!second.isEmpty)
        #expect(s.read(out, "ok.txt") == "dobry")
        #expect(try Sys.list(s.dst.appendingPath("a")) == ["b"])
        #expect(try Sys.list(s.dst.appendingPath("a/b")) == ["out"])
        #expect(try Sys.info(out.appendingPath("link"))?.kind != .symlink)
    }

    @Test func damagedArchiveIsReported() throws {
        let s = try Sandbox()
        let data = Data((0..<200_000).map { _ in UInt8.random(in: 0...255) })
        try data.write(to: URL(fileURLWithPath: s.src.appendingPath("a")))
        let file = s.dst.appendingPath("a.zip")
        _ = try Archive.create(file, from: [s.src.appendingPath("a")], format: .zip)
        var bytes = try Data(contentsOf: URL(fileURLWithPath: file))
        for i in 100_000..<100_050 { bytes[i] ^= 0xFF }
        try bytes.write(to: URL(fileURLWithPath: file))
        #expect(throws: ArchiveError.self) { try Archive.test(file) }
        let out = s.dst.appendingPath("out")
        try Sys.makeDirectory(out)
        #expect(try Archive.extract(file, to: out).map(\.reason) == [.damaged])
        #expect(try Sys.list(out).isEmpty)
    }

    @Test func plainGzip() throws {
        let s = try Sandbox()
        try s.write(s.dst, "notatki.txt", "treść")
        #expect(try run("/usr/bin/gzip", [s.dst.appendingPath("notatki.txt")]) == 0)
        let out = s.dst.appendingPath("out")
        try Sys.makeDirectory(out)
        #expect(try Archive.extract(s.dst.appendingPath("notatki.txt.gz"), to: out).isEmpty)
        #expect(s.read(out, "notatki.txt") == "treść")
    }

    private func run(_ tool: String, _ args: [String]) throws -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus
    }
}

@Suite struct SyncTests {
    @Test func bothDirectionsWithoutDeleting() throws {
        let s = try Sandbox()
        try s.gallery()
        let left = s.src.appendingPath("2026"), right = s.dst.appendingPath("2026")
        let sync = try SyncPlan.make(left: left, right: right)
        #expect(sync.sameCount == 1)
        #expect(sync.rows.filter { $0.direction == .toRight }.count == 3)
        #expect(sync.rows.filter { $0.direction == .toLeft }.count == 3)
        let all = Set(sync.rows.map(\.id))
        for d in [SyncPlan.Direction.toRight, .toLeft] {
            let r = TransferEngine.run(sync.plan(d, rows: all), options: TransferOptions(keepReplacedInTrash: false))
            #expect(r.issues.isEmpty, "\(r.issues)")
        }
        #expect(try Sys.contentsEqual(left, right, token: CancelToken()))
        #expect(s.read(left, "Luty/starsze.jpg") == "nowsza na dysku")
        #expect(s.read(right, "Styczeń/zmienione.jpg") == "po edycji")
        #expect(try SyncPlan.make(left: left, right: right).rows.isEmpty)
    }

    @Test func unfinishedFilesAreNotSynchronised() throws {
        let s = try Sandbox()
        try s.write(s.src, Planner.partialPrefix + "1234.part", "w trakcie")
        try s.write(s.src, Planner.partialPrefix + "abcd/plik", "w trakcie")
        try s.write(s.src, "gotowe", "x")
        #expect(try SyncPlan.make(left: s.src, right: s.dst).rows.map(\.name) == ["gotowe"])
    }

    @Test func onlyChosenRows() throws {
        let s = try Sandbox()
        try s.gallery()
        let left = s.src.appendingPath("2026"), right = s.dst.appendingPath("2026")
        let sync = try SyncPlan.make(left: left, right: right)
        let one = try #require(sync.rows.first { $0.name == "Marzec/a.jpg" })
        _ = TransferEngine.run(sync.plan(.toRight, rows: [one.id]), options: TransferOptions(keepReplacedInTrash: false))
        #expect(s.exists(right, "Marzec/a.jpg"))
        #expect(!s.exists(right, "Styczeń/nowe.jpg"))
    }
}

@Suite struct KeptVersionsTests {
    @Test func driveWithoutTrashKeepsReplacedVersionsInFolder() throws {
        let s = try Sandbox()
        try s.gallery()
        var plan = try s.plan()
        plan.targetHasTrash = false
        let r = TransferEngine.run(plan, options: TransferOptions())
        #expect(r.issues.isEmpty && r.replaced == 1)
        let root = s.dst.appendingPath(TransferEngine.archiveFolder)
        let stamp = try #require(try Sys.list(root).first)
        #expect(s.read(root, stamp + "/2026/Styczeń/zmienione.jpg") == "przed")
        #expect(s.read(s.dst, "2026/Styczeń/zmienione.jpg") == "po edycji")
        #expect(s.leftovers().isEmpty)
    }

    @Test func pausedOperationWaits() async throws {
        let token = CancelToken()
        token.setPaused(true)
        let task = Task.detached { token.isCancelled }
        try await Task.sleep(for: .milliseconds(50))
        token.setPaused(false)
        #expect(await task.value == false)
    }
}

@Suite struct ToolTests {
    @Test func masks() {
        #expect(Mask("*.jpg;*.PNG").matches("Żaba.JPG"))
        #expect(!Mask("*.jpg|*kopia*").matches("a kopia.jpg"))
        #expect(Mask("żab").matches("Żabka.txt".decomposedStringWithCanonicalMapping))
        #expect(Mask("").matches("cokolwiek") && Mask("*.*").matches("bezrozszerzenia"))
        #expect(Mask("img_????.jpg").matches("IMG_0001.jpg") && !Mask("img_????.jpg").matches("IMG_00012.jpg"))
    }

    @Test func checksumsRoundTripAndDetectChange() throws {
        let s = try Sandbox()
        try s.write(s.src, "d/a.txt", "abc")
        try s.write(s.src, "d/ze spacją.txt", "def")
        #expect(try Checksum.of(s.src.appendingPath("d/a.txt"), .md5) == "900150983cd24fb0d6963f7d28e17f72")
        #expect(try Checksum.of(s.src.appendingPath("d/a.txt"), .sfv) == "352441C2")
        for kind in ChecksumKind.allCases {
            let file = s.src.appendingPath("sumy." + kind.suffix)
            #expect(try Checksum.create(file, sources: [s.src.appendingPath("d")], kind: kind, token: CancelToken()) == 2)
            let ok = try Checksum.verify(file, token: CancelToken())
            #expect(ok.good == 2 && ok.issues.isEmpty, "\(kind)")
        }
        try s.write(s.src, "d/a.txt", "abd")
        #expect(try Checksum.verify(s.src.appendingPath("sumy.sha256"), token: CancelToken()).issues.map(\.reason) == [.checksumMismatch])
    }

    @Test func splitAndCombine() throws {
        let s = try Sandbox()
        let data = Data((0..<250_001).map { UInt8(truncatingIfNeeded: $0) })
        let file = s.src.appendingPath("film.mov")
        try data.write(to: URL(fileURLWithPath: file))
        #expect(try Splitter.split(file, into: s.dst, partSize: 100_000, token: CancelToken()) == 3)
        let out = try Splitter.combine(s.dst.appendingPath("film.mov.001"), into: s.dst, token: CancelToken())
        #expect(try Data(contentsOf: URL(fileURLWithPath: out)) == data)
        #expect(throws: PosixError(code: EEXIST)) { try Splitter.combine(s.dst.appendingPath("film.mov.001"), into: s.dst, token: CancelToken()) }
    }

    @Test func multiRename() throws {
        let s = try Sandbox()
        for (i, n) in ["a.jpg", "b.jpg", "c.jpg"].enumerated() { try s.write(s.src, n, "\(i)") }
        let p = { s.src.appendingPath($0) }
        let rule = RenameRule(name: "Wakacje [C]", start: 5, step: 5, digits: 3)
        #expect(rule.apply(to: p("a.jpg"), index: 1, modified: s.now, isFolder: false) == "Wakacje 010.jpg")
        #expect(RenameRule(name: "[N2-4]_[N1]").apply(to: p("abcdef.txt"), index: 0, modified: s.now, isFolder: false) == "bcd_a.txt")
        #expect(RenameRule(name: "[N]", find: "(\\d+)", replace: "<$1>", isRegex: true).apply(to: p("x12.txt"), index: 0, modified: s.now, isFolder: false) == "x<12>.txt")
        // Names may trade places.
        try MultiRename.perform([.init(from: p("a.jpg"), to: p("b.jpg")), .init(from: p("b.jpg"), to: p("a.jpg"))])
        #expect(s.read(s.src, "a.jpg") == "1" && s.read(s.src, "b.jpg") == "0")
        // Nothing is renamed when any target is taken.
        let bad = [MultiRename.Change(from: p("a.jpg"), to: p("z.jpg")), .init(from: p("b.jpg"), to: p("c.jpg"))]
        #expect(MultiRename.problems(bad) == [p("b.jpg"): .exists])
        #expect(throws: PosixError.self) { try MultiRename.perform(bad) }
        #expect(s.exists(s.src, "a.jpg") && s.read(s.src, "c.jpg") == "2")
        #expect(MultiRename.problems([.init(from: p("a.jpg"), to: p("x")), .init(from: p("b.jpg"), to: p("X"))]).count == 2)
    }

    @Test func searchAndDuplicates() throws {
        let s = try Sandbox()
        try s.write(s.src, "a/Żółty.txt", "To jest Ważna treść")
        try s.write(s.src, "a/b/kopia1.bin", "identyczne")
        try s.write(s.src, "kopia2.bin", "identyczne")
        try s.write(s.src, "inne.bin", "identyczna")
        let t = CancelToken()
        func names(_ q: SearchQuery) throws -> [String] { try FileFinder.search(s.src, q, token: t).map(\.fileName).sorted() }
        #expect(try names(SearchQuery(mask: "*.txt")) == ["Żółty.txt"])
        #expect(try names(SearchQuery(text: "ważna TREŚĆ")) == ["Żółty.txt"])
        #expect(try names(SearchQuery(mask: "*.bin", onlyDuplicates: true)) == ["kopia1.bin", "kopia2.bin"])
        #expect(try names(SearchQuery(minBytes: 15)) == ["Żółty.txt"])
        try "Zażółć".data(using: .utf16)!.write(to: URL(fileURLWithPath: s.src.appendingPath("u16.txt")))
        #expect(try names(SearchQuery(text: "zażółć")) == ["u16.txt"])
    }

    @Test func attributesAndComparison() throws {
        let s = try Sandbox()
        try s.write(s.src, "a", "jeden\ndwa\ntrzy")
        try s.write(s.src, "b", "jeden\nDWA\ntrzy")
        let a = s.src.appendingPath("a"), b = s.src.appendingPath("b")
        let old = try FileAttributes.read(a)
        var new = old
        new.isLocked = true
        new.permissions = 0o640
        new.modified = s.now.addingTimeInterval(-5000)
        try new.apply(to: a, changedFrom: old)
        #expect(try FileAttributes.read(a) == new)
        try old.apply(to: a, changedFrom: new)
        #expect(try FileAttributes.read(a) == old)
        guard case .text(let lines) = try FileComparison.compare(a, b) else { #expect(Bool(false)); return }
        #expect(lines.filter(\.isChanged).count == 1 && lines.count == 3)
        #expect(try FileComparison.compare(a, a) == .identical)
    }
}
