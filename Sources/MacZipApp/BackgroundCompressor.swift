import AppKit
import MacZipCore

/// 맥집 창을 띄우지 않고 바로 압축한다(Finder '맥집에서 압축하기', '맥집에서 압축하기(암호)').
/// '압축하기'는 암호 없이, '압축하기(암호)'는 창에서 암호를 받은 뒤 고른 항목 옆에 zip을 만든다. 파일 하나(또는 폴더 하나)면 그 이름으로,
/// 여러 개면 상위 폴더 이름으로 만든다. 오류가 났을 때만 알림을 띄우고,
/// progressDelay보다 오래 걸리면 진행 창([취소] 포함)을 띄운다.
@MainActor
final class BackgroundCompressor {
    /// 압축 암호와 암호 방식.
    struct PasswordChoice {
        let password: String
        let encryption: EncryptionMethod
    }

    struct UI {
        /// 압축 암호를 묻는다. nil이면 사용자가 취소한 것이라 그 압축은 하지 않는다.
        var askPassword: @MainActor (_ zipName: String) -> PasswordChoice?
        /// 실패를 알린다. 성공하면 호출하지 않는다.
        var report: @MainActor (_ message: String) -> Void
        /// 진행 창을 띄우거나 갱신한다. nil이면 닫는다.
        var showProgress: @MainActor (_ state: BackgroundExtractor.ProgressState?) -> Void
    }

    private let ui: UI
    private let onIdle: @MainActor () -> Void
    private let progressDelay: TimeInterval
    private var queue: [(urls: [URL], withPassword: Bool)] = []
    private(set) var isBusy = false

    // 이번 묶음(쉬지 않고 이어서 만든 zip들)의 진행 상황
    private var taken = 0
    private var current: (name: String, index: Int)?
    private var fraction = 0.0
    private var progressSince = Date()
    private var progressVisible = false
    private var cancelFlag: CancelFlag?

    init(ui: UI, progressDelay: TimeInterval = 1, onIdle: @escaping @MainActor () -> Void) {
        self.ui = ui
        self.progressDelay = progressDelay
        self.onIdle = onIdle
    }

    /// 고른 항목들을 zip 하나로 압축한다. 선택이 .zip 파일이어도 풀지 않고 압축한다.
    /// withPassword면 압축하기 전에 암호 창을 띄운다.
    func enqueue(_ urls: [URL], withPassword: Bool = false) {
        guard !urls.isEmpty else { return }
        appLog.notice("창 없이 압축 요청: 항목 \(urls.count)개, 암호 \(withPassword)")
        queue.append((urls, withPassword))
        if !isBusy {
            taken = 0
            progressSince = Date()
            next()
        } else {
            refreshProgress()
        }
    }

    /// 지금 만들던 zip과 기다리던 요청을 모두 취소한다.
    func cancelAll() {
        queue.removeAll()
        cancelFlag?.set()
    }

    private func next() {
        guard !queue.isEmpty else {
            current = nil
            hideProgress()
            isBusy = false
            onIdle()
            return
        }
        isBusy = true
        let (urls, withPassword) = queue.removeFirst()
        taken += 1
        let name = Archiver.zipName(for: urls)
        current = (name, taken)
        fraction = 0
        var password: String?
        var encryption = EncryptionMethod.aes256
        if withPassword {
            guard let choice = modal({ ui.askPassword(name) }), !choice.password.isEmpty else {
                appLog.notice("창 없이 압축: 암호 입력 취소")
                next()
                return
            }
            password = choice.password
            encryption = choice.encryption
        }
        refreshProgress()

        let flag = CancelFlag()
        cancelFlag = flag
        let throttle = ProgressThrottle()
        let report: @Sendable (ArchiveProgress) -> Void = { p in
            guard throttle.shouldEmit() else { return }
            Task { @MainActor [weak self] in self?.progressChanged(p.fraction, flag: flag) }
        }
        // 이 객체는 앱이 켜져 있는 동안 유지되므로 강하게 잡아도 된다.
        Task.detached(priority: .userInitiated) { [self] in
            let result = Result { try Archiver.compress(inputs: urls, password: password, encryption: encryption, progress: report, isCancelled: { flag.isSet }) }
            await finish(name, result: result)
        }
    }

    private func finish(_ name: String, result: Result<CompressResult, Error>) {
        cancelFlag = nil
        switch result {
        case let .success(r):
            appLog.notice("창 없이 압축 완료: \(r.entryCount)개 항목")
        case let .failure(error):
            let zipError = (error as? ZipError) ?? .io(error.localizedDescription)
            if zipError == .cancelled {
                appLog.notice("창 없이 압축 취소")
            } else {
                modal { ui.report("‘\(name)’을(를) 압축할 수 없어요\n\n\(zipError.userMessage)") }
            }
        }
        next()
    }

    // MARK: 진행 창

    private func progressChanged(_ value: Double, flag: CancelFlag) {
        guard cancelFlag === flag, !flag.isSet else { return }
        fraction = value
        refreshProgress()
    }

    private func refreshProgress() {
        guard let current, progressVisible || Date().timeIntervalSince(progressSince) >= progressDelay else { return }
        progressVisible = true
        ui.showProgress(.init(zipName: current.name, index: current.index, total: taken + queue.count,
                              fraction: fraction, action: "압축하는 중",
                              onCancel: { [weak self] in self?.cancelAll() }))
    }

    private func hideProgress() {
        guard progressVisible else { return }
        progressVisible = false
        ui.showProgress(nil)
    }

    /// 알림을 띄우는 동안에는 진행 창을 숨기고, 닫은 뒤에는 지연 시간을 다시 센다.
    private func modal<T>(_ body: () -> T) -> T {
        hideProgress()
        defer { progressSince = Date() }
        return body()
    }
}

extension BackgroundCompressor.UI {
    @MainActor static var alerts: BackgroundCompressor.UI {
        let panel = ExtractProgressPanel()
        return .init(
            askPassword: { name in CompressPasswordDialog().run(zipName: name) },
            report: { message in
                NSApp.activate(ignoringOtherApps: true)
                NSAlert.report(message).runModal()
            },
            showProgress: { state in panel.update(state) })
    }
}

/// Finder '맥집에서 압축하기(암호)'의 암호 창: 암호 두 칸, 암호 방식, [압축]/[취소].
/// 두 칸이 같아야 [압축]이 눌린다. 영문·숫자·기호 외의 글자는 지우고 안내한다(맥집 창과 같은 규칙).
@MainActor
final class CompressPasswordDialog: NSObject, NSTextFieldDelegate {
    /// 고른 암호 방식은 앱을 끌 때까지 기억한다.
    private static var lastEncryption: EncryptionMethod = .aes256

    private let passwordField = ASCIISecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    private let confirmField = ASCIISecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    /// 창을 띄울 때마다 새로 만드는 추천 암호.
    private let suggestedPassword = PasswordSuggestion.make()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let aesButton = NSButton(radioButtonWithTitle: "AES-256 (반디집·7-Zip)", target: nil, action: nil)
    private let zipCryptoButton = NSButton(radioButtonWithTitle: "ZipCrypto (윈도우 탐색기)", target: nil, action: nil)
    private var compressButton: NSButton?
    private var rejectedInput = false

    func run(zipName: String) -> BackgroundCompressor.PasswordChoice? {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "압축 암호"
        alert.informativeText = "‘\(zipName)’에 걸 암호를 두 번 입력하세요.\n영문·숫자·기호만 쓸 수 있어요."

        passwordField.placeholderString = "암호"
        confirmField.placeholderString = "암호 확인"
        for field in [passwordField, confirmField] { field.delegate = self }
        passwordField.nextKeyView = confirmField
        confirmField.nextKeyView = passwordField
        statusLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        statusLabel.preferredMaxLayoutWidth = 280
        for button in [aesButton, zipCryptoButton] {
            button.target = self
            button.action = #selector(encryptionChanged(_:))
        }
        aesButton.state = Self.lastEncryption == .aes256 ? .on : .off
        zipCryptoButton.state = Self.lastEncryption == .zipCrypto ? .on : .off

        let methodLabel = NSTextField(labelWithString: "암호 방식")
        methodLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let stack = NSStackView(views: [passwordField, confirmField, suggestionRow(), statusLabel, methodLabel, aesButton, zipCryptoButton])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.setCustomSpacing(10, after: statusLabel)
        for field in [passwordField, confirmField] {
            field.widthAnchor.constraint(equalToConstant: 280).isActive = true
        }
        stack.frame = NSRect(x: 0, y: 0, width: 280, height: stack.fittingSize.height + 20)
        alert.accessoryView = stack

        compressButton = alert.addButton(withTitle: "압축")
        alert.addButton(withTitle: "취소")
        alert.window.initialFirstResponder = passwordField
        update()
        alert.layout()

        defer { KeyboardLayout.leaveASCIIField() }
        guard alert.runModal() == .alertFirstButtonReturn,
              PasswordEntry.check(password: passwordField.stringValue, confirmation: confirmField.stringValue) == .ok
        else { return nil }
        let encryption: EncryptionMethod = zipCryptoButton.state == .on ? .zipCrypto : .aes256
        Self.lastEncryption = encryption
        return .init(password: passwordField.stringValue, encryption: encryption)
    }

    /// "추천 암호 : ○○○ [복사]" 한 줄. 값만 드래그해서 복사할 수도 있다.
    private func suggestionRow() -> NSView {
        let label = NSTextField(labelWithString: "추천 암호 :")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        let value = NSTextField(labelWithString: suggestedPassword)
        value.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        value.isSelectable = true
        let copyButton = NSButton(title: "복사", target: self, action: #selector(copySuggestion))
        copyButton.controlSize = .small
        copyButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let row = NSStackView(views: [label, value, copyButton])
        row.spacing = 6
        return row
    }

    @objc private func copySuggestion() { NSPasteboard.general.copyPassword(suggestedPassword) }

    @objc private func encryptionChanged(_ sender: NSButton) {
        aesButton.state = sender === aesButton ? .on : .off
        zipCryptoButton.state = sender === zipCryptoButton ? .on : .off
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        let allowed = PasswordEntry.allowedOnly(field.stringValue)
        if allowed != field.stringValue {
            field.stringValue = allowed
            rejectedInput = true
        }
        update()
    }

    /// 두 칸 상태에 따라 안내 문구와 [압축] 버튼을 바꾼다.
    private func update() {
        let password = passwordField.stringValue, confirmation = confirmField.stringValue
        let status = PasswordEntry.check(password: password, confirmation: confirmation)
        compressButton?.isEnabled = status == .ok
        if rejectedInput {
            statusLabel.stringValue = "암호에는 영문·숫자·기호만 쓸 수 있습니다. 한글은 입력되지 않습니다."
            statusLabel.textColor = .systemOrange
        } else if status == .mismatch, !confirmation.isEmpty {
            statusLabel.stringValue = "암호가 서로 다릅니다."
            statusLabel.textColor = .systemRed
        } else {
            statusLabel.stringValue = " "
            statusLabel.textColor = .secondaryLabelColor
        }
    }
}

extension NSPasteboard {
    /// 추천 암호를 클립보드에 넣는다.
    func copyPassword(_ password: String) {
        clearContents()
        setString(password, forType: .string)
    }
}
