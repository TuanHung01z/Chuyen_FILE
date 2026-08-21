using System.Drawing.Drawing2D;

namespace XepAnhA3.Windows;

internal sealed class PreviewControl : Control
{
    private LayoutPage? _page;
    private Guid? _selectedPieceId;
    private Guid? _draggedPieceId;
    private PointF _dragOffset;
    private bool _interactionEnabled = true;
    private int? _loadingProgress;
    private string _loadingMessage = string.Empty;
    private PageSpec _spec = new()
    {
        Landscape = false,
        Dpi = 150,
        MarginMM = 0,
        GapMM = 0,
        AllowRotation = true
    };

    public LayoutPage? Page
    {
        get => _page;
        set { _page = value; Invalidate(); }
    }

    public PageSpec Spec
    {
        get => _spec;
        set { _spec = value; Invalidate(); }
    }

    public Guid? SelectedPieceId
    {
        get => _selectedPieceId;
        set
        {
            if (_selectedPieceId == value)
                return;
            _selectedPieceId = value;
            Invalidate();
        }
    }

    public bool InteractionEnabled
    {
        get => _interactionEnabled;
        set
        {
            _interactionEnabled = value;
            if (!value)
            {
                _draggedPieceId = null;
                Capture = false;
                Cursor = Cursors.Default;
            }
        }
    }

    public void ShowLoadingProgress(int percent, string message)
    {
        _loadingProgress = Math.Clamp(percent, 0, 100);
        _loadingMessage = message;
        Invalidate();
    }

    public void HideLoadingProgress()
    {
        _loadingProgress = null;
        _loadingMessage = string.Empty;
        Invalidate();
    }

    public event Action<string[]>? FilesDropped;
    public event Action<Guid?>? PieceSelected;
    public event Action<LayoutPage>? PageChanged;

    public PreviewControl()
    {
        DoubleBuffered = true;
        ResizeRedraw = true;
        AllowDrop = true;
        BackColor = Color.FromArgb(235, 235, 235);
        DragEnter += HandleDragEnter;
        DragDrop += HandleDragDrop;
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        Graphics graphics = e.Graphics;
        graphics.SmoothingMode = SmoothingMode.AntiAlias;
        graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
        graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;

        if (_page is null)
        {
            const string text = "Kéo ảnh TIFF, PNG hoặc JPG vào đây";
            using var font = new Font(Font.FontFamily, 13, FontStyle.Bold);
            SizeF size = graphics.MeasureString(text, font);
            graphics.DrawString(text, font, Brushes.DimGray, (Width - size.Width) / 2, (Height - size.Height) / 2);
            DrawLoadingOverlay(graphics);
            return;
        }

        const float sideInset = 28;
        const float topInset = 18;
        const float bottomInset = 52;
        float availableWidth = Math.Max(1, Width - sideInset * 2);
        float availableHeight = Math.Max(1, Height - topInset - bottomInset);
        float scale = Math.Min(availableWidth / _spec.PixelWidth, availableHeight / _spec.PixelHeight);
        float pageWidth = _spec.PixelWidth * scale;
        float pageHeight = _spec.PixelHeight * scale;
        var pageRect = new RectangleF(
            (Width - pageWidth) / 2,
            topInset + (availableHeight - pageHeight) / 2,
            pageWidth,
            pageHeight);

        using (var shadow = new SolidBrush(Color.FromArgb(45, 0, 0, 0)))
            graphics.FillRectangle(shadow, pageRect.X + 5, pageRect.Y + 5, pageRect.Width, pageRect.Height);
        graphics.FillRectangle(Brushes.White, pageRect);

        GraphicsState state = graphics.Save();
        graphics.SetClip(pageRect);
        (Placement Placement, RectangleF Rect)? selectedMeasurement = null;
        for (int index = 0; index < _page.Placements.Count; index++)
        {
            Placement placement = _page.Placements[index];
            var destination = new RectangleF(
                pageRect.X + placement.X * scale,
                pageRect.Y + placement.Y * scale,
                placement.Width * scale,
                placement.Height * scale);
            Bitmap image = placement.Piece.TransparentImage(placement.Rotation);
            graphics.DrawImage(image, destination, new RectangleF(0, 0, image.Width, image.Height), GraphicsUnit.Pixel);

            if (placement.Piece.Id == _selectedPieceId)
            {
                using var selectionPen = new Pen(Color.FromArgb(40, 106, 230), 2.5F)
                {
                    DashStyle = DashStyle.Dash
                };
                graphics.DrawRectangle(
                    selectionPen,
                    destination.X - 2,
                    destination.Y - 2,
                    destination.Width + 4,
                    destination.Height + 4);
                selectedMeasurement = (placement, destination);
            }

            if (destination.Width > 38 && destination.Height > 28)
            {
                string badgeText = (index + 1).ToString();
                using var badgeFont = new Font(Font.FontFamily, 8, FontStyle.Bold);
                SizeF textSize = graphics.MeasureString(badgeText, badgeFont);
                var badgeRect = new RectangleF(destination.X + 5, destination.Y + 5, textSize.Width + 10, 19);
                using var badgeBrush = new SolidBrush(Color.FromArgb(220, 35, 135, 235));
                using GraphicsPath path = RoundedRectangle(badgeRect, 8);
                graphics.FillPath(badgeBrush, path);
                graphics.DrawString(badgeText, badgeFont, Brushes.White, badgeRect.X + 5, badgeRect.Y + 2);
            }
        }
        if (selectedMeasurement is { } measurement)
            DrawMeasurements(graphics, measurement.Placement, measurement.Rect);
        graphics.Restore(state);
        graphics.DrawRectangle(Pens.Gray, pageRect.X, pageRect.Y, pageRect.Width, pageRect.Height);

        string[] sourceNames = _page.Placements
            .Select(placement => Path.GetFileName(placement.Piece.SourcePath))
            .Distinct(StringComparer.OrdinalIgnoreCase)
            .OrderBy(name => name, StringComparer.OrdinalIgnoreCase)
            .ToArray();
        if (sourceNames.Length > 0)
        {
            string sourceText = "Tệp gốc: " + string.Join(", ", sourceNames);
            var labelRect = new Rectangle(
                (int)Math.Round(pageRect.X),
                (int)Math.Ceiling(pageRect.Bottom + 7),
                Math.Max(1, (int)Math.Round(pageRect.Width)),
                26);
            using var labelFont = new Font(Font, FontStyle.Bold);
            TextRenderer.DrawText(
                graphics,
                sourceText,
                labelFont,
                labelRect,
                Color.FromArgb(24, 24, 24),
                TextFormatFlags.HorizontalCenter |
                TextFormatFlags.VerticalCenter |
                TextFormatFlags.EndEllipsis |
                TextFormatFlags.NoPrefix);
        }
        DrawLoadingOverlay(graphics);
    }

    private void DrawMeasurements(Graphics graphics, Placement placement, RectangleF rect)
    {
        if (_spec.Dpi <= 0 || rect.Width < 28 || rect.Height < 28)
            return;

        float edgeOffset = Math.Min(16, Math.Max(8, Math.Min(rect.Width, rect.Height) * 0.08F));
        float horizontalInset = Math.Min(18, Math.Max(7, rect.Width * 0.06F));
        float verticalInset = Math.Min(18, Math.Max(7, rect.Height * 0.06F));
        float horizontalY = rect.Bottom - edgeOffset;
        float verticalX = rect.Right - edgeOffset;
        var horizontalStart = new PointF(rect.Left + horizontalInset, horizontalY);
        var horizontalEnd = new PointF(rect.Right - horizontalInset, horizontalY);
        var verticalStart = new PointF(verticalX, rect.Top + verticalInset);
        var verticalEnd = new PointF(verticalX, rect.Bottom - verticalInset);

        Color measurementColor = Color.FromArgb(158, 40, 106, 230);
        DrawDimensionArrow(graphics, horizontalStart, horizontalEnd, measurementColor);
        DrawDimensionArrow(graphics, verticalStart, verticalEnd, measurementColor);

        double widthCM = placement.Width / _spec.Dpi * 2.54;
        double heightCM = placement.Height / _spec.Dpi * 2.54;
        DrawMeasurementLabel(
            graphics,
            $"{widthCM:0.0} cm",
            new PointF((horizontalStart.X + horizontalEnd.X) / 2F, horizontalY));
        DrawMeasurementLabel(
            graphics,
            $"{heightCM:0.0} cm",
            new PointF(verticalX, (verticalStart.Y + verticalEnd.Y) / 2F),
            -90F);
    }

    private static void DrawDimensionArrow(Graphics graphics, PointF start, PointF end, Color color)
    {
        float deltaX = end.X - start.X;
        float deltaY = end.Y - start.Y;
        float length = MathF.Sqrt(deltaX * deltaX + deltaY * deltaY);
        if (length <= 8)
            return;

        float unitX = deltaX / length;
        float unitY = deltaY / length;
        float perpendicularX = -unitY;
        float perpendicularY = unitX;
        float headLength = Math.Min(7, Math.Max(4, length * 0.08F));
        float headWidth = headLength * 0.58F;
        PointF Head(PointF point, float direction, float side) => new(
            point.X + unitX * headLength * direction + perpendicularX * headWidth * side,
            point.Y + unitY * headLength * direction + perpendicularY * headWidth * side);

        using var pen = new Pen(color, 1.6F)
        {
            StartCap = LineCap.Round,
            EndCap = LineCap.Round,
            LineJoin = LineJoin.Round
        };
        graphics.DrawLine(pen, start, end);
        graphics.DrawLine(pen, start, Head(start, 1, 1));
        graphics.DrawLine(pen, start, Head(start, 1, -1));
        graphics.DrawLine(pen, end, Head(end, -1, 1));
        graphics.DrawLine(pen, end, Head(end, -1, -1));
    }

    private void DrawMeasurementLabel(
        Graphics graphics,
        string text,
        PointF center,
        float rotationDegrees = 0)
    {
        GraphicsState state = graphics.Save();
        try
        {
            graphics.TranslateTransform(center.X, center.Y);
            if (rotationDegrees != 0)
                graphics.RotateTransform(rotationDegrees);

            using var font = new Font(Font.FontFamily, 8F, FontStyle.Bold);
            SizeF textSize = graphics.MeasureString(text, font);
            var labelRect = new RectangleF(
                -textSize.Width / 2F - 5,
                -textSize.Height / 2F - 2,
                textSize.Width + 10,
                textSize.Height + 4);
            using var background = new SolidBrush(Color.FromArgb(148, 0, 0, 0));
            using GraphicsPath labelPath = RoundedRectangle(labelRect, 5);
            graphics.FillPath(background, labelPath);
            using var format = new StringFormat
            {
                Alignment = StringAlignment.Center,
                LineAlignment = StringAlignment.Center
            };
            graphics.DrawString(text, font, Brushes.White, labelRect, format);
        }
        finally
        {
            graphics.Restore(state);
        }
    }

    private void DrawLoadingOverlay(Graphics graphics)
    {
        if (_loadingProgress is not int progress)
            return;

        float scale = Math.Max(1F, DeviceDpi / 96F);
        float diameter = 118F * scale;
        float ringWidth = 10F * scale;
        float cardWidth = Math.Min(Math.Max(diameter + 90F * scale, 300F * scale), Math.Max(1, Width - 28F * scale));
        float cardHeight = diameter + 104F * scale;
        var card = new RectangleF(
            (Width - cardWidth) / 2F,
            (Height - cardHeight) / 2F,
            cardWidth,
            cardHeight);

        using (var veil = new SolidBrush(Color.FromArgb(150, 245, 245, 245)))
            graphics.FillRectangle(veil, ClientRectangle);

        using (var shadow = new SolidBrush(Color.FromArgb(48, 0, 0, 0)))
        using (GraphicsPath shadowPath = RoundedRectangle(
                   new RectangleF(card.X + 5F * scale, card.Y + 6F * scale, card.Width, card.Height),
                   16F * scale))
            graphics.FillPath(shadow, shadowPath);

        using (var cardBrush = new SolidBrush(Color.White))
        using (GraphicsPath cardPath = RoundedRectangle(card, 16F * scale))
            graphics.FillPath(cardBrush, cardPath);

        var ringRect = new RectangleF(
            card.X + (card.Width - diameter) / 2F,
            card.Y + 24F * scale,
            diameter,
            diameter);
        ringRect.Inflate(-ringWidth / 2F, -ringWidth / 2F);

        using (var trackPen = new Pen(Color.FromArgb(225, 229, 235), ringWidth))
            graphics.DrawEllipse(trackPen, ringRect);
        if (progress > 0)
        {
            using var progressPen = new Pen(Color.FromArgb(35, 120, 225), ringWidth)
            {
                StartCap = LineCap.Round,
                EndCap = LineCap.Round
            };
            graphics.DrawArc(progressPen, ringRect, -90F, progress * 3.6F);
        }

        string percentText = $"{progress}%";
        using (var percentFont = new Font(Font.FontFamily, 21F, FontStyle.Bold))
        {
            SizeF percentSize = graphics.MeasureString(percentText, percentFont);
            graphics.DrawString(
                percentText,
                percentFont,
                Brushes.Black,
                ringRect.X + (ringRect.Width - percentSize.Width) / 2F,
                ringRect.Y + (ringRect.Height - percentSize.Height) / 2F);
        }

        var messageRect = new Rectangle(
            (int)Math.Round(card.X + 18F * scale),
            (int)Math.Round(ringRect.Bottom + 17F * scale),
            Math.Max(1, (int)Math.Round(card.Width - 36F * scale)),
            Math.Max(1, (int)Math.Round(48F * scale)));
        using var messageFont = new Font(Font.FontFamily, 10F, FontStyle.Bold);
        TextRenderer.DrawText(
            graphics,
            _loadingMessage,
            messageFont,
            messageRect,
            Color.FromArgb(70, 70, 70),
            TextFormatFlags.HorizontalCenter |
            TextFormatFlags.VerticalCenter |
            TextFormatFlags.WordBreak |
            TextFormatFlags.EndEllipsis |
            TextFormatFlags.NoPrefix);
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        if (e.Button != MouseButtons.Left || !_interactionEnabled || _page is null ||
            !TryGetPagePoint(e.Location, mustBeInside: true, out PointF point))
            return;

        int hitIndex = -1;
        for (int index = _page.Placements.Count - 1; index >= 0; index--)
        {
            Placement placement = _page.Placements[index];
            int localX = (int)Math.Floor(point.X) - placement.X;
            int localY = (int)Math.Floor(point.Y) - placement.Y;
            if (placement.Piece.ContainsForeground(localX, localY, placement.Rotation, _spec.Dpi))
            {
                hitIndex = index;
                break;
            }
        }

        if (hitIndex < 0 && _selectedPieceId is Guid selectedId)
        {
            int selectedIndex = _page.Placements.FindIndex(
                placement => placement.Piece.Id == selectedId);
            if (selectedIndex >= 0)
            {
                Placement selected = _page.Placements[selectedIndex];
                var selectedRect = new RectangleF(selected.X, selected.Y, selected.Width, selected.Height);
                if (selectedRect.Contains(point))
                    hitIndex = selectedIndex;
            }
        }

        if (hitIndex < 0)
        {
            SelectedPieceId = null;
            _draggedPieceId = null;
            PieceSelected?.Invoke(null);
            return;
        }

        Placement hit = _page.Placements[hitIndex];
        SelectedPieceId = hit.Piece.Id;
        _draggedPieceId = hit.Piece.Id;
        _dragOffset = new PointF(point.X - hit.X, point.Y - hit.Y);
        Focus();
        Capture = true;
        Cursor = Cursors.SizeAll;
        PieceSelected?.Invoke(hit.Piece.Id);
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (!_interactionEnabled || _page is null)
            return;

        if (_draggedPieceId is Guid draggedId &&
            TryGetPagePoint(e.Location, mustBeInside: false, out PointF point))
        {
            int requestedX = (int)Math.Round(point.X - _dragOffset.X, MidpointRounding.AwayFromZero);
            int requestedY = (int)Math.Round(point.Y - _dragOffset.Y, MidpointRounding.AwayFromZero);
            if (_page.MovePlacement(draggedId, requestedX, requestedY, _spec))
            {
                Invalidate();
                PageChanged?.Invoke(_page);
            }
            return;
        }

        Cursor = TryGetPagePoint(e.Location, mustBeInside: true, out _)
            ? Cursors.Hand
            : Cursors.Default;
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        base.OnMouseUp(e);
        if (e.Button != MouseButtons.Left)
            return;
        _draggedPieceId = null;
        Capture = false;
        Cursor = _interactionEnabled ? Cursors.Hand : Cursors.Default;
    }

    protected override void OnMouseCaptureChanged(EventArgs e)
    {
        base.OnMouseCaptureChanged(e);
        if (!Capture)
            _draggedPieceId = null;
    }

    protected override void OnMouseLeave(EventArgs e)
    {
        base.OnMouseLeave(e);
        if (_draggedPieceId is null)
            Cursor = Cursors.Default;
    }

    private void HandleDragEnter(object? sender, DragEventArgs e)
    {
        e.Effect = e.Data?.GetDataPresent(DataFormats.FileDrop) == true
            ? DragDropEffects.Copy
            : DragDropEffects.None;
    }

    private void HandleDragDrop(object? sender, DragEventArgs e)
    {
        if (e.Data?.GetData(DataFormats.FileDrop) is string[] paths && paths.Length > 0)
            FilesDropped?.Invoke(paths);
    }

    private bool TryGetPagePoint(Point controlPoint, bool mustBeInside, out PointF pagePoint)
    {
        pagePoint = PointF.Empty;
        if (!TryGetPageGeometry(out RectangleF pageRect, out float scale))
            return false;
        if (mustBeInside && !pageRect.Contains(controlPoint))
            return false;

        pagePoint = new PointF(
            (controlPoint.X - pageRect.X) / scale,
            (controlPoint.Y - pageRect.Y) / scale);
        return true;
    }

    private bool TryGetPageGeometry(out RectangleF pageRect, out float scale)
    {
        const float sideInset = 28;
        const float topInset = 18;
        const float bottomInset = 52;
        float availableWidth = Width - sideInset * 2;
        float availableHeight = Height - topInset - bottomInset;
        if (availableWidth <= 0 || availableHeight <= 0 ||
            _spec.PixelWidth <= 0 || _spec.PixelHeight <= 0)
        {
            pageRect = RectangleF.Empty;
            scale = 0;
            return false;
        }

        scale = Math.Min(availableWidth / _spec.PixelWidth, availableHeight / _spec.PixelHeight);
        float pageWidth = _spec.PixelWidth * scale;
        float pageHeight = _spec.PixelHeight * scale;
        pageRect = new RectangleF(
            (Width - pageWidth) / 2,
            topInset + (availableHeight - pageHeight) / 2,
            pageWidth,
            pageHeight);
        return scale > 0;
    }

    private static GraphicsPath RoundedRectangle(RectangleF rect, float radius)
    {
        float diameter = radius * 2;
        var path = new GraphicsPath();
        path.AddArc(rect.X, rect.Y, diameter, diameter, 180, 90);
        path.AddArc(rect.Right - diameter, rect.Y, diameter, diameter, 270, 90);
        path.AddArc(rect.Right - diameter, rect.Bottom - diameter, diameter, diameter, 0, 90);
        path.AddArc(rect.X, rect.Bottom - diameter, diameter, diameter, 90, 90);
        path.CloseFigure();
        return path;
    }
}
