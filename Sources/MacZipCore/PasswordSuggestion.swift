import Foundation

/// 압축 암호 추천: 영문 소문자·숫자·특수문자를 각각 1개 이상 넣은 10자.
public enum PasswordSuggestion {
    public static let length = 10
    /// 받는 사람이 보고 직접 칠 수도 있으므로 헷갈리는 글자(l·o, 0·1)는 뺀다.
    public static let lowercase = "abcdefghijkmnpqrstuvwxyz"
    public static let digits = "23456789"
    /// 따옴표·백틱·역슬래시(한글 윈도우에서 ₩로 보임)·공백은 뺀다.
    public static let symbols = "!@#$%^&*-_=+?"

    /// 암호학적으로 안전한 시스템 난수로 매번 새로 만든다.
    public static func make() -> String {
        let groups = [lowercase, digits, symbols].map(Array.init)
        let all = groups.flatMap { $0 }
        var characters = groups.map { $0.randomElement()! }
        while characters.count < length { characters.append(all.randomElement()!) }
        return String(characters.shuffled())
    }
}
