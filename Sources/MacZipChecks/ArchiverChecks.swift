import Foundation
import MacZipCore

private let fm = FileManager.default
private func isErr(_ e: ZipError) -> (Error) -> Bool { { ($0 as? ZipError) == e } }
private func isIO(_ e: Error) -> Bool { if case .io? = e as? ZipError { return true }; return false }
private func compress(_ inputs: [URL], _ pw: String? = nil, cancel: @escaping () -> Bool = { false }) throws -> CompressResult {
    try Archiver.compress(inputs: inputs, password: pw, progress: { _ in }, isCancelled: cancel)
}
private func extract(_ zip: URL, _ pw: String? = nil, cancel: @escaping () -> Bool = { false }) throws -> ExtractResult {
    try Archiver.extract(zip: zip, password: pw, progress: { _ in }, isCancelled: cancel)
}
private func children(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }
private func noTemp(_ dir: URL) -> Bool { !children(dir).contains { $0.contains("maczip-tmp") } }
private func write(_ s: String, _ url: URL) throws {
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(s.utf8).write(to: url)
}

func archiverChecks() {
    Harness.suite("Archiver") {
        let docs = URL(fileURLWithPath: "/tmp/프로젝트")
        Harness.expectEqual(Archiver.zipName(for: [docs.appendingPathComponent("a.txt")]), "a.txt.zip", "하나는 그 이름")
        Harness.expectEqual(Archiver.zipName(for: [docs.appendingPathComponent("a.txt"), docs.appendingPathComponent("b")]), "프로젝트.zip", "여러 개는 상위 폴더 이름")
        Harness.expectEqual(Archiver.zipName(for: [URL(fileURLWithPath: "/a"), URL(fileURLWithPath: "/b")]), "archive.zip", "최상위는 archive")
        try withTempDir { dir in
            // 왕복
            let src = dir.appendingPathComponent("자료")
            try write("문서 내용", src.appendingPathComponent("하위/문서.txt"))
            try write("", src.appendingPathComponent("빈 파일.txt"))
            try write("#!/bin/sh\necho hi\n", src.appendingPathComponent("run.sh"))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: src.appendingPathComponent("run.sh").path)
            try fm.createDirectory(at: src.appendingPathComponent("빈 폴더"), withIntermediateDirectories: true)

            for pw in [nil, "pw1234"] as [String?] {
                let c = try compress([src], pw)
                Harness.expectEqual(sh("/usr/bin/unzip", ["-tq"] + (pw.map { ["-P", $0] } ?? []) + [c.output.path]).status, 0, "unzip -t (\(pw ?? "암호 없음"))")
                let names = Set(pyInspect(c.output, password: pw).entries?.map(\.name) ?? [])
                Harness.expectEqual(names, ["자료/", "자료/하위/", "자료/하위/문서.txt", "자료/빈 파일.txt", "자료/run.sh", "자료/빈 폴더/"], "항목 이름")
                let x = try extract(c.output, pw)
                Harness.expect(x.failures.isEmpty, "실패 없음")
                Harness.expectEqual(sh("/usr/bin/diff", ["-r", src.path, x.output.path]).status, 0, "diff -r 왕복")
                let mode = (try fm.attributesOfItem(atPath: x.output.appendingPathComponent("run.sh").path)[.posixPermissions] as? NSNumber)?.intValue
                Harness.expectEqual(mode, 0o755, "실행 비트 왕복")
            }
            Harness.expectEqual(children(dir).filter { $0.hasSuffix(".zip") }, ["자료 2.zip", "자료.zip"], "같은 이름 zip 번호")

            // 이름 규칙
            let names = dir.appendingPathComponent("names")
            try write("x", names.appendingPathComponent("보고서.hwp"))
            try write("y", names.appendingPathComponent("b.txt"))
            Harness.expectEqual(try compress([names.appendingPathComponent("보고서.hwp")]).output.lastPathComponent, "보고서.hwp.zip", "단일 파일 이름")
            let two = [names.appendingPathComponent("보고서.hwp"), names.appendingPathComponent("b.txt")]
            Harness.expectEqual(try compress(two).output.lastPathComponent, "names.zip", "여러 항목은 상위 폴더 이름")
            Harness.expectEqual(try compress(two).output.lastPathComponent, "names 2.zip", "여러 항목 번호")

            // 제외 항목과 심볼릭 링크
            let junk = dir.appendingPathComponent("junk")
            try write("keep", junk.appendingPathComponent("keep.txt"))
            try write("x", junk.appendingPathComponent(".DS_Store"))
            try write("x", junk.appendingPathComponent("._keep.txt"))
            try write("x", junk.appendingPathComponent("__MACOSX/a.txt"))
            try fm.createSymbolicLink(atPath: junk.appendingPathComponent("link").path, withDestinationPath: "../../outside")
            let cj = try compress([junk])
            Harness.expectEqual(pyInspect(cj.output).entries?.map(\.name) ?? [], ["junk/", "junk/keep.txt"], "제외 항목")
            Harness.expectEqual(cj.skippedSymlinks, 1, "밖을 가리키는 심볼릭 링크 건너뜀")

            // (Review Focus 2) 출력이 입력 폴더 안에 생김
            let a = dir.appendingPathComponent("A")
            try write("x", a.appendingPathComponent("x.txt"))
            let ca = try compress([a.appendingPathComponent("x.txt"), a])
            Harness.expectEqual(ca.output.deletingLastPathComponent().lastPathComponent, "A", "출력 위치는 A 안")
            Harness.expectEqual(Set(pyInspect(ca.output).entries?.map(\.name) ?? []), ["x.txt", "A/", "A/x.txt"], "자기 자신 미포함")

            // 루트 이름 겹침
            let d1 = dir.appendingPathComponent("d1"), d2 = dir.appendingPathComponent("d2")
            try write("1", d1.appendingPathComponent("same.txt")); try write("2", d2.appendingPathComponent("SAME.txt"))
            let cs = try compress([d1.appendingPathComponent("same.txt"), d2.appendingPathComponent("SAME.txt")])
            Harness.expectEqual(pyInspect(cs.output).entries?.map(\.name) ?? [], ["same.txt", "SAME 2.txt"], "루트 이름 겹침")

            func rawZip(_ entries: [RawZipEntry], _ name: String) throws -> URL {
                let u = dir.appendingPathComponent(name)
                try buildRawZip(entries).write(to: u)
                return u
            }
            func e(_ n: String, _ s: String, crc: UInt32? = nil, pw: String? = nil) -> RawZipEntry {
                RawZipEntry(nameBytes: Array(n.utf8), data: Data(s.utf8), crcOverride: crc, passwordBytes: pw.map { Array($0.utf8) })
            }

            // (Review Focus 3) 중복 이름, 대소문자만 다른 이름
            let dup = try extract(rawZip([e("a.txt", "1"), e("a.txt", "2"), e("B.txt", "3"), e("b.txt", "4")], "dup.zip"))
            let files = children(dup.output)
            Harness.expectEqual(files.count, 4, "중복 이름 4개 모두 남음: \(files)")
            let contents = Set(files.compactMap { try? String(contentsOf: dup.output.appendingPathComponent($0), encoding: .utf8) })
            Harness.expectEqual(contents, ["1", "2", "3", "4"], "내용이 섞이지 않음")

            // (Review Focus 4) 쓸 수 없는 위치
            let ro = dir.appendingPathComponent("ro")
            try write("x", ro.appendingPathComponent("f.txt"))
            let roZip = try compress([ro.appendingPathComponent("f.txt")]).output
            try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: ro.path)
            Harness.expectThrows({ _ = try compress([ro.appendingPathComponent("f.txt")]) }, matching: isIO, "읽기 전용 폴더 압축")
            Harness.expectEqual(children(ro), ["f.txt", "f.txt.zip"], "반쪽 zip 없음")
            Harness.expectThrows({ _ = try extract(roZip) }, matching: isIO, "읽기 전용 폴더 해제")
            Harness.expect(noTemp(ro), "임시 폴더 없음")
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ro.path)

            // (Review Focus 5) 빈 폴더, 빈 zip
            let empty = dir.appendingPathComponent("빈")
            try fm.createDirectory(at: empty, withIntermediateDirectories: true)
            let ce = try compress([empty])
            Harness.expectEqual(pyInspect(ce.output).entries?.map(\.name) ?? [], ["빈/"], "빈 폴더 항목")
            let xe = try extract(ce.output)
            Harness.expectEqual(children(xe.output), [], "빈 폴더 복원")
            let xz = try extract(rawZip([], "empty.zip"))
            Harness.expectEqual(xz.extractedCount, 0, "빈 zip 해제")
            Harness.expect(children(xz.output).isEmpty, "빈 출력 폴더")

            // 비밀번호 오류
            let encZip = try rawZip([e("s.txt", "secret", pw: "right")], "enc.zip")
            Harness.expectThrows({ _ = try extract(encZip, "wrong") }, matching: isErr(.wrongPassword), "틀린 비밀번호")
            Harness.expectThrows({ _ = try extract(encZip, nil) }, matching: isErr(.passwordRequired), "비밀번호 필요")
            Harness.expect(!children(dir).contains("enc") && noTemp(dir), "비밀번호 오류 후 아무것도 남지 않음")
            Harness.expectEqual(try extract(encZip, "right").extractedCount, 1, "올바른 비밀번호")

            // 악의적 경로, CRC 오류
            let outside = "/tmp/maczip-evil-\(UUID().uuidString).txt"
            let evil = try extract(rawZip([e("../evil.txt", "x"), e(outside, "x"), e("ok.txt", "ok"),
                                           e("bad.txt", "bad", crc: 0x1234)], "evil.zip"))
            Harness.expect(!fm.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("evil.txt").path), "상위 폴더에 안 씀")
            Harness.expect(!fm.fileExists(atPath: outside), "절대 경로에 안 씀")
            Harness.expectEqual(evil.failures.filter { if case .unsafePath = $0.error { return true }; return false }.count, 2, "unsafePath 2건")
            Harness.expect(evil.failures.contains { $0.error == .crcMismatch(entry: "bad.txt") }, "CRC 실패 기록")
            Harness.expectEqual(children(evil.output), ["ok.txt"], "정상 항목만 남음")

            // 취소
            Harness.expectThrows({ _ = try compress([src], cancel: { true }) }, matching: isErr(.cancelled), "압축 취소")
            Harness.expect(!children(dir).contains("자료 3.zip"), "취소 후 zip 없음")
            let before = children(dir)
            Harness.expectThrows({ _ = try extract(dir.appendingPathComponent("자료.zip"), cancel: { true }) },
                                 matching: isErr(.cancelled), "해제 취소")
            Harness.expectEqual(children(dir), before, "취소 후 출력·임시 폴더 없음")

            // DropClassifier
            let zipDir = dir.appendingPathComponent("폴더.zip")
            try fm.createDirectory(at: zipDir, withIntermediateDirectories: true)
            Harness.expect(DropClassifier.mode(for: []) == nil, "빈 드롭")
            Harness.expect(DropClassifier.mode(for: [dir.appendingPathComponent("a.ZIP")]) == .extract, "zip 하나")
            Harness.expect(DropClassifier.mode(for: [zipDir]) == .compress, "zip 이름 폴더")
            Harness.expect(DropClassifier.mode(for: [encZip, src]) == .compress, "여러 항목")
            Harness.expect(DropClassifier.mode(for: [src]) == .compress, "폴더")

            // inspect
            sh("/usr/bin/zip", ["-q", "-P", "pw", "insp.zip", "자료.zip"], cwd: dir)
            let info = try Archiver.inspect(zip: dir.appendingPathComponent("insp.zip"))
            Harness.expect(info.isEncrypted && info.entryCount == 1, "inspect 암호화·개수")
            Harness.expectEqual(info.totalUncompressedBytes,
                                UInt64((try fm.attributesOfItem(atPath: dir.appendingPathComponent("자료.zip").path)[.size] as! NSNumber).intValue), "inspect 크기")
            let cpInfo = try Archiver.inspect(zip: rawZip([RawZipEntry(nameBytes: cp949Bytes("한글.txt"))], "cp.zip"))
            Harness.expectEqual(cpInfo.nameEncoding, .cp949, "inspect 인코딩")
        }
    }
}

/// zip 최상위 항목에 따라 결과를 어디에 놓는지.
func extractLayoutChecks() {
    Harness.suite("ExtractLayout") {
        try withTempDir { root in
            func run(_ entries: [RawZipEntry], _ zipName: String = "묶음.zip", existing: [String] = [],
                     quarantine: Data? = nil) throws -> (ExtractResult, URL, [String]) {
                let dir = root.appendingPathComponent(UUID().uuidString)
                for name in existing { try write("원래 내용", dir.appendingPathComponent(name)) }
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let zip = dir.appendingPathComponent(zipName)
                try buildRawZip(entries).write(to: zip)
                if let quarantine { Harness.expect(Quarantine.apply(quarantine, to: zip), "zip에 표시 붙이기") }
                let r = try extract(zip)
                return (r, dir, children(dir).filter { $0 != zipName })
            }
            func e(_ n: String, crc: UInt32? = nil) -> RawZipEntry {
                RawZipEntry(nameBytes: Array(n.utf8), data: Data(n.hasSuffix("/") ? "".utf8 : "새 내용".utf8), crcOverride: crc)
            }
            func link(_ n: String, _ target: String) -> RawZipEntry {
                RawZipEntry(nameBytes: Array(n.utf8), data: Data(target.utf8), unixMode: 0o120755)
            }
            func text(_ u: URL) -> String? { try? String(contentsOf: u, encoding: .utf8) }

            // 폴더 하나: 안에 든 폴더 이름으로 바로
            let (_, d1, c1) = try run([e("사진/"), e("사진/a.txt"), e("사진/b/c.txt")])
            Harness.expectEqual(c1, ["사진"], "폴더 하나는 그대로")
            Harness.expectEqual(children(d1.appendingPathComponent("사진")), ["a.txt", "b"], "폴더 내용")
            let (_, _, c1b) = try run([e("사진/a.txt")])
            Harness.expectEqual(c1b, ["사진"], "폴더 항목이 따로 없어도 폴더 하나")
            let (_, d1c, c1c) = try run([e("사진/a.txt")], existing: ["사진/old.txt"])
            Harness.expectEqual(c1c, ["사진", "사진 2"], "같은 폴더가 있으면 번호")
            Harness.expectEqual(children(d1c.appendingPathComponent("사진")), ["old.txt"], "기존 폴더와 섞지 않음")

            // 파일 하나: 현재 폴더에, 겹치면 (1), (2)
            let value = Data("0083;6b04d203;Safari;".utf8)
            let (r2, d2, c2) = try run([e("보고서.hwp")], quarantine: value)
            Harness.expectEqual(c2, ["보고서.hwp"], "파일 하나는 현재 폴더에")
            Harness.expectEqual(r2.output.lastPathComponent, "보고서.hwp", "결과는 그 파일")
            Harness.expectEqual(Quarantine.value(of: d2.appendingPathComponent("보고서.hwp")), value, "파일 하나도 격리 표시")
            let (_, d3, c3) = try run([e("a.txt")], existing: ["a.txt"])
            Harness.expectEqual(c3, ["a (1).txt", "a.txt"], "겹치면 (1)")
            Harness.expectEqual(text(d3.appendingPathComponent("a.txt")), "원래 내용", "기존 파일을 덮어쓰지 않음")
            Harness.expectEqual(text(d3.appendingPathComponent("a (1).txt")), "새 내용", "새 파일 내용")
            let (r4, _, _) = try run([e("a.txt")], existing: ["a.txt", "a (1).txt"])
            Harness.expectEqual(r4.output.lastPathComponent, "a (2).txt", "또 겹치면 (2)")
            let (r5, _, _) = try run([e("README")], existing: ["README"])
            Harness.expectEqual(r5.output.lastPathComponent, "README (1)", "확장자 없는 파일")
            let (r6, _, _) = try run([e("묶음.zip")])
            Harness.expectEqual(r6.output.lastPathComponent, "묶음 (1).zip", "zip 자신과 같은 이름")

            // 여러 항목: zip 이름 폴더
            for entries in [[e("a.txt"), e("b.txt")], [e("a/x.txt"), e("b/y.txt")], [e("a/x.txt"), e("b.txt")]] {
                Harness.expectEqual(try run(entries).2, ["묶음"], "여러 항목은 zip 이름 폴더")
            }
            Harness.expectEqual(try run([e("a.txt"), e("b.txt", crc: 1)]).2, ["묶음"], "일부만 풀려도 zip 이름 폴더")
            Harness.expectEqual(try run([e("a.txt"), e("../b.txt")]).2, ["묶음"], "위험한 항목이 섞이면 zip 이름 폴더")
            Harness.expectEqual(try run([e(".env")]).2, ["묶음"], "숨김 파일 하나는 폴더로 감쌈")

            // macOS 기본 압축의 __MACOSX는 풀지 않고, 개수에도 넣지 않는다.
            Harness.expectEqual(try run([e("a.txt"), e("__MACOSX/"), e("__MACOSX/._a.txt")]).2, ["a.txt"], "__MACOSX 빼고 파일 하나")
            Harness.expectEqual(try run([e("d/x.txt"), e("__MACOSX/d/._x.txt")]).2, ["d"], "__MACOSX 빼고 폴더 하나")
            let (_, dm, cm) = try run([e("a.txt"), e("b.txt"), e("__MACOSX/._a.txt")])
            Harness.expectEqual(cm, ["묶음"], "__MACOSX 빼도 여러 항목")
            Harness.expectEqual(children(dm.appendingPathComponent("묶음")), ["a.txt", "b.txt"], "여러 항목에서도 __MACOSX 없음")
            Harness.expectEqual(try run([e("__MACOSX/a.txt")]).2, ["__MACOSX"], "__MACOSX뿐이면 그대로 풂")
            Harness.expectEqual(try run([e("d/__MACOSX/x.txt")]).0.extractedCount, 1, "안쪽의 같은 이름 폴더는 유지")
            let real = root.appendingPathComponent("ditto")
            try write("내용", real.appendingPathComponent("문서.txt"))
            sh("/usr/bin/xattr", ["-w", "com.example.note", "메모", real.appendingPathComponent("문서.txt").path])
            let realZip = real.appendingPathComponent("실제.zip")
            sh("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", real.appendingPathComponent("문서.txt").path, realZip.path])
            Harness.expect(pyInspect(realZip).entries?.contains { $0.name.hasPrefix("__MACOSX/") } ?? false, "ditto zip에 __MACOSX가 있음")
            Harness.expectEqual(try extract(realZip).output.lastPathComponent, "문서 (1).txt", "ditto로 만든 zip")

            // 감싸던 폴더가 없어지면 밖을 가리키게 되는 링크
            Harness.expectEqual(try run([e("d/x.txt"), link("d/l", "../밖")]).2, ["묶음"], "폴더 밖을 가리키는 링크가 있으면 감쌈")
            Harness.expectEqual(try run([e("d/x.txt"), link("d/l", "x.txt")]).2, ["d"], "폴더 안 링크는 그대로")
        }
    }
}

/// 인터넷에서 받은 zip의 격리 표시(com.apple.quarantine)가 풀린 항목 전부에 옮겨지는지(Gatekeeper 우회 방지).
func quarantineChecks() {
    Harness.suite("Quarantine") {
        try withTempDir { dir in
            let src = dir.appendingPathComponent("받은 자료")
            try write("내용", src.appendingPathComponent("하위/문서.txt"))
            try write("#!/bin/sh\necho hi\n", src.appendingPathComponent("run.command"))
            try write("읽기 전용", src.appendingPathComponent("잠김.txt"))
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: src.appendingPathComponent("run.command").path)
            try fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: src.appendingPathComponent("잠김.txt").path)

            for pw in [nil, "pw1234"] as [String?] {
                let label = pw == nil ? "암호 없음" : "암호"
                let zip = try compress([src], pw).output
                // 표시 없는 zip: 결과에도 표시가 없어야 한다.
                let plain = try extract(zip, pw)
                Harness.expect(Quarantine.value(of: plain.output.appendingPathComponent("run.command")) == nil,
                               "표시 없는 zip은 표시를 붙이지 않음 (\(label))")
                try fm.removeItem(at: plain.output)

                let value = Data("0083;6b04d203;Safari;".utf8)
                Harness.expect(Quarantine.apply(value, to: zip), "zip에 표시 붙이기 (\(label))")
                let x = try extract(zip, pw)
                Harness.expect(x.failures.isEmpty, "실패 없음 (\(label))")
                var all = [x.output]
                if let walker = fm.enumerator(at: x.output, includingPropertiesForKeys: nil) {
                    for case let url as URL in walker { all.append(url) }
                }
                Harness.expectEqual(all.count, 5, "풀린 항목 수 (\(label))")
                for url in all {
                    Harness.expectEqual(Quarantine.value(of: url), value, "격리 표시: \(url.lastPathComponent) (\(label))")
                }
                let mode = (try fm.attributesOfItem(atPath: x.output.appendingPathComponent("잠김.txt").path)[.posixPermissions] as? NSNumber)?.intValue
                Harness.expectEqual(mode, 0o444, "읽기 전용 권한 유지 (\(label))")
                Harness.expect(noTemp(dir), "임시 폴더 없음 (\(label))")
                try fm.removeItem(at: x.output)
                try fm.removeItem(at: zip)
            }
        }
    }
}
