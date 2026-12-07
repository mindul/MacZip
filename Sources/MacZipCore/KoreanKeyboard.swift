import Foundation

/// 한글 두벌식 자판 상태에서 친 글자를, 실제로 누른 영문 키로 되돌린다.
/// 비밀번호 칸은 가려져 보이므로 한글 자판인 줄 모르고 `k1234`를 치면 `ㅏ1234`가 들어간다.
public enum KoreanKeyboard {
    private static let initials: [String] = ["r", "R", "s", "e", "E", "f", "a", "q", "Q", "t", "T", "d", "w", "W",
                                             "c", "z", "x", "v", "g"]
    private static let medials: [String] = ["k", "o", "i", "O", "j", "p", "u", "P", "h", "hk", "ho", "hl", "y", "n",
                                            "nj", "np", "nl", "b", "m", "ml", "l"]
    /// 0번은 받침 없음.
    private static let finals: [String] = ["", "r", "R", "rt", "s", "sw", "sg", "e", "f", "fr", "fa", "fq", "ft",
                                           "fx", "fv", "fg", "a", "q", "qt", "t", "T", "d", "w", "c", "z", "x", "v", "g"]
    /// 호환 자모 자음 ㄱ(U+3131)–ㅎ(U+314E). 모음 ㅏ(U+314F)–ㅣ(U+3163)는 medials와 같은 순서.
    private static let compatConsonants: [String] = ["r", "R", "rt", "s", "sw", "sg", "e", "E", "f", "fr", "fa", "fq",
                                                     "ft", "fx", "fv", "fg", "a", "q", "Q", "qt", "t", "T", "d", "w",
                                                     "W", "c", "z", "x", "v", "g"]

    /// 한글이 들어 있으면 두벌식 키 입력으로 바꾼 문자열, 없으면 nil.
    /// Shift를 눌러도 같은 자모가 나오는 키(예: Shift+k → ㅏ)는 구분할 수 없어 소문자로 본다.
    public static func qwertyKeys(for text: String) -> String? {
        var out = ""
        var changed = false
        for u in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if let keys = keys(for: u.value) {
                out += keys
                changed = true
            } else {
                out.unicodeScalars.append(u)
            }
        }
        return changed ? out : nil
    }

    private static func keys(for v: UInt32) -> String? {
        switch v {
        case 0xAC00...0xD7A3:   // 완성형 음절
            let s = Int(v - 0xAC00)
            return initials[s / 588] + medials[(s % 588) / 28] + finals[s % 28]
        case 0x3131...0x314E: return compatConsonants[Int(v - 0x3131)]
        case 0x314F...0x3163: return medials[Int(v - 0x314F)]
        case 0x1100...0x1112: return initials[Int(v - 0x1100)]   // 조합형 자모(조합되지 못하고 남은 것)
        case 0x1161...0x1175: return medials[Int(v - 0x1161)]
        case 0x11A8...0x11C2: return finals[Int(v - 0x11A7)]
        default: return nil
        }
    }
}
