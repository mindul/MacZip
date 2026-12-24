import Foundation
import MacZipCore

private let fm = FileManager.default
private func compress(_ inputs: [URL], progress: (ArchiveProgress) -> Void = { _ in }) throws -> CompressResult {
    try Archiver.compress(inputs: inputs, password: nil, progress: progress, isCancelled: { false })
}
private func extract(_ zip: URL) throws -> ExtractResult {
    try Archiver.extract(zip: zip, password: nil, progress: { _ in }, isCancelled: { false })
}
private func children(_ dir: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).sorted() }

/// 실패를 성공처럼 보이거나 불완전한 결과를 남기지 않는지.
func robustnessChecks() {
    Harness.suite("Robustness") {
        // 압축하는 동안에는 최종 이름의 zip이 보이지 않아야 한다(강제 종료돼도 깨진 zip이 남지 않게).
        try withTempDir { dir in
            let src = dir.appendingPathComponent("a.txt")
            try Data("내용".utf8).write(to: src)
            var seenEarly = false, steps = 0
            let r = try compress([src], progress: { _ in
                steps += 1
                if fm.fileExists(atPath: dir.appendingPathComponent("a.txt.zip").path) { seenEarly = true }
            })
            Harness.expect(steps > 0 && !seenEarly, "압축 중에는 최종 이름의 zip이 없음")
            Harness.expectEqual(r.output.lastPathComponent, "a.txt.zip", "끝나면 최종 이름")
            Harness.expectEqual(children(dir), ["a.txt", "a.txt.zip"], "임시 파일이 남지 않음")
        }

        // 담을 항목이 없으면(링크만 고른 경우) 빈 zip을 만들지 않는다.
        try withTempDir { dir in
            let link = dir.appendingPathComponent("link")
            try fm.createSymbolicLink(atPath: link.path, withDestinationPath: "target")
            Harness.expectThrows({ _ = try compress([link]) }, matching: {
                ($0 as? ZipError)?.userMessage.contains("심볼릭 링크") == true
            }, "링크만 고르면 이유를 알림")
            Harness.expectEqual(children(dir), ["link"], "빈 zip 없음")
        }

        // 하나도 풀지 못하면 빈 폴더를 남기지 않고 사유와 함께 실패한다.
        try withTempDir { dir in
            let zip = dir.appendingPathComponent("x.zip")
            try buildRawZip(["a.txt", "b.txt"].map { RawZipEntry(nameBytes: Array($0.utf8), data: Data("x".utf8), method: 14) }).write(to: zip)
            Harness.expectThrows({ _ = try extract(zip) }, matching: {
                ($0 as? ZipError)?.userMessage.contains("지원하지 않는 압축 방식입니다 (2개): a.txt, b.txt") == true
            }, "전부 실패하면 사유를 알림")
            Harness.expectEqual(children(dir), ["x.zip"], "빈 폴더 없음")
        }

        // 디스크가 가득 차면 일부만 풀고 넘어가지 않는다.
        try withTempDir { dir in
            let src = dir.appendingPathComponent("src"), mount = dir.appendingPathComponent("mnt")
            for d in [src, mount] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
            for i in 0..<6 { try Data(count: 4_000_000).write(to: src.appendingPathComponent("z\(i).bin")) }
            let made = try compress([src]).output
            let image = dir.appendingPathComponent("disk.dmg").path
            Harness.expectEqual(sh("/usr/bin/hdiutil", ["create", "-size", "12m", "-fs", "HFS+", "-volname", "maczip-checks", image]).status, 0, "작은 디스크 만들기")
            let attached = sh("/usr/bin/hdiutil", ["attach", image, "-nobrowse", "-noautoopen", "-mountpoint", mount.path]).status
            Harness.expectEqual(attached, 0, "작은 디스크 연결")
            guard attached == 0 else { return }
            defer { sh("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
            let zip = mount.appendingPathComponent("src.zip")
            try fm.copyItem(at: made, to: zip)
            Harness.expectThrows({ _ = try extract(zip) }, matching: {
                ($0 as? ZipError)?.userMessage.hasPrefix("디스크 공간이 부족합니다") == true
            }, "디스크 부족을 알림")
            Harness.expectEqual(children(mount).filter { !$0.hasPrefix(".") || $0.contains("maczip") }, ["src.zip"], "풀다 만 폴더 없음")
            // 압축할 때도 마찬가지: 압축되지 않는 내용으로 디스크를 넘긴다.
            let noise = mount.appendingPathComponent("noise.jpg")
            var random = Data(count: 7_000_000)
            random.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
            try random.write(to: noise)
            Harness.expectThrows({ _ = try compress([noise]) }, matching: {
                ($0 as? ZipError)?.userMessage.hasPrefix("디스크 공간이 부족합니다") == true
            }, "압축 중 디스크 부족을 알림")
        }

        // FIFO 같은 특수 파일은 여는 순간 영원히 멈출 수 있으므로(취소도 안 됨) 열지 않고 실패한다.
        try withTempDir { dir in
            let src = dir.appendingPathComponent("f")
            try fm.createDirectory(at: src, withIntermediateDirectories: true)
            Harness.expectEqual(mkfifo(src.appendingPathComponent("pipe").path, 0o644), 0, "FIFO 만들기")
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var thrown: Error?
            Thread.detachNewThread {
                do { _ = try compress([src]) } catch { thrown = error }
                done.signal()
            }
            let finished = done.wait(timeout: .now() + 5) == .success
            Harness.expect(finished, "FIFO가 있어도 멈추지 않음")
            if finished { Harness.expect((thrown as? ZipError)?.userMessage.contains("pipe") == true, "읽을 수 없는 파일을 알림") }
        }

        // 항목 수 한도는 크기 한도와 다른 문구로 알린다.
        try withTempDir { dir in
            let w = try ZipWriter(destination: dir.appendingPathComponent("many.zip"))
            Harness.expectThrows({
                for i in 0..<65_535 { try w.addDirectory(entryName: "d\(i)", modified: Date(), unixMode: 0o755) }
            }, matching: {
                let m = ($0 as? ZipError)?.userMessage ?? ""
                return m.contains("65,534개") && !m.contains("4GB")
            }, "항목이 너무 많음")
        }

        // Finder에서 'Q/A.txt'로 보이는 파일의 왕복
        try withTempDir { dir in
            let src = dir.appendingPathComponent("Q:A.txt")
            try Data("답".utf8).write(to: src)
            let x = try extract(try compress([src]).output)
            Harness.expect(x.failures.isEmpty, "콜론이 든 이름도 풀림")
            Harness.expectEqual(try? String(contentsOf: x.output, encoding: .utf8), "답", "콜론이 든 이름 내용")
        }

        // 점이 든 폴더 이름에 번호 붙이기(실제 압축 풀기 경로)
        try withTempDir { dir in
            let src = dir.appendingPathComponent("프로젝트 v1.2")
            try fm.createDirectory(at: src, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: src.appendingPathComponent("a.txt"))
            Harness.expectEqual(try extract(try compress([src]).output).output.lastPathComponent, "프로젝트 v1.2 2", "폴더 하나")
            let zip = dir.appendingPathComponent("보고.v1.zip")
            try fm.createDirectory(at: dir.appendingPathComponent("보고.v1"), withIntermediateDirectories: true)
            try buildRawZip(["a", "b"].map { RawZipEntry(nameBytes: Array($0.utf8), data: Data("x".utf8)) }).write(to: zip)
            Harness.expectEqual(try extract(zip).output.lastPathComponent, "보고.v1 2", "zip 이름 폴더")
        }
    }
}
