import Foundation

public enum UniqueName {
    public enum Style: Sendable {
        /// `이름 2.확장자`, `이름 3.확장자`…
        case spaced
        /// `이름 (1).확장자`, `이름 (2).확장자`…
        case parenthesized
    }

    /// `desired`가 이미 있으면 번호를 붙인 이름 중 처음 비어 있는 URL.
    public static func url(for desired: URL, style: Style = .spaced,
                           exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        guard exists(desired) else { return desired }
        let dir = desired.deletingLastPathComponent()
        let ext = desired.pathExtension
        let stem = desired.deletingPathExtension().lastPathComponent
        var n = style == .spaced ? 2 : 1
        while true {
            let numbered = style == .spaced ? "\(stem) \(n)" : "\(stem) (\(n))"
            let name = ext.isEmpty ? numbered : "\(numbered).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !exists(candidate) { return candidate }
            n += 1
        }
    }
}
