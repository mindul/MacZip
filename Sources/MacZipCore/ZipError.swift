import Foundation

public enum ZipError: Error, Equatable {
    case notAZip
    case corrupt(String)
    case unsupportedMethod(UInt16)
    case unsupportedAES(entry: String)
    case passwordRequired
    case wrongPassword
    case crcMismatch(entry: String)
    case unsafePath(String)
    case tooLarge(String)
    case tooManyItems
    /// 압축할 수 있는 항목이 하나도 없음(심볼릭 링크만 고른 경우).
    case nothingToCompress
    /// 하나도 풀지 못함. 값은 사유별로 묶은 문구.
    case nothingExtracted(String)
    case diskFull
    case cancelled
    case io(String)
}

extension ZipError {
    /// 쓰기 오류를 바꾼다. 디스크가 가득 찬 경우는 다음 항목으로 넘어가지 않도록 따로 구분한다.
    static func writeFailure(_ error: Error, _ detail: String) -> ZipError {
        var current: NSError? = error as NSError
        while let e = current {
            if e.domain == NSCocoaErrorDomain, e.code == NSFileWriteOutOfSpaceError { return .diskFull }
            if e.domain == NSPOSIXErrorDomain, e.code == Int(ENOSPC) || e.code == Int(EDQUOT) { return .diskFull }
            current = e.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .io(detail)
    }

    /// 사용자에게 보여 줄 한국어 문장.
    public var userMessage: String {
        switch self {
        case .notAZip:
            return "zip 파일이 아니거나 손상된 파일입니다. 내려받기가 끝까지 됐는지 확인하고, 다시 받아 보세요."
        case .corrupt:
            return "압축 파일이 손상되었습니다. 파일을 다시 받거나, 보낸 사람에게 다시 압축해 달라고 해 주세요."
        case let .unsupportedMethod(m):
            return "맥집이 지원하지 않는 압축 방식입니다(방식 \(m)). 다른 압축 프로그램으로 풀어 보세요."
        case .unsupportedAES:
            return "맥집이 지원하지 않는 AES 암호화 형식입니다. 다른 압축 프로그램으로 풀어 보세요."
        case .passwordRequired:
            return "비밀번호가 필요합니다."
        case .wrongPassword:
            return "비밀번호가 맞지 않습니다. Caps Lock이 켜져 있지 않은지, 대소문자를 정확히 입력했는지 확인해 주세요."
        case let .crcMismatch(entry):
            return "파일이 손상되었습니다: \(entry). 파일을 다시 받아 보세요."
        case let .unsafePath(name):
            return "안전하지 않은 경로라서 건너뛰었습니다: \(name)"
        case .tooLarge:
            return "4GB 이상의 파일은 지원하지 않습니다."
        case .tooManyItems:
            return "항목이 너무 많습니다. 파일과 폴더를 합쳐 65,534개까지만 지원합니다."
        case .nothingToCompress:
            return "압축할 수 있는 항목이 없습니다. 심볼릭 링크만 골랐다면 원본 파일이나 폴더를 골라 주세요."
        case let .nothingExtracted(summary):
            return "풀 수 있는 파일이 없습니다.\n\(summary)"
        case .diskFull:
            return "디스크 공간이 부족합니다. 공간을 비운 뒤 다시 시도해 주세요."
        case .cancelled:
            return "취소했습니다."
        case let .io(detail):
            return "파일을 읽거나 쓸 수 없습니다. 디스크 공간이 충분한지, 이 폴더에 쓸 권한이 있는지 확인해 주세요. (\(detail))"
        }
    }

    /// 시스템 로그용 오류 종류. 파일 이름·경로 같은 내용은 넣지 않는다.
    public var logLabel: String {
        switch self {
        case .notAZip: return "notAZip"
        case .corrupt: return "corrupt"
        case let .unsupportedMethod(m): return "unsupportedMethod(\(m))"
        case .unsupportedAES: return "unsupportedAES"
        case .passwordRequired: return "passwordRequired"
        case .wrongPassword: return "wrongPassword"
        case .crcMismatch: return "crcMismatch"
        case .unsafePath: return "unsafePath"
        case .tooLarge: return "tooLarge"
        case .tooManyItems: return "tooManyItems"
        case .nothingToCompress: return "nothingToCompress"
        case .nothingExtracted: return "nothingExtracted"
        case .diskFull: return "diskFull"
        case .cancelled: return "cancelled"
        case .io: return "io"
        }
    }

    /// 여러 항목의 실패를 사유별로 묶기 위한 분류 문구(항목 이름 제외).
    var reasonLabel: String {
        switch self {
        case .unsupportedAES: return "AES 암호화는 지원하지 않습니다"
        case .unsupportedMethod: return "지원하지 않는 압축 방식입니다"
        case .crcMismatch, .corrupt: return "파일이 손상되었습니다"
        case .unsafePath: return "안전하지 않은 경로라서 건너뛰었습니다"
        case .tooLarge: return "4GB 이상의 파일은 지원하지 않습니다"
        default: return "파일을 만들 수 없습니다"
        }
    }
}
