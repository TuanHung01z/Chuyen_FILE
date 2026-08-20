import Cocoa

final class LicenseActivationViewController: NSViewController {
    var onActivated: ((LicenseSession) -> Void)?

    private let manager: LicenseManager
    private let requiresManualEntry: Bool
    private let keyField = NSTextField()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let activateButton = NSButton(title: "Đăng nhập", target: nil, action: nil)
    private let progress = NSProgressIndicator()

    init(manager: LicenseManager = .shared, requiresManualEntry: Bool) {
        self.manager = manager
        self.requiresManualEntry = requiresManualEntry
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        root.wantsLayer = true
        root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        view = root

        let mark = NSTextField(labelWithString: "A3")
        mark.alignment = .center
        mark.font = NSFont.systemFont(ofSize: 22, weight: .heavy)
        mark.textColor = .white
        mark.wantsLayer = true
        mark.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        mark.layer?.cornerRadius = 12
        mark.translatesAutoresizingMaskIntoConstraints = false

        let title = NSTextField(labelWithString: requiresManualEntry ? "Đăng nhập Xếp ảnh A3" : "Quản lý key Xếp ảnh A3")
        title.font = NSFont.systemFont(ofSize: 24, weight: .bold)

        let subtitle = NSTextField(wrappingLabelWithString: requiresManualEntry
            ? "Nhập key Xếp ảnh A3 để mở phần mềm. Key TH Manager không thể dùng tại đây."
            : "Kiểm tra hoặc thay đổi key đang dùng trên thiết bị này.")
        subtitle.textColor = .secondaryLabelColor
        subtitle.font = NSFont.systemFont(ofSize: 13)

        let heading = NSStackView(views: [title, subtitle])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = 5

        let header = NSStackView(views: [mark, heading])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 15

        let keyLabel = NSTextField(labelWithString: "KEY XẾP ẢNH A3")
        keyLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        keyLabel.textColor = .secondaryLabelColor

        keyField.placeholderString = "XAA3-XXXX-XXXX-XXXX-XXXX"
        keyField.font = NSFont.monospacedSystemFont(ofSize: 15, weight: .medium)
        keyField.focusRingType = .default
        keyField.target = self
        keyField.action = #selector(activateTapped)
        keyField.stringValue = manager.storedLicenseKey ?? ""

        let keyStack = NSStackView(views: [keyLabel, keyField])
        keyStack.orientation = .vertical
        keyStack.alignment = .leading
        keyStack.spacing = 7

        let deviceCaption = NSTextField(labelWithString: "Thiết bị này")
        deviceCaption.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        deviceCaption.textColor = .secondaryLabelColor
        let deviceValue = NSTextField(labelWithString: manager.deviceName)
        deviceValue.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        deviceValue.toolTip = manager.deviceID

        let deviceStack = NSStackView(views: [deviceCaption, deviceValue])
        deviceStack.orientation = .vertical
        deviceStack.alignment = .leading
        deviceStack.spacing = 3

        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = NSFont.systemFont(ofSize: 12)
        statusLabel.stringValue = requiresManualEntry
            ? "Chỉ key bắt đầu bằng XAA3- và còn hiệu lực mới đăng nhập được."
            : "Nhập key khác hoặc bấm Kiểm tra key để xác nhận key hiện tại."

        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false

        activateButton.bezelStyle = .rounded
        activateButton.title = requiresManualEntry ? "Đăng nhập" : "Kiểm tra key"
        activateButton.keyEquivalent = "\r"
        activateButton.target = self
        activateButton.action = #selector(activateTapped)

        let actionRow = NSStackView(views: [deviceStack, flexibleSpace(), progress, activateButton])
        actionRow.orientation = .horizontal
        actionRow.alignment = .centerY
        actionRow.spacing = 10

        let content = NSStackView(views: [header, separator(), keyStack, statusLabel, separator(), actionRow])
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 18
        content.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(content)

        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(greaterThanOrEqualToConstant: 530),
            root.heightAnchor.constraint(greaterThanOrEqualToConstant: 350),
            mark.widthAnchor.constraint(equalToConstant: 58),
            mark.heightAnchor.constraint(equalToConstant: 58),
            content.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 34),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -34),
            content.topAnchor.constraint(equalTo: root.topAnchor, constant: 32),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -28),
            header.widthAnchor.constraint(equalTo: content.widthAnchor),
            keyStack.widthAnchor.constraint(equalTo: content.widthAnchor),
            keyField.widthAnchor.constraint(equalTo: keyStack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: content.widthAnchor),
            actionRow.widthAnchor.constraint(equalTo: content.widthAnchor)
        ])
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(keyField)
    }

    @objc private func activateTapped() {
        verify()
    }

    private func verify() {
        guard !keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            showError(LicenseError.missingKey.localizedDescription)
            return
        }

        setBusy(true, text: "Đang kiểm tra key và thiết bị…")
        let enteredKey = keyField.stringValue
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let session = try await manager.activate(key: enteredKey)
                keyField.stringValue = session.record.licenseKey
                let message = successMessage(for: session)
                statusLabel.textColor = .systemGreen
                statusLabel.stringValue = message
                setBusy(false)
                onActivated?(session)
            } catch {
                setBusy(false)
                showError(error.localizedDescription)
                view.window?.makeFirstResponder(keyField)
            }
        }
    }

    private func successMessage(for session: LicenseSession) -> String {
        let expiration: String
        if let value = session.record.expiresAt,
           let date = parseISO8601(value) {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "vi_VN")
            formatter.dateFormat = "dd/MM/yyyy"
            expiration = formatter.string(from: date)
        } else {
            expiration = "không xác định"
        }
        let offline = session.isOfflineGrace ? " • đang dùng thời gian gia hạn ngoại tuyến" : ""
        return "Đã xác thực cho \(session.record.customerName) • hạn đến \(expiration)\(offline)"
    }

    private func parseISO8601(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }

    private func setBusy(_ busy: Bool, text: String? = nil) {
        keyField.isEnabled = !busy
        activateButton.isEnabled = !busy
        activateButton.title = busy
            ? "Đang kiểm tra…"
            : (requiresManualEntry ? "Đăng nhập" : "Kiểm tra key")
        if busy { progress.startAnimation(nil) } else { progress.stopAnimation(nil) }
        if let text {
            statusLabel.textColor = .secondaryLabelColor
            statusLabel.stringValue = text
        }
    }

    private func showError(_ message: String) {
        statusLabel.textColor = .systemRed
        statusLabel.stringValue = message
    }

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    private func flexibleSpace() -> NSView {
        let space = NSView()
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        space.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return space
    }
}
