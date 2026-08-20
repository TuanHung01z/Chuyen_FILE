using System.Globalization;

namespace XepAnhA3.Windows;

internal sealed class MainForm : Form
{
    private readonly LicenseManager _licenseManager;
    private LicenseSession _licenseSession;
    private readonly List<Piece> _pieces = [];
    private List<LayoutPage> _pages = [];
    private int _currentPage;
    private string? _displayedError;
    private bool _ready;
    private bool _busy;
    private bool _checkingLicense;
    private bool _syncingPieceSelection;
    private bool _hasManualAdjustments;

    private readonly ListView _pieceList = new();
    private readonly PreviewControl _preview = new();
    private readonly Label _statusLabel = new();
    private readonly Label _licenseInfoLabel = new();
    private readonly Label _pageLabel = new();
    private readonly NumericUpDown _dpiField = new();
    private readonly NumericUpDown _marginField = new();
    private readonly NumericUpDown _gapField = new();
    private readonly ComboBox _paperSize = new();
    private readonly ComboBox _orientation = new();
    private readonly CheckBox _rotationCheck = new();
    private readonly CheckBox _splitCheck = new();
    private readonly Button _previousButton = new();
    private readonly Button _nextButton = new();
    private readonly Button _exportPdfButton = new();
    private readonly Button _exportTiffButton = new();
    private readonly ToolTip _licenseToolTip = new();
    private readonly System.Windows.Forms.Timer _licenseTimer = new() { Interval = 10_000 };

    public MainForm(LicenseManager licenseManager, LicenseSession licenseSession)
    {
        _licenseManager = licenseManager;
        _licenseSession = licenseSession;
        Text = "Xếp ảnh A3";
        StartPosition = FormStartPosition.CenterScreen;
        AutoScaleMode = AutoScaleMode.Dpi;
        ClientSize = new Size(1180, 760);
        MinimumSize = new Size(1000, 700);
        Font = new Font("Segoe UI", 10);
        BuildInterface();
        UpdateLicenseInfo();
        _licenseTimer.Tick += async (_, _) => await VerifyLicenseAsync();
        _licenseTimer.Start();
        Activated += async (_, _) => await VerifyLicenseAsync();
        _ready = true;
        RebuildLayout(false);
    }

    public bool RequiresRelogin { get; private set; }
    public bool ShouldClearStoredLicense { get; private set; }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        _licenseTimer.Stop();
        _licenseTimer.Dispose();
        _licenseToolTip.Dispose();
        foreach (Piece piece in _pieces)
            piece.Dispose();
        base.OnFormClosed(e);
    }

    private void BuildInterface()
    {
        var shell = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 2,
            Margin = new Padding(0),
            Padding = new Padding(0)
        };
        shell.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        shell.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        shell.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        var menu = new MenuStrip
        {
            Dock = DockStyle.Top,
            Margin = new Padding(0)
        };
        var fileMenu = new ToolStripMenuItem("Tệp");
        fileMenu.DropDownItems.Add("Thêm ảnh…", null, async (_, _) => await ChooseImagesAsync());
        fileMenu.DropDownItems.Add(new ToolStripSeparator());
        fileMenu.DropDownItems.Add("Thoát", null, (_, _) => Close());
        menu.Items.Add(fileMenu);
        MainMenuStrip = menu;

        var root = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            Padding = new Padding(18, 12, 18, 14),
            ColumnCount = 1,
            RowCount = 2,
            Margin = new Padding(0)
        };
        root.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        root.Controls.Add(BuildHeader(), 0, 0);
        root.Controls.Add(BuildContent(), 0, 1);
        shell.Controls.Add(menu, 0, 0);
        shell.Controls.Add(root, 0, 1);
        Controls.Add(shell);
    }

    private Control BuildHeader()
    {
        var header = new TableLayoutPanel
        {
            Dock = DockStyle.Top,
            AutoSize = true,
            ColumnCount = 1,
            RowCount = 1,
            Margin = new Padding(0, 0, 0, 12)
        };
        var toolbar = new FlowLayoutPanel
        {
            Dock = DockStyle.Top,
            AutoSize = true,
            WrapContents = true,
            Margin = new Padding(0)
        };
        var addButton = Button("Thêm ảnh…", async (_, _) => await ChooseImagesAsync());
        var removeButton = Button("Xóa mục chọn", (_, _) => RemoveSelected());
        var clearButton = Button("Xóa tất cả", (_, _) => ClearAll());
        _exportPdfButton.Text = "Xuất PDF";
        _exportPdfButton.AutoSize = true;
        _exportPdfButton.Click += (_, _) => ExportPdf();
        _exportTiffButton.Text = "Xuất TIFF";
        _exportTiffButton.AutoSize = true;
        _exportTiffButton.Click += (_, _) => ExportTiff();
        toolbar.Controls.AddRange([addButton, removeButton, clearButton, _exportPdfButton, _exportTiffButton]);
        header.Controls.Add(toolbar, 0, 0);
        return header;
    }

    private Control BuildContent()
    {
        var content = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 2,
            RowCount = 1
        };
        // Leave enough room for Vietnamese labels at 125–200% Windows DPI.
        // The previous 340 px column clipped controls and check-box captions.
        content.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 390));
        content.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        content.Controls.Add(BuildSidebar(), 0, 0);
        content.Controls.Add(BuildPreviewColumn(), 1, 0);
        return content;
    }

    private Control BuildSidebar()
    {
        var side = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 6,
            Padding = new Padding(0, 0, 14, 0)
        };
        side.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        side.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        side.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        side.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        side.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        side.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

        side.Controls.Add(SectionLabel("THIẾT LẬP TRANG"), 0, 0);
        side.Controls.Add(BuildSettings(), 0, 1);

        _rotationCheck.Text = "Giữ đồng nhất chiều dọc/ngang (xoay 180°)";
        _rotationCheck.Checked = true;
        _rotationCheck.AutoSize = true;
        _rotationCheck.CheckedChanged += SettingsChanged;
        side.Controls.Add(_rotationCheck, 0, 2);

        _splitCheck.Text = "Tự tách vật thể khỏi nền";
        _splitCheck.Checked = true;
        _splitCheck.AutoSize = true;
        _splitCheck.Margin = new Padding(3, 2, 3, 12);
        side.Controls.Add(_splitCheck, 0, 3);
        side.Controls.Add(SectionLabel("VẬT THỂ ĐÃ NHẬN"), 0, 4);

        _pieceList.Dock = DockStyle.Fill;
        _pieceList.View = View.Details;
        _pieceList.FullRowSelect = true;
        _pieceList.MultiSelect = true;
        _pieceList.HideSelection = false;
        _pieceList.SelectedIndexChanged += (_, _) =>
        {
            if (!_syncingPieceSelection)
                ShowPageForSelectedPiece();
        };
        _pieceList.Columns.Add("Vật thể", 150);
        _pieceList.Columns.Add("Kích thước / DPI", 170);
        side.Controls.Add(_pieceList, 0, 5);
        return side;
    }

    private Control BuildSettings()
    {
        var grid = new TableLayoutPanel
        {
            AutoSize = true,
            Dock = DockStyle.Top,
            ColumnCount = 2,
            RowCount = 4,
            Margin = new Padding(0, 4, 0, 8)
        };
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 44));
        grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 56));

        _paperSize.DropDownStyle = ComboBoxStyle.DropDownList;
        _paperSize.Items.AddRange(["A3", "A4"]);
        _paperSize.SelectedIndex = 0;
        _paperSize.Dock = DockStyle.Fill;
        _paperSize.SelectedIndexChanged += SettingsChanged;

        _orientation.DropDownStyle = ComboBoxStyle.DropDownList;
        _orientation.Items.AddRange(["Dọc", "Ngang"]);
        _orientation.SelectedIndex = 0;
        _orientation.Dock = DockStyle.Fill;
        _orientation.SelectedIndexChanged += SettingsChanged;

        ConfigureNumeric(_dpiField, 36, 1200, 150, 0, 1);
        ConfigureNumeric(_marginField, 0, 80, 0, 1, 0.5m);
        ConfigureNumeric(_gapField, 0, 80, 1, 1, 0.5m);

        AddSettingRow(grid, 0, "Khổ giấy", _paperSize);
        AddSettingRow(grid, 1, "Hướng giấy", _orientation);
        AddSettingRow(grid, 2, "Lề", UnitControl(_marginField, "mm"));
        AddSettingRow(grid, 3, "Khoảng cách", UnitControl(_gapField, "mm"));
        return grid;
    }

    private Control BuildPreviewColumn()
    {
        var column = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            ColumnCount = 1,
            RowCount = 2
        };
        column.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        // The footer contains two status lines. Auto sizing prevents the second
        // line from disappearing when Windows text scaling is above 100%.
        column.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        _preview.Dock = DockStyle.Fill;
        _preview.FilesDropped += paths => _ = ProcessFilesAsync(paths);
        _preview.PieceSelected += SelectPieceFromPreview;
        _preview.PageChanged += HandlePreviewPageChanged;
        column.Controls.Add(_preview, 0, 0);

        var controls = new TableLayoutPanel
        {
            Dock = DockStyle.Fill,
            AutoSize = true,
            AutoSizeMode = AutoSizeMode.GrowAndShrink,
            ColumnCount = 5,
            RowCount = 1,
            Padding = new Padding(0, 7, 0, 0)
        };
        controls.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        controls.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        controls.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        controls.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        controls.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));

        _previousButton.Text = "‹ Trang trước";
        _previousButton.AutoSize = true;
        _previousButton.Click += (_, _) => ChangePage(-1);
        _nextButton.Text = "Trang sau ›";
        _nextButton.AutoSize = true;
        _nextButton.Click += (_, _) => ChangePage(1);
        _pageLabel.AutoSize = true;
        _pageLabel.Anchor = AnchorStyles.Left;
        _statusLabel.AutoSize = true;
        _statusLabel.Anchor = AnchorStyles.Right;
        _statusLabel.TextAlign = ContentAlignment.MiddleRight;

        _licenseInfoLabel.AutoSize = true;
        _licenseInfoLabel.Anchor = AnchorStyles.Right;
        _licenseInfoLabel.TextAlign = ContentAlignment.MiddleRight;
        _licenseInfoLabel.Font = new Font(Font.FontFamily, 8.5F);
        _licenseInfoLabel.ForeColor = Color.DimGray;

        var information = new TableLayoutPanel
        {
            AutoSize = true,
            Anchor = AnchorStyles.Right,
            ColumnCount = 1,
            RowCount = 2,
            Margin = new Padding(8, 0, 0, 0)
        };
        information.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        information.RowStyles.Add(new RowStyle(SizeType.AutoSize));
        information.Controls.Add(_statusLabel, 0, 0);
        information.Controls.Add(_licenseInfoLabel, 0, 1);

        controls.Controls.Add(_previousButton, 0, 0);
        controls.Controls.Add(_pageLabel, 1, 0);
        controls.Controls.Add(_nextButton, 2, 0);
        controls.Controls.Add(new Panel(), 3, 0);
        controls.Controls.Add(information, 4, 0);
        column.Controls.Add(controls, 0, 1);
        return column;
    }

    private async Task VerifyLicenseAsync()
    {
        if (_checkingLicense || IsDisposed || Disposing)
            return;

        _checkingLicense = true;
        try
        {
            _licenseSession = await _licenseManager.VerifyCurrentSessionAsync();
            UpdateLicenseInfo();
        }
        catch (LicenseException error) when (error.IsNetworkError)
        {
            _licenseInfoLabel.Text = $"Mã thiết bị: {_licenseSession.DeviceId} • Đang chờ kết nối giấy phép";
            _licenseInfoLabel.ForeColor = Color.DarkOrange;
        }
        catch (LicenseException error)
        {
            _licenseTimer.Stop();
            RequiresRelogin = true;
            ShouldClearStoredLicense = error.InvalidatesStoredLicense;
            MessageBox.Show(
                this,
                error.Message,
                "Giấy phép không còn hợp lệ",
                MessageBoxButtons.OK,
                MessageBoxIcon.Warning);
            Close();
        }
        catch
        {
            _licenseInfoLabel.Text = $"Mã thiết bị: {_licenseSession.DeviceId} • Chưa thể kiểm tra giấy phép";
            _licenseInfoLabel.ForeColor = Color.DarkOrange;
        }
        finally
        {
            _checkingLicense = false;
        }
    }

    private void UpdateLicenseInfo()
    {
        string expiration = FormatExpiration(_licenseSession.License.ExpiresAt);
        string text = $"Mã thiết bị: {_licenseSession.DeviceId} • Hạn dùng: {expiration}";
        _licenseInfoLabel.Text = text;
        _licenseInfoLabel.AutoEllipsis = true;
        _licenseToolTip.SetToolTip(_licenseInfoLabel, text);
        _licenseInfoLabel.ForeColor = Color.DimGray;
    }

    private static string FormatExpiration(DateTimeOffset? expiration)
    {
        if (expiration is null)
            return "Chưa thiết lập";

        if (expiration.Value - DateTimeOffset.UtcNow > TimeSpan.FromDays(365 * 100))
            return "Không thời hạn";

        return expiration.Value.ToLocalTime().ToString("dd/MM/yyyy", CultureInfo.GetCultureInfo("vi-VN"));
    }

    private PageSpec CurrentSpec => new()
    {
        Paper = _paperSize.SelectedIndex == 1 ? PaperFormat.A4 : PaperFormat.A3,
        Landscape = _orientation.SelectedIndex == 1,
        Dpi = (double)_dpiField.Value,
        MarginMM = (double)_marginField.Value,
        GapMM = (double)_gapField.Value,
        AllowRotation = _rotationCheck.Checked
    };

    private async Task ChooseImagesAsync()
    {
        using var dialog = new OpenFileDialog
        {
            Title = $"Chọn ảnh cần xếp lên {CurrentSpec.PaperName}",
            Multiselect = true,
            Filter = "Tất cả ảnh hỗ trợ|*.tif;*.tiff;*.png;*.jpg;*.jpeg;*.bmp;*.gif;*.heic|TIFF|*.tif;*.tiff|PNG|*.png|JPEG|*.jpg;*.jpeg|Tất cả tệp|*.*"
        };
        if (dialog.ShowDialog(this) == DialogResult.OK)
            await ProcessFilesAsync(dialog.FileNames);
    }

    private async Task ProcessFilesAsync(IEnumerable<string> paths)
    {
        if (_busy)
            return;
        string[] selectedPaths = paths.Where(File.Exists).ToArray();
        if (selectedPaths.Length == 0)
            return;

        _busy = true;
        _preview.InteractionEnabled = false;
        _preview.ShowLoadingProgress(0, "Đang chuẩn bị ảnh…");
        _statusLabel.Text = "Đang phân tích ảnh…";
        _statusLabel.ForeColor = Color.DimGray;
        Refresh();

        var errors = new List<string>();
        var skipped = new List<string>();
        var importedSources = _pieces.Select(piece => NormalizePath(piece.SourcePath)).ToHashSet(StringComparer.OrdinalIgnoreCase);
        bool wasEmpty = _pieces.Count == 0;
        bool adoptedFirstDpi = false;
        int fileIndex = 0;
        int totalFiles = selectedPaths.Length;

        try
        {
            foreach (string path in selectedPaths)
            {
                int currentFileIndex = fileIndex;
                string fileName = Path.GetFileName(path);
                string normalized = NormalizePath(path);
                if (importedSources.Contains(normalized))
                {
                    skipped.Add(fileName);
                    fileIndex++;
                    int skippedProgress = fileIndex * 85 / Math.Max(1, totalFiles);
                    _preview.ShowLoadingProgress(
                        skippedProgress,
                        $"Đã bỏ qua tệp trùng • {fileIndex}/{totalFiles}");
                    continue;
                }

                try
                {
                    bool split = _splitCheck.Checked;
                    var progress = new Progress<ImageLoadProgress>(value =>
                    {
                        int overall = ((currentFileIndex * 100 + value.Percent) * 85) /
                                      Math.Max(100, totalFiles * 100);
                        string message = $"{value.Stage}\n{fileName} • tệp {currentFileIndex + 1}/{totalFiles}";
                        _preview.ShowLoadingProgress(overall, message);
                        _statusLabel.Text = $"Đang phân tích ảnh… {overall}%";
                        _statusLabel.ForeColor = Color.DimGray;
                    });
                    List<Piece> loaded = await Task.Run(() => ImageProcessor.LoadPieces(path, split, progress));
                    _pieces.AddRange(loaded);
                    importedSources.Add(normalized);
                    if (wasEmpty && !adoptedFirstDpi && loaded.Count > 0)
                    {
                        decimal sourceDpi = Math.Clamp((decimal)loaded[0].DpiX, _dpiField.Minimum, _dpiField.Maximum);
                        _dpiField.Value = Math.Round(sourceDpi, 0);
                        adoptedFirstDpi = true;
                    }
                }
                catch (Exception exception)
                {
                    errors.Add(exception.Message);
                }
                finally
                {
                    fileIndex++;
                    int completedProgress = fileIndex * 85 / Math.Max(1, totalFiles);
                    _preview.ShowLoadingProgress(
                        completedProgress,
                        $"Đã xử lý {fileIndex}/{totalFiles} tệp");
                }
            }

            ReloadPieceList();
            string paperName = CurrentSpec.PaperName;
            _preview.ShowLoadingProgress(88, $"Đang sắp xếp vật thể lên trang {paperName}…");
            _statusLabel.Text = $"Đang tạo bố cục {paperName}… 88%";
            await RebuildLayoutAsync(false);

            _preview.ShowLoadingProgress(100, "Hoàn tất");
            _statusLabel.Text = "Hoàn tất • 100%";
            await Task.Delay(220);
        }
        finally
        {
            _busy = false;
            UseWaitCursor = false;
            _preview.HideLoadingProgress();
            UpdateControls();
        }

        if (skipped.Count > 0)
        {
            _statusLabel.Text = $"Đã bỏ qua tệp đã có: {string.Join(", ", skipped)}";
            _statusLabel.ForeColor = Color.DarkOrange;
        }
        if (errors.Count > 0)
            MessageBox.Show(this, string.Join(Environment.NewLine, errors), "Không thể hoàn tất", MessageBoxButtons.OK, MessageBoxIcon.Warning);
    }

    private async Task<bool> RebuildLayoutAsync(bool showError)
    {
        PageSpec spec = CurrentSpec;
        Piece[] pieces = _pieces.ToArray();
        _preview.Spec = spec;
        _displayedError = null;
        _hasManualAdjustments = false;
        try
        {
            _pages = await Task.Run(() => XepAnhA3.Windows.LayoutEngine.Arrange(pieces, spec));
            _currentPage = Math.Min(_currentPage, Math.Max(0, _pages.Count - 1));
        }
        catch (Exception exception)
        {
            _pages = [];
            _currentPage = 0;
            _displayedError = exception.Message;
            if (showError)
                MessageBox.Show(this, exception.Message, "Không thể hoàn tất", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        UpdateControls();
        return _pages.Count > 0;
    }

    private void RemoveSelected()
    {
        foreach (int index in _pieceList.SelectedIndices.Cast<int>().OrderByDescending(index => index))
        {
            if (index < 0 || index >= _pieces.Count)
                continue;
            Piece piece = _pieces[index];
            _pieces.RemoveAt(index);
            piece.Dispose();
        }
        ReloadPieceList();
        RebuildLayout(false);
    }

    private void ClearAll()
    {
        foreach (Piece piece in _pieces)
            piece.Dispose();
        _pieces.Clear();
        _pages.Clear();
        _currentPage = 0;
        _hasManualAdjustments = false;
        ReloadPieceList();
        UpdateControls();
    }

    private void SettingsChanged(object? sender, EventArgs e)
    {
        if (_ready && !_busy)
            RebuildLayout(false);
    }

    private bool RebuildLayout(bool showError)
    {
        PageSpec spec = CurrentSpec;
        _preview.Spec = spec;
        _displayedError = null;
        _hasManualAdjustments = false;
        try
        {
            _pages = XepAnhA3.Windows.LayoutEngine.Arrange(_pieces, spec);
            _currentPage = Math.Min(_currentPage, Math.Max(0, _pages.Count - 1));
        }
        catch (Exception exception)
        {
            _pages = [];
            _currentPage = 0;
            _displayedError = exception.Message;
            if (showError)
                MessageBox.Show(this, exception.Message, "Không thể hoàn tất", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        UpdateControls();
        return _pages.Count > 0;
    }

    private void UpdateControls()
    {
        bool hasPages = _pages.Count > 0;
        _exportPdfButton.Enabled = hasPages;
        _exportTiffButton.Enabled = hasPages;
        _previousButton.Enabled = _currentPage > 0;
        _nextButton.Enabled = _currentPage + 1 < _pages.Count;
        _preview.Page = hasPages ? _pages[_currentPage] : null;
        _preview.Spec = CurrentSpec;
        _preview.InteractionEnabled = hasPages && !_busy;
        Guid? selectedPieceId = _pieceList.SelectedIndices.Count > 0
            ? _pieces[_pieceList.SelectedIndices[0]].Id
            : null;
        _preview.SelectedPieceId = hasPages && selectedPieceId is Guid selectedId &&
            _pages[_currentPage].Placements.Any(placement => placement.Piece.Id == selectedId)
                ? selectedId
                : null;
        _pageLabel.Text = hasPages ? $"Trang {_currentPage + 1}/{_pages.Count}" : "Trang 0/0";

        if (_displayedError is not null)
        {
            _statusLabel.Text = _displayedError;
            _statusLabel.ForeColor = Color.Firebrick;
        }
        else if (_pieces.Count == 0)
        {
            _statusLabel.Text = "Chưa có ảnh";
            _statusLabel.ForeColor = Color.DimGray;
        }
        else
        {
            string manualText = _hasManualAdjustments ? " • đã chỉnh thủ công" : string.Empty;
            _statusLabel.Text = $"{_pieces.Count} vật thể • {_pages.Count} trang • {CurrentSpec.Dpi:0} DPI • tỷ lệ 100%{manualText}";
            _statusLabel.ForeColor = _hasManualAdjustments ? Color.RoyalBlue : Color.ForestGreen;
        }
    }

    private void ChangePage(int delta)
    {
        int next = _currentPage + delta;
        if (next < 0 || next >= _pages.Count)
            return;
        _currentPage = next;
        UpdateControls();
    }

    private void ShowPageForSelectedPiece()
    {
        int row = _pieceList.SelectedIndices.Count > 0 ? _pieceList.SelectedIndices[0] : -1;
        if (row < 0 || row >= _pieces.Count)
            return;

        Guid selectedId = _pieces[row].Id;
        int pageIndex = _pages.FindIndex(page =>
            page.Placements.Any(placement => placement.Piece.Id == selectedId));
        if (pageIndex < 0)
            return;

        _currentPage = pageIndex;
        UpdateControls();
    }

    private void SelectPieceFromPreview(Guid? pieceId)
    {
        _syncingPieceSelection = true;
        try
        {
            foreach (ListViewItem item in _pieceList.SelectedItems.Cast<ListViewItem>().ToArray())
                item.Selected = false;

            if (pieceId is not Guid selectedId)
                return;

            int row = _pieces.FindIndex(piece => piece.Id == selectedId);
            if (row < 0 || row >= _pieceList.Items.Count)
                return;

            _pieceList.Items[row].Selected = true;
            _pieceList.Items[row].Focused = true;
            _pieceList.EnsureVisible(row);
        }
        finally
        {
            _syncingPieceSelection = false;
        }
    }

    private void HandlePreviewPageChanged(LayoutPage page)
    {
        if (_currentPage < 0 || _currentPage >= _pages.Count)
            return;

        _pages[_currentPage] = page;
        _hasManualAdjustments = true;
        _statusLabel.Text = $"{_pieces.Count} vật thể • {_pages.Count} trang • " +
                            $"{CurrentSpec.Dpi:0} DPI • tỷ lệ 100% • đã chỉnh thủ công";
        _statusLabel.ForeColor = Color.RoyalBlue;
    }

    private void ExportPdf()
    {
        if (_pages.Count == 0 && !RebuildLayout(true))
            return;
        PageSpec spec = CurrentSpec;
        using var dialog = new SaveFileDialog
        {
            Title = $"Xuất bố cục {spec.PaperName} dạng PDF",
            Filter = "PDF|*.pdf",
            FileName = $"Bo-cuc-{spec.PaperName}.pdf",
            AddExtension = true,
            DefaultExt = "pdf"
        };
        if (dialog.ShowDialog(this) != DialogResult.OK)
            return;
        Export(() => Exporter.WritePdf(_pages, spec, dialog.FileName), dialog.FileName);
    }

    private void ExportTiff()
    {
        if (_pages.Count == 0 && !RebuildLayout(true))
            return;
        PageSpec spec = CurrentSpec;
        using var dialog = new SaveFileDialog
        {
            Title = $"Xuất bố cục {spec.PaperName} dạng TIFF",
            Filter = "TIFF|*.tif;*.tiff",
            FileName = $"Bo-cuc-{spec.PaperName}.tif",
            AddExtension = true,
            DefaultExt = "tif"
        };
        if (dialog.ShowDialog(this) != DialogResult.OK)
            return;
        Export(() => Exporter.WriteTiff(_pages, spec, dialog.FileName), dialog.FileName);
    }

    private void Export(Action action, string path)
    {
        UseWaitCursor = true;
        _statusLabel.Text = "Đang xuất tệp…";
        _statusLabel.ForeColor = Color.DimGray;
        Refresh();
        try
        {
            action();
            MessageBox.Show(
                this,
                $"Đã lưu tại:\n{path}\n\nKhi in, chọn 100% / Actual Size và tắt “Fit to page”.",
                "Đã xuất thành công",
                MessageBoxButtons.OK,
                MessageBoxIcon.Information);
        }
        catch (Exception exception)
        {
            MessageBox.Show(this, exception.Message, "Không thể xuất tệp", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
        finally
        {
            UseWaitCursor = false;
            UpdateControls();
        }
    }

    private void ReloadPieceList()
    {
        _pieceList.BeginUpdate();
        _pieceList.Items.Clear();
        foreach (Piece piece in _pieces)
        {
            var item = new ListViewItem(piece.Name);
            item.SubItems.Add(string.Format(
                CultureInfo.CurrentCulture,
                "{0:0.0} × {1:0.0} mm • {2:0} DPI",
                piece.WidthMM,
                piece.HeightMM,
                piece.DpiX));
            _pieceList.Items.Add(item);
        }
        _pieceList.EndUpdate();
    }

    private static string NormalizePath(string path) =>
        Path.GetFullPath(path).TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar);

    private static Button Button(string text, EventHandler click)
    {
        var button = new Button { Text = text, AutoSize = true, Margin = new Padding(0, 0, 7, 0) };
        button.Click += click;
        return button;
    }

    private static Label SectionLabel(string text) => new()
    {
        Text = text,
        AutoSize = true,
        Font = new Font("Segoe UI", 8, FontStyle.Bold),
        ForeColor = Color.DimGray,
        Margin = new Padding(0, 4, 0, 4)
    };

    private void ConfigureNumeric(
        NumericUpDown field,
        decimal minimum,
        decimal maximum,
        decimal value,
        int decimalPlaces,
        decimal increment)
    {
        field.Minimum = minimum;
        field.Maximum = maximum;
        field.Value = value;
        field.DecimalPlaces = decimalPlaces;
        field.Increment = increment;
        field.TextAlign = HorizontalAlignment.Right;
        field.Width = 82;
        field.ValueChanged += SettingsChanged;
    }

    private static void AddSettingRow(TableLayoutPanel grid, int row, string label, Control control)
    {
        var text = new Label { Text = label, AutoSize = true, Anchor = AnchorStyles.Left };
        control.Anchor = AnchorStyles.Left | AnchorStyles.Right;
        control.Margin = new Padding(3, 3, 0, 3);
        grid.Controls.Add(text, 0, row);
        grid.Controls.Add(control, 1, row);
    }

    private static Control UnitControl(Control field, string unit)
    {
        var panel = new FlowLayoutPanel
        {
            AutoSize = true,
            WrapContents = false,
            FlowDirection = FlowDirection.LeftToRight,
            Margin = new Padding(0)
        };
        panel.Controls.Add(field);
        panel.Controls.Add(new Label { Text = unit, AutoSize = true, Anchor = AnchorStyles.Left, Margin = new Padding(3, 6, 0, 0), ForeColor = Color.DimGray });
        return panel;
    }
}
