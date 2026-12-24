import Foundation
import UniformTypeIdentifiers

public enum UniqueName {
    public enum Style: Sendable {
        /// `이름 2.확장자`, `이름 3.확장자`…
        case spaced
        /// `이름 (1).확장자`, `이름 (2).확장자`…
        case parenthesized
    }

    /// `desired`가 이미 있으면 번호를 붙인 이름 중 처음 비어 있는 URL.
    /// 폴더는 `맥집.app`처럼 알려진 형식일 때만 확장자로 본다(`프로젝트 v1.2` → `프로젝트 v1.2 2`).
    public static func url(for desired: URL, style: Style = .spaced, isDirectory: Bool = false,
                           exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        guard exists(desired) else { return desired }
        let dir = desired.deletingLastPathComponent()
        let fullName = desired.lastPathComponent
        var ext = (fullName as NSString).pathExtension
        if isDirectory, !isKnownDirectoryType(ext) { ext = "" }
        let stem = ext.isEmpty ? fullName : String(fullName.dropLast(ext.count + 1))
        var n = style == .spaced ? 2 : 1
        while true {
            let numbered = style == .spaced ? "\(stem) \(n)" : "\(stem) (\(n))"
            let name = ext.isEmpty ? numbered : "\(numbered).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !exists(candidate) { return candidate }
            n += 1
        }
    }

    private static func isKnownDirectoryType(_ ext: String) -> Bool {
        guard !ext.isEmpty, let type = UTType(filenameExtension: ext, conformingTo: .directory) else { return false }
        return !type.isDynamic
    }
}
