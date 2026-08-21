namespace XepAnhA3.Windows;

internal sealed class LicenseLoginForm : Form
{
    private readonly LicenseManager _licenseManager;
    private readonly TextBox _keyTextBox = new();
    private readonly Label _statusLabel = new();
    private readonly Button _loginButton = new();
    private readonly bool _autoVerifyStored;

    public LicenseLoginForm(LicenseManager licenseManager, bool autoVerifyStored = true)
    {
        _licenseManager = licenseManager;
        _autoVerifyStored = autoVerifyStored;
        BuildInterface();
    }

    public LicenseSession? Session { get; private set; }

    private void BuildInterface()
    {
        Text = _autoVerifyStored ? "Đăng nhập Xếp ảnh A3" : "Quản lý giấy phép Xếp ảnh A3";
        StartPosition = FormStartPosition.CenterScreen;
        AutoScaleMode = AutoScaleMode.Dpi;
        FormBorderStyle = FormBorderStyle.FixedDialog;
        MaximizeBox = false;
        MinimizeBox = false;
        ClientSize = new Size(570, 390);
        BackColor = Color.FromArgb(31, 31, 31);
        ForeColor = Color.White;
        Font = new Font("Segoe UI", 10F);

        var panel = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            Padding = new Padding(42, 30, 42, 26),
            ColumnCount = 1,
            RowCount = 8
        };
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 52));
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 35));
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 45));
        panel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 18));

        var title = new Label
        {
            Text = _autoVerifyStored ? "Kích hoạt Xếp ảnh A3" : "Quản lý giấy phép",
            Dock = DockStyle.Fill,
            Font = new Font("Segoe UI", 22F, FontStyle.Bold),
            TextAlign = ContentAlignment.MiddleLeft
        };
        var subtitle = new Label
        {
            Text = "Nhập key XAA3 để sử dụng phần mềm trên máy tính này.",
            Dock = DockStyle.Fill,
            ForeColor = Color.FromArgb(190, 190, 190),
            TextAlign = ContentAlignment.MiddleLeft
        };
        var keyLabel = new Label
        {
            Text = "KEY BẢN QUYỀN",
            Dock = DockStyle.Fill,
            Font = new Font("Segoe UI", 9F, FontStyle.Bold),
            ForeColor = Color.FromArgb(170, 170, 170),
            TextAlign = ContentAlignment.BottomLeft
        };

        _keyTextBox.Dock = DockStyle.Fill;
        _keyTextBox.Font = new Font("Consolas", 14F, FontStyle.Bold);
        _keyTextBox.PlaceholderText = "XAA3-XXXX-XXXX-XXXX-XXXX";
        _keyTextBox.CharacterCasing = CharacterCasing.Upper;
        _keyTextBox.Margin = new Padding(0, 4, 0, 7);

        _statusLabel.Dock = DockStyle.Fill;
        _statusLabel.ForeColor = Color.FromArgb(190, 190, 190);
        _statusLabel.Text = "Key chỉ được dùng cho riêng Xếp ảnh A3.";
        _statusLabel.TextAlign = ContentAlignment.MiddleLeft;

        _loginButton.Text = _autoVerifyStored ? "Đăng nhập" : "Lưu và xác thực";
        _loginButton.Dock = DockStyle.Fill;
        _loginButton.Font = new Font("Segoe UI", 11F, FontStyle.Bold);
        _loginButton.BackColor = Color.FromArgb(40, 106, 230);
        _loginButton.ForeColor = Color.White;
        _loginButton.FlatStyle = FlatStyle.Flat;
        _loginButton.FlatAppearance.BorderSize = 0;
        _loginButton.Click += LoginButton_Click;

        var deviceLabel = new Label
        {
            Dock = DockStyle.Fill,
            Text = $"Thiết bị: {_licenseManager.DeviceName}\nMã máy: {_licenseManager.DeviceId}",
            ForeColor = Color.FromArgb(145, 145, 145),
            Font = new Font("Segoe UI", 8.5F),
            TextAlign = ContentAlignment.BottomLeft,
            AutoEllipsis = true
        };

        panel.Controls.Add(title, 0, 0);
        panel.Controls.Add(subtitle, 0, 1);
        panel.Controls.Add(keyLabel, 0, 2);
        panel.Controls.Add(_keyTextBox, 0, 3);
        panel.Controls.Add(_statusLabel, 0, 4);
        panel.Controls.Add(_loginButton, 0, 5);
        panel.Controls.Add(deviceLabel, 0, 6);

        Controls.Add(panel);
        AcceptButton = _loginButton;
        Shown += LicenseLoginForm_Shown;
    }

    private async void LicenseLoginForm_Shown(object? sender, EventArgs e)
    {
        if (!_licenseManager.HasStoredLicense)
        {
            _keyTextBox.Focus();
            return;
        }

        _keyTextBox.Text = _licenseManager.StoredLicenseKey ?? string.Empty;
        if (!_autoVerifyStored)
        {
            _statusLabel.Text = "Key hiện tại còn hiệu lực. Bạn có thể nhập key khác để thay đổi.";
            _keyTextBox.SelectAll();
            _keyTextBox.Focus();
            return;
        }

        SetBusy(true);
        _statusLabel.ForeColor = Color.FromArgb(190, 190, 190);
        _statusLabel.Text = "Đang kiểm tra key đã lưu...";

        try
        {
            Session = await _licenseManager.VerifyCurrentSessionAsync();
            DialogResult = DialogResult.OK;
            Close();
        }
        catch (LicenseException error)
        {
            if (error.InvalidatesStoredLicense)
            {
                _licenseManager.ClearSession();
                _keyTextBox.Clear();
            }
            ShowError(error.Message);
        }
        catch
        {
            ShowError("Không thể kiểm tra key đã lưu. Vui lòng thử lại.");
        }
        finally
        {
            if (!IsDisposed)
            {
                SetBusy(false);
            }
        }
    }

    private async void LoginButton_Click(object? sender, EventArgs e)
    {
        string key = _keyTextBox.Text.Trim();
        if (string.IsNullOrWhiteSpace(key))
        {
            ShowError("Vui lòng nhập key XAA3.");
            return;
        }

        SetBusy(true);
        _statusLabel.ForeColor = Color.FromArgb(190, 190, 190);
        _statusLabel.Text = "Đang kiểm tra giấy phép...";

        try
        {
            Session = await _licenseManager.ActivateAsync(key);
            DialogResult = DialogResult.OK;
            Close();
        }
        catch (LicenseException error)
        {
            ShowError(error.Message);
        }
        catch
        {
            ShowError("Không thể đăng nhập lúc này. Vui lòng thử lại.");
        }
        finally
        {
            if (!IsDisposed)
            {
                SetBusy(false);
            }
        }
    }

    private void SetBusy(bool busy)
    {
        _keyTextBox.Enabled = !busy;
        _loginButton.Enabled = !busy;
        _loginButton.Text = busy
            ? "Đang kiểm tra..."
            : (_autoVerifyStored ? "Đăng nhập" : "Lưu và xác thực");
        UseWaitCursor = busy;
    }

    private void ShowError(string message)
    {
        _statusLabel.ForeColor = Color.FromArgb(255, 108, 108);
        _statusLabel.Text = message;
        _keyTextBox.SelectAll();
        _keyTextBox.Focus();
    }
}
