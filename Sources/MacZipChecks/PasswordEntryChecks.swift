import Foundation
import MacZipCore

func passwordEntryChecks() {
    Harness.suite("PasswordEntry") {
        Harness.expectEqual(PasswordEntry.check(password: "", confirmation: ""), .none, "둘 다 비면 암호 없음")
        Harness.expectEqual(PasswordEntry.check(password: "pw1234", confirmation: "pw1234"), .ok, "일치")
        Harness.expectEqual(PasswordEntry.check(password: "pw1234", confirmation: "pw123"), .mismatch, "불일치")
        Harness.expectEqual(PasswordEntry.check(password: "pw1234", confirmation: ""), .mismatch, "확인 칸이 비면 불일치")
        Harness.expectEqual(PasswordEntry.check(password: "", confirmation: "x"), .mismatch, "암호 칸만 비면 불일치")
        Harness.expectEqual(PasswordEntry.check(password: "한글비번", confirmation: "한글비번".decomposedStringWithCanonicalMapping),
                            .invalidCharacters, "한글 암호는 허용 안 함")

        // 압축 암호는 영문·숫자·키보드 기호(ASCII 0x20–0x7E)만 허용
        Harness.expectEqual(PasswordEntry.check(password: "Pa$$ w0rd!~", confirmation: "Pa$$ w0rd!~"), .ok, "ASCII 기호·공백 허용")
        Harness.expectEqual(PasswordEntry.check(password: "pw한", confirmation: "pw한"), .invalidCharacters, "한글 섞임")
        Harness.expectEqual(PasswordEntry.check(password: "pw🙂", confirmation: "pw🙂"), .invalidCharacters, "이모지")
        Harness.expectEqual(PasswordEntry.check(password: "pw", confirmation: "pwㅎ"), .invalidCharacters, "확인 칸에만 한글")
        Harness.expectEqual(PasswordEntry.allowedOnly("ab한글c1ㅎ!"), "abc1!", "허용 문자만 남김")
        Harness.expectEqual(PasswordEntry.allowedOnly("tab\there"), "tabhere", "제어 문자 제거")
        Harness.expect(PasswordEntry.isAllowed("Abc123!@#"), "허용 판정")
        Harness.expect(!PasswordEntry.isAllowed("가"), "비허용 판정")

        // 추천 암호: 10자, 소문자·숫자·특수문자 각 1개 이상, 압축 암호 규칙 통과
        let suggestions = (0..<5000).map { _ in PasswordSuggestion.make() }
        let pool = PasswordSuggestion.lowercase + PasswordSuggestion.digits + PasswordSuggestion.symbols
        Harness.expect(suggestions.allSatisfy { $0.count == 10 }, "추천: 10자")
        for group in [PasswordSuggestion.lowercase, PasswordSuggestion.digits, PasswordSuggestion.symbols] {
            Harness.expect(suggestions.allSatisfy { $0.contains { group.contains($0) } }, "추천: \(group) 중 1개 이상")
        }
        Harness.expect(suggestions.allSatisfy { $0.allSatisfy { pool.contains($0) } }, "추천: 정한 글자만 사용")
        Harness.expect(suggestions.allSatisfy { PasswordEntry.check(password: $0, confirmation: $0) == .ok }, "추천: 암호 규칙 통과")
        Harness.expectEqual(Set(suggestions).count, suggestions.count, "추천: 매번 다름")

        // 키보드 자동 전환 판단
        Harness.expect(KeyboardSwitchPolicy.shouldSwitchToASCII(isASCIICapable: false, languages: ["ko"]), "한글 입력기 → 전환")
        Harness.expect(KeyboardSwitchPolicy.shouldSwitchToASCII(isASCIICapable: true, languages: ["ko"]), "한국어 계열이면 ASCII 가능이어도 전환")
        Harness.expect(!KeyboardSwitchPolicy.shouldSwitchToASCII(isASCIICapable: true, languages: ["en"]), "ABC 자판은 그대로")
        Harness.expect(KeyboardSwitchPolicy.shouldSwitchToASCII(isASCIICapable: false, languages: ["ja"]), "다른 비ASCII 입력기도 전환")
    }
}

/// 한글 자판 상태에서 영문 암호를 친 경우(예: k1234 → ㅏ1234)에도 풀리는지.
func koreanKeyboardPasswordChecks() {
    Harness.suite("한글 자판으로 친 암호") {
        // 두벌식 → 실제로 누른 영문 키
        Harness.expectEqual(KoreanKeyboard.qwertyKeys(for: "ㅏ1234"), "k1234", "홀모음")
        Harness.expectEqual(KoreanKeyboard.qwertyKeys(for: "가나다"), "rkskek", "음절")
        Harness.expectEqual(KoreanKeyboard.qwertyKeys(for: "닭왜ㅃ쀍"), "ekfrdhoQQnpfr", "겹받침·겹모음·쌍자음")
        Harness.expectEqual(KoreanKeyboard.qwertyKeys(for: "ㅒㅖ!pw"), "OP!pw", "Shift 모음, 한글 외 문자는 그대로")
        Harness.expectEqual(KoreanKeyboard.qwertyKeys(for: "가나다".decomposedStringWithCanonicalMapping), "rkskek", "NFD 입력")
        Harness.expectEqual(KoreanKeyboard.qwertyKeys(for: "abc123"), nil, "한글이 없으면 변환 없음")
        Harness.expect(ZipPassword.candidates("ㅏ1234").contains(Array("k1234".utf8)), "풀기 후보에 영문 키 포함")
        Harness.expectEqual(ZipPassword.candidates("k1234"), [Array("k1234".utf8)], "영문 암호는 후보 하나")

        try withTempDir { dir in
            let src = dir.appendingPathComponent("a.txt")
            try Data("내용".utf8).write(to: src)
            for method in [EncryptionMethod.aes256, .zipCrypto] {
                let zip = dir.appendingPathComponent("\(method).zip")
                let w = try ZipWriter(destination: zip)
                try w.addFile(at: src, entryName: "a.txt", password: "k1234", encryption: method,
                              isCancelled: { false }, bytesProcessed: { _ in })
                try w.finish()
                let r = try ZipReader(url: zip)
                let dest = dir.appendingPathComponent("out-\(method)")
                try r.extract(r.entries[0], to: dest, password: "ㅏ1234", isCancelled: { false }, bytesProcessed: { _ in })
                Harness.expect((try? Data(contentsOf: dest)) == Data("내용".utf8), "\(method): 한글 자판으로 친 암호로 풀림")
                Harness.expectThrows({
                    try r.extract(r.entries[0], to: dir.appendingPathComponent("bad-\(method)"), password: "ㅏ1235",
                                  isCancelled: { false }, bytesProcessed: { _ in })
                }, matching: { $0 is ZipError }, "\(method): 틀린 암호는 여전히 실패")
            }
        }
    }
}
