using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace XepAnhA3.Windows;

internal enum PieceRotation
{
    Degrees0 = 0,
    Degrees90 = 90,
    Degrees180 = 180,
    Degrees270 = 270
}

internal readonly record struct PixelSpan(int Min, int Max);

internal sealed class ShapeProfile
{
    private PixelSpan?[]? _columns;

    public int Width { get; }
    public int Height { get; }
    public PixelSpan?[] Rows { get; }
    public PixelSpan?[] Columns => _columns ??= BuildColumns(Width, Rows);

    public long InkArea => Rows.Sum(span => span is null ? 0L : span.Value.Max - span.Value.Min + 1L);

    public ShapeProfile(int width, int height, PixelSpan?[] rows)
    {
        Width = width;
        Height = height;
        Rows = rows;
    }

    private static PixelSpan?[] BuildColumns(int width, IReadOnlyList<PixelSpan?> rows)
    {
        var columns = new PixelSpan?[Math.Max(1, width)];
        for (int y = 0; y < rows.Count; y++)
        {
            PixelSpan? span = rows[y];
            if (span is null)
                continue;

            int start = Math.Max(0, span.Value.Min);
            int end = Math.Min(columns.Length - 1, span.Value.Max);
            for (int x = start; x <= end; x++)
            {
                PixelSpan? existing = columns[x];
                columns[x] = existing is null
                    ? new PixelSpan(y, y)
                    : new PixelSpan(existing.Value.Min, y);
            }
        }
        return columns;
    }

    public ShapeProfile Scaled(int newWidth, int newHeight)
    {
        if (newWidth == Width && newHeight == Height)
            return this;

        int safeWidth = Math.Max(1, newWidth);
        int safeHeight = Math.Max(1, newHeight);
        double scaleX = (double)safeWidth / Width;
        double scaleY = (double)safeHeight / Height;
        var scaledRows = new PixelSpan?[safeHeight];

        for (int y = 0; y < safeHeight; y++)
        {
            int sourceY = Math.Min(Height - 1, (int)(y / scaleY));
            PixelSpan? sourceSpan = Rows[sourceY];
            if (sourceSpan is null)
                continue;

            int minX = Math.Max(0, (int)Math.Floor(sourceSpan.Value.Min * scaleX));
            int maxX = Math.Min(safeWidth - 1, (int)Math.Ceiling((sourceSpan.Value.Max + 1) * scaleX) - 1);
            scaledRows[y] = new PixelSpan(minX, Math.Max(minX, maxX));
        }
        return new ShapeProfile(safeWidth, safeHeight, scaledRows);
    }
}

internal sealed class Piece : IDisposable
{
    public Guid Id { get; } = Guid.NewGuid();
    public string Name { get; }
    public string SourcePath { get; }
    public Bitmap BaseImage { get; }
    public float DpiX { get; }
    public float DpiY { get; }
    public int PixelWidth => BaseImage.Width;
    public int PixelHeight => BaseImage.Height;
    public double WidthMM => PixelWidth / DpiX * 25.4;
    public double HeightMM => PixelHeight / DpiY * 25.4;

    private readonly PixelSpan?[] _baseRows;
    private readonly PixelSpan?[] _baseColumns;
    private readonly byte[] _baseShapeMask;
    private readonly Dictionary<PieceRotation, Bitmap> _transparentCache = new();
    private bool _disposed;

    public Piece(
        string name,
        string sourcePath,
        Bitmap image,
        float dpiX,
        float dpiY,
        PixelSpan?[] shapeRows,
        PixelSpan?[] shapeColumns,
        byte[] shapeMask)
    {
        Name = name;
        SourcePath = sourcePath;
        BaseImage = image;
        DpiX = dpiX;
        DpiY = dpiY;
        _baseRows = shapeRows;
        _baseColumns = shapeColumns;
        _baseShapeMask = shapeMask;
    }

    public ShapeProfile SourceProfile(PieceRotation rotation)
    {
        switch (rotation)
        {
            case PieceRotation.Degrees0:
                return new ShapeProfile(PixelWidth, PixelHeight, _baseRows);
            case PieceRotation.Degrees90:
            {
                var rows = new PixelSpan?[_baseColumns.Length];
                for (int index = 0; index < rows.Length; index++)
                {
                    PixelSpan? span = _baseColumns[index];
                    rows[index] = span is null
                        ? null
                        : new PixelSpan(PixelHeight - 1 - span.Value.Max, PixelHeight - 1 - span.Value.Min);
                }
                return new ShapeProfile(PixelHeight, PixelWidth, rows);
            }
            case PieceRotation.Degrees180:
            {
                var rows = new PixelSpan?[_baseRows.Length];
                for (int index = 0; index < rows.Length; index++)
                {
                    PixelSpan? span = _baseRows[_baseRows.Length - 1 - index];
                    rows[index] = span is null
                        ? null
                        : new PixelSpan(PixelWidth - 1 - span.Value.Max, PixelWidth - 1 - span.Value.Min);
                }
                return new ShapeProfile(PixelWidth, PixelHeight, rows);
            }
            case PieceRotation.Degrees270:
            {
                var rows = new PixelSpan?[_baseColumns.Length];
                for (int index = 0; index < rows.Length; index++)
                {
                    PixelSpan? span = _baseColumns[_baseColumns.Length - 1 - index];
                    rows[index] = span;
                }
                return new ShapeProfile(PixelHeight, PixelWidth, rows);
            }
            default:
                throw new ArgumentOutOfRangeException(nameof(rotation));
        }
    }

    public ShapeProfile LayoutProfile(PieceRotation rotation, double outputDpi)
    {
        ShapeProfile source = SourceProfile(rotation);
        int targetWidth;
        int targetHeight;

        if (rotation is PieceRotation.Degrees0 or PieceRotation.Degrees180)
        {
            targetWidth = Round(PixelWidth / DpiX * outputDpi);
            targetHeight = Round(PixelHeight / DpiY * outputDpi);
        }
        else
        {
            targetWidth = Round(PixelHeight / DpiY * outputDpi);
            targetHeight = Round(PixelWidth / DpiX * outputDpi);
        }
        return source.Scaled(Math.Max(1, targetWidth), Math.Max(1, targetHeight));
    }

    public bool ContainsForeground(
        int layoutX,
        int layoutY,
        PieceRotation rotation,
        double outputDpi)
    {
        ShapeProfile layout = LayoutProfile(rotation, outputDpi);
        if (layoutX < 0 || layoutX >= layout.Width || layoutY < 0 || layoutY >= layout.Height)
            return false;

        ShapeProfile source = SourceProfile(rotation);
        int rotatedX = Math.Min(source.Width - 1, layoutX * source.Width / layout.Width);
        int rotatedY = Math.Min(source.Height - 1, layoutY * source.Height / layout.Height);
        (int X, int Y) basePoint = rotation switch
        {
            PieceRotation.Degrees0 => (rotatedX, rotatedY),
            PieceRotation.Degrees90 => (rotatedY, PixelHeight - 1 - rotatedX),
            PieceRotation.Degrees180 => (PixelWidth - 1 - rotatedX, PixelHeight - 1 - rotatedY),
            PieceRotation.Degrees270 => (PixelWidth - 1 - rotatedY, rotatedX),
            _ => throw new ArgumentOutOfRangeException(nameof(rotation))
        };

        if (basePoint.X < 0 || basePoint.X >= PixelWidth ||
            basePoint.Y < 0 || basePoint.Y >= PixelHeight)
            return false;

        return _baseShapeMask[basePoint.Y * PixelWidth + basePoint.X] != 0;
    }

    public Bitmap TransparentImage(PieceRotation rotation)
    {
        if (_transparentCache.TryGetValue(rotation, out Bitmap? cached))
            return cached;

        Bitmap baseTransparent;
        if (!_transparentCache.TryGetValue(PieceRotation.Degrees0, out baseTransparent!))
        {
            baseTransparent = new Bitmap(PixelWidth, PixelHeight, PixelFormat.Format32bppArgb);
            baseTransparent.SetResolution(DpiX, DpiY);
            using (Graphics graphics = Graphics.FromImage(baseTransparent))
            {
                graphics.CompositingMode = CompositingMode.SourceCopy;
                graphics.DrawImageUnscaled(BaseImage, 0, 0);
            }

            Rectangle rect = new(0, 0, baseTransparent.Width, baseTransparent.Height);
            BitmapData data = baseTransparent.LockBits(rect, ImageLockMode.ReadWrite, PixelFormat.Format32bppArgb);
            try
            {
                int stride = Math.Abs(data.Stride);
                var row = new byte[stride];
                for (int y = 0; y < PixelHeight; y++)
                {
                    IntPtr rowPointer = IntPtr.Add(data.Scan0, data.Stride >= 0 ? y * data.Stride : (PixelHeight - 1 - y) * stride);
                    Marshal.Copy(rowPointer, row, 0, stride);
                    int maskOffset = y * PixelWidth;
                    for (int x = 0; x < PixelWidth; x++)
                    {
                        if (_baseShapeMask[maskOffset + x] == 0)
                            row[x * 4 + 3] = 0;
                    }
                    Marshal.Copy(row, 0, rowPointer, stride);
                }
            }
            finally
            {
                baseTransparent.UnlockBits(data);
            }
            _transparentCache[PieceRotation.Degrees0] = baseTransparent;
        }

        if (rotation == PieceRotation.Degrees0)
            return baseTransparent;

        Bitmap rotated = (Bitmap)baseTransparent.Clone();
        rotated.RotateFlip(rotation switch
        {
            PieceRotation.Degrees90 => RotateFlipType.Rotate90FlipNone,
            PieceRotation.Degrees180 => RotateFlipType.Rotate180FlipNone,
            PieceRotation.Degrees270 => RotateFlipType.Rotate270FlipNone,
            _ => RotateFlipType.RotateNoneFlipNone
        });
        rotated.SetResolution(DpiX, DpiY);
        _transparentCache[rotation] = rotated;
        return rotated;
    }

    public void Dispose()
    {
        if (_disposed)
            return;
        _disposed = true;
        foreach (Bitmap bitmap in _transparentCache.Values.Distinct())
            bitmap.Dispose();
        BaseImage.Dispose();
    }

    private static int Round(double value) =>
        (int)Math.Round(value, MidpointRounding.AwayFromZero);
}

internal enum PaperFormat
{
    A3,
    A4
}

internal sealed class PageSpec
{
    public PaperFormat Paper { get; init; } = PaperFormat.A3;
    public bool Landscape { get; init; }
    public double Dpi { get; init; }
    public double MarginMM { get; init; }
    public double GapMM { get; init; }
    public bool AllowRotation { get; init; }

    public string PaperName => Paper.ToString();
    private double PortraitWidthMM => Paper == PaperFormat.A4 ? 210 : 297;
    private double PortraitHeightMM => Paper == PaperFormat.A4 ? 297 : 420;
    public double WidthMM => Landscape ? PortraitHeightMM : PortraitWidthMM;
    public double HeightMM => Landscape ? PortraitWidthMM : PortraitHeightMM;
    public int PixelWidth => Round(WidthMM / 25.4 * Dpi);
    public int PixelHeight => Round(HeightMM / 25.4 * Dpi);
    public int MarginPixels => Round(MarginMM / 25.4 * Dpi);
    public int GapPixels => Round(GapMM / 25.4 * Dpi);

    private static int Round(double value) =>
        (int)Math.Round(value, MidpointRounding.AwayFromZero);
}

internal sealed record Placement(
    Piece Piece,
    int X,
    int Y,
    int Width,
    int Height,
    PieceRotation Rotation);

internal sealed class LayoutPage
{
    public List<Placement> Placements { get; }

    public LayoutPage(IEnumerable<Placement> placements)
    {
        Placements = placements.ToList();
    }

    public bool MovePlacement(Guid pieceId, int requestedX, int requestedY, PageSpec spec)
    {
        int index = Placements.FindIndex(placement => placement.Piece.Id == pieceId);
        if (index < 0)
            return false;

        Placement placement = Placements[index];
        int minimumX = spec.MarginPixels;
        int minimumY = spec.MarginPixels;
        int maximumX = Math.Max(minimumX, spec.PixelWidth - spec.MarginPixels - placement.Width);
        int maximumY = Math.Max(minimumY, spec.PixelHeight - spec.MarginPixels - placement.Height);
        int x = Math.Clamp(requestedX, minimumX, maximumX);
        int y = Math.Clamp(requestedY, minimumY, maximumY);
        if (x == placement.X && y == placement.Y)
            return false;

        Placements[index] = placement with { X = x, Y = y };
        return true;
    }
}

internal sealed class AppException : Exception
{
    public AppException(string message) : base(message) { }
}
