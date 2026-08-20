using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace XepAnhA3.Windows;

internal readonly record struct ImageLoadProgress(int Percent, string Stage);

internal static class ImageProcessor
{
    private sealed record Component(int Area, int MinX, int MinY, int MaxX, int MaxY, int Seed)
    {
        public Rectangle Rect => Rectangle.FromLTRB(MinX, MinY, MaxX + 1, MaxY + 1);
    }

    private sealed record DetectedObject(Rectangle Rect, Point Seed);
    private readonly record struct Background(int R, int G, int B);

    public static List<Piece> LoadPieces(
        string path,
        bool splitObjects = true,
        IProgress<ImageLoadProgress>? progress = null)
    {
        int lastPercent = -1;
        string lastStage = string.Empty;
        void Report(int percent, string stage)
        {
            int safePercent = Math.Clamp(percent, 0, 100);
            if (safePercent == lastPercent && string.Equals(stage, lastStage, StringComparison.Ordinal))
                return;
            lastPercent = safePercent;
            lastStage = stage;
            progress?.Report(new ImageLoadProgress(safePercent, stage));
        }

        string fullPath = Path.GetFullPath(path);
        Bitmap source;
        float dpiX;
        float dpiY;

        Report(1, "Đang đọc dữ liệu ảnh…");
        try
        {
            (source, dpiX, dpiY) = LoadBitmap(fullPath);
        }
        catch (Exception exception)
        {
            throw new AppException($"Không thể mở ảnh “{Path.GetFileName(path)}”. {exception.Message}");
        }
        Report(12, "Đã đọc ảnh • đang tìm vật thể…");

        try
        {
            List<DetectedObject> objects;
            Background background;
            if (splitObjects)
            {
                (objects, background) = DetectObjectRectangles(
                    source,
                    Path.GetFileName(path),
                    value => Report(12 + value * 38 / 100, "Đang nhận diện vật thể…"));
            }
            else
            {
                objects = [new DetectedObject(new Rectangle(0, 0, source.Width, source.Height), Point.Empty)];
                background = new Background(255, 255, 255);
                Report(50, "Đang chuẩn bị vật thể…");
            }

            string baseName = Path.GetFileNameWithoutExtension(path);
            var result = new List<Piece>(objects.Count);
            for (int index = 0; index < objects.Count; index++)
            {
                int pieceStart = 50 + index * 48 / Math.Max(1, objects.Count);
                int pieceEnd = 50 + (index + 1) * 48 / Math.Max(1, objects.Count);
                int pieceRange = Math.Max(1, pieceEnd - pieceStart);
                string pieceStage = $"Đang tạo vật thể {index + 1}/{objects.Count}…";
                Report(pieceStart, pieceStage);
                DetectedObject detectedObject = objects[index];
                Rectangle rectangle = detectedObject.Rect;
                Bitmap cropped = source.Clone(rectangle, PixelFormat.Format32bppArgb);
                cropped.SetResolution(dpiX, dpiY);
                try
                {
                    (PixelSpan?[] rows, PixelSpan?[] columns, byte[] mask) = ShapeProfiles(
                        cropped,
                        background,
                        fullRectangle: !splitObjects,
                        targetSeed: splitObjects
                            ? new Point(detectedObject.Seed.X - rectangle.Left, detectedObject.Seed.Y - rectangle.Top)
                            : null,
                        name: Path.GetFileName(path),
                        progress: value => Report(pieceStart + value * pieceRange / 100, pieceStage));
                    string suffix = objects.Count > 1 ? $" – vật thể {index + 1}" : string.Empty;
                    result.Add(new Piece(
                        baseName + suffix,
                        fullPath,
                        cropped,
                        dpiX,
                        dpiY,
                        rows,
                        columns,
                        mask));
                    Report(pieceEnd, pieceStage);
                }
                catch
                {
                    cropped.Dispose();
                    throw;
                }
            }
            Report(100, "Hoàn tất phân tích ảnh");
            return result;
        }
        finally
        {
            source.Dispose();
        }
    }

    private static (List<DetectedObject> Objects, Background Background) DetectObjectRectangles(
        Bitmap image,
        string name,
        Action<int>? progress)
    {
        int lastProgress = -1;
        void Report(int value)
        {
            int safeValue = Math.Clamp(value, 0, 100);
            if (safeValue <= lastProgress)
                return;
            lastProgress = safeValue;
            progress?.Invoke(safeValue);
        }

        int width = image.Width;
        int height = image.Height;
        Report(1);
        byte[] pixels = ReadPixels(image);
        Report(8);
        Background background = EstimateBackground(pixels, width, height);
        var mask = new byte[checked(width * height)];
        const int tolerance = 16;

        for (int y = 0; y < height; y++)
        {
            Report(8 + (y + 1) * 32 / Math.Max(1, height));
            int pixelRow = y * width * 4;
            int maskRow = y * width;
            for (int x = 0; x < width; x++)
            {
                int offset = pixelRow + x * 4;
                int alpha = pixels[offset + 3];
                if (alpha < 8)
                    continue;
                int difference = Math.Max(
                    Math.Abs(pixels[offset + 2] - background.R),
                    Math.Max(
                        Math.Abs(pixels[offset + 1] - background.G),
                        Math.Abs(pixels[offset] - background.B)));
                if (difference > tolerance)
                    mask[maskRow + x] = 1;
            }
        }

        var components = new List<Component>();
        var stack = new List<int>(Math.Min(mask.Length, 1_000_000));
        int visitedForeground = 0;
        for (int start = 0; start < mask.Length; start++)
        {
            if ((start & 0x3FFFF) == 0)
                Report(40 + (int)((long)start * 45 / Math.Max(1, mask.Length)));
            if (mask[start] != 1)
                continue;

            mask[start] = 2;
            stack.Add(start);
            int area = 0;
            int minX = start % width;
            int maxX = minX;
            int minY = start / width;
            int maxY = minY;

            while (stack.Count > 0)
            {
                int last = stack.Count - 1;
                int pixelIndex = stack[last];
                stack.RemoveAt(last);
                area++;
                visitedForeground++;
                if ((visitedForeground & 0x3FFFF) == 0)
                    Report(40 + Math.Min(35, (int)((long)visitedForeground * 35 / Math.Max(1, mask.Length))));
                int x = pixelIndex % width;
                int y = pixelIndex / width;
                minX = Math.Min(minX, x);
                maxX = Math.Max(maxX, x);
                minY = Math.Min(minY, y);
                maxY = Math.Max(maxY, y);

                TryPush(pixelIndex - 1, x > 0);
                TryPush(pixelIndex + 1, x + 1 < width);
                TryPush(pixelIndex - width, y > 0);
                TryPush(pixelIndex + width, y + 1 < height);
            }

            if (area >= 32)
                components.Add(new Component(area, minX, minY, maxX, maxY, start));

            void TryPush(int next, bool valid)
            {
                if (valid && mask[next] == 1)
                {
                    mask[next] = 2;
                    stack.Add(next);
                }
            }
        }
        Report(86);

        if (components.Count == 0)
            throw new AppException($"Không tìm thấy vật thể trên nền của “{name}”.");

        int largestArea = components.Max(component => component.Area);
        int imageFloor = Math.Max(400, width * height / 2_000);
        int relativeFloor = Math.Max(400, largestArea / 350);
        int floor = Math.Max(imageFloor, relativeFloor);
        List<Component> candidates = components.Where(component => component.Area >= floor).ToList();
        List<Component> kept = candidates.Where(component =>
            !candidates.Any(other => other.Area > component.Area && other.Rect.Contains(component.Rect))).ToList();

        if (kept.Count == 0)
            throw new AppException($"Không tìm thấy vật thể trên nền của “{name}”.");

        const int padding = 2;
        List<DetectedObject> objects = kept.Select(component =>
        {
            int minX = Math.Max(0, component.MinX - padding);
            int minY = Math.Max(0, component.MinY - padding);
            int maxX = Math.Min(width - 1, component.MaxX + padding);
            int maxY = Math.Min(height - 1, component.MaxY + padding);
            return new DetectedObject(
                Rectangle.FromLTRB(minX, minY, maxX + 1, maxY + 1),
                new Point(component.Seed % width, component.Seed / width));
        }).ToList();

        objects.Sort((left, right) =>
        {
            if (Math.Abs(left.Rect.Top - right.Rect.Top) > 20)
                return left.Rect.Top.CompareTo(right.Rect.Top);
            return left.Rect.Left.CompareTo(right.Rect.Left);
        });
        Report(100);
        return (objects, background);
    }

    private static (PixelSpan?[] Rows, PixelSpan?[] Columns, byte[] Mask) ShapeProfiles(
        Bitmap image,
        Background background,
        bool fullRectangle,
        Point? targetSeed,
        string name,
        Action<int>? progress)
    {
        int lastProgress = -1;
        void Report(int value)
        {
            int safeValue = Math.Clamp(value, 0, 100);
            if (safeValue <= lastProgress)
                return;
            lastProgress = safeValue;
            progress?.Invoke(safeValue);
        }

        int width = image.Width;
        int height = image.Height;
        int pixelCount = checked(width * height);
        Report(1);
        if (fullRectangle)
        {
            Report(45);
            var profiles = (
                Enumerable.Repeat<PixelSpan?>(new PixelSpan(0, width - 1), height).ToArray(),
                Enumerable.Repeat<PixelSpan?>(new PixelSpan(0, height - 1), width).ToArray(),
                Enumerable.Repeat((byte)1, pixelCount).ToArray());
            Report(100);
            return profiles;
        }

        byte[] pixels = ReadPixels(image);
        Report(6);
        var foreground = new byte[pixelCount];
        const int tolerance = 8;
        for (int y = 0; y < height; y++)
        {
            Report(6 + (y + 1) * 24 / Math.Max(1, height));
            int pixelRow = y * width * 4;
            for (int x = 0; x < width; x++)
            {
                int offset = pixelRow + x * 4;
                if (pixels[offset + 3] < 8)
                    continue;
                int difference = Math.Max(
                    Math.Abs(pixels[offset + 2] - background.R),
                    Math.Max(
                        Math.Abs(pixels[offset + 1] - background.G),
                        Math.Abs(pixels[offset] - background.B)));
                if (difference > tolerance)
                    foreground[y * width + x] = 1;
            }
        }

        if (targetSeed is null ||
            targetSeed.Value.X < 0 || targetSeed.Value.X >= width ||
            targetSeed.Value.Y < 0 || targetSeed.Value.Y >= height)
        {
            throw new AppException($"Không tìm thấy vật thể trên nền của “{name}”.");
        }

        int seedIndex = targetSeed.Value.Y * width + targetSeed.Value.X;
        if (foreground[seedIndex] == 0)
            throw new AppException($"Không tìm thấy vật thể trên nền của “{name}”.");

        var targetMask = new byte[pixelCount];
        var targetStack = new List<int>(Math.Min(pixelCount, 1_000_000)) { seedIndex };
        targetMask[seedIndex] = 1;
        int targetVisited = 0;
        while (targetStack.Count > 0)
        {
            int last = targetStack.Count - 1;
            int index = targetStack[last];
            targetStack.RemoveAt(last);
            targetVisited++;
            if ((targetVisited & 0x1FFFF) == 0)
                Report(30 + Math.Min(24, (int)((long)targetVisited * 24 / Math.Max(1, pixelCount))));
            int x = index % width;
            int y = index / width;

            TryAddTarget(index - 1, x > 0);
            TryAddTarget(index + 1, x + 1 < width);
            TryAddTarget(index - width, y > 0);
            TryAddTarget(index + width, y + 1 < height);
        }

        void TryAddTarget(int index, bool valid)
        {
            if (valid && foreground[index] != 0 && targetMask[index] == 0)
            {
                targetMask[index] = 1;
                targetStack.Add(index);
            }
        }
        Report(55);

        var outside = new byte[pixelCount];
        var queue = new List<int>(Math.Min(pixelCount, Math.Max(4_096, width * 2 + height * 2)));

        void Enqueue(int index)
        {
            if (targetMask[index] == 0 && outside[index] == 0)
            {
                outside[index] = 1;
                queue.Add(index);
            }
        }

        for (int x = 0; x < width; x++)
        {
            Enqueue(x);
            Enqueue((height - 1) * width + x);
        }
        for (int y = 0; y < height; y++)
        {
            Enqueue(y * width);
            Enqueue(y * width + width - 1);
        }

        for (int cursor = 0; cursor < queue.Count; cursor++)
        {
            if ((cursor & 0x1FFFF) == 0)
                Report(55 + Math.Min(24, (int)((long)cursor * 24 / Math.Max(1, pixelCount))));
            int index = queue[cursor];
            int x = index % width;
            int y = index / width;
            if (x > 0) Enqueue(index - 1);
            if (x + 1 < width) Enqueue(index + 1);
            if (y > 0) Enqueue(index - width);
            if (y + 1 < height) Enqueue(index + width);
        }
        Report(80);

        var shapeMask = new byte[pixelCount];
        var rows = new PixelSpan?[height];
        var columns = new PixelSpan?[width];
        bool found = false;

        for (int y = 0; y < height; y++)
        {
            Report(80 + (y + 1) * 19 / Math.Max(1, height));
            for (int x = 0; x < width; x++)
            {
                if (outside[y * width + x] != 0)
                    continue;
                found = true;
                shapeMask[y * width + x] = 1;
                PixelSpan? rowSpan = rows[y];
                rows[y] = rowSpan is null
                    ? new PixelSpan(x, x)
                    : new PixelSpan(Math.Min(rowSpan.Value.Min, x), Math.Max(rowSpan.Value.Max, x));
                PixelSpan? columnSpan = columns[x];
                columns[x] = columnSpan is null
                    ? new PixelSpan(y, y)
                    : new PixelSpan(Math.Min(columnSpan.Value.Min, y), Math.Max(columnSpan.Value.Max, y));
            }
        }

        if (!found)
            throw new AppException($"Không tìm thấy vật thể trên nền của “{name}”.");
        Report(100);
        return (rows, columns, shapeMask);
    }

    private static Background EstimateBackground(byte[] pixels, int width, int height)
    {
        int sample = Math.Max(1, Math.Min(24, Math.Min(width, height) / 8));
        long red = 0;
        long green = 0;
        long blue = 0;
        int count = 0;
        var origins = new (int X, int Y)[]
        {
            (0, 0),
            (Math.Max(0, width - sample), 0),
            (0, Math.Max(0, height - sample)),
            (Math.Max(0, width - sample), Math.Max(0, height - sample))
        };

        foreach ((int originX, int originY) in origins)
        {
            for (int y = originY; y < Math.Min(height, originY + sample); y++)
            {
                for (int x = originX; x < Math.Min(width, originX + sample); x++)
                {
                    int offset = (y * width + x) * 4;
                    blue += pixels[offset];
                    green += pixels[offset + 1];
                    red += pixels[offset + 2];
                    count++;
                }
            }
        }
        return new Background((int)(red / Math.Max(1, count)), (int)(green / Math.Max(1, count)), (int)(blue / Math.Max(1, count)));
    }

    private static Bitmap CopyToArgb(Image source, float dpiX, float dpiY)
    {
        var bitmap = new Bitmap(source.Width, source.Height, PixelFormat.Format32bppArgb);
        bitmap.SetResolution(dpiX, dpiY);
        using Graphics graphics = Graphics.FromImage(bitmap);
        graphics.CompositingMode = System.Drawing.Drawing2D.CompositingMode.SourceCopy;
        graphics.DrawImage(source, new Rectangle(0, 0, bitmap.Width, bitmap.Height), 0, 0, source.Width, source.Height, GraphicsUnit.Pixel);
        return bitmap;
    }

    private static (Bitmap Bitmap, float DpiX, float DpiY) LoadBitmap(string path)
    {
        Exception? drawingError = null;
        try
        {
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using Image loaded = Image.FromStream(stream, useEmbeddedColorManagement: true, validateImageData: true);
            float dpiX = SafeDpi(loaded.HorizontalResolution, 300);
            float dpiY = SafeDpi(loaded.VerticalResolution, dpiX);
            return (CopyToArgb(loaded, dpiX, dpiY), dpiX, dpiY);
        }
        catch (Exception exception)
        {
            drawingError = exception;
        }

        try
        {
            var decoder = System.Windows.Media.Imaging.BitmapDecoder.Create(
                new Uri(path, UriKind.Absolute),
                System.Windows.Media.Imaging.BitmapCreateOptions.PreservePixelFormat,
                System.Windows.Media.Imaging.BitmapCacheOption.OnLoad);
            System.Windows.Media.Imaging.BitmapSource frame = decoder.Frames[0];
            var converted = new System.Windows.Media.Imaging.FormatConvertedBitmap(
                frame,
                System.Windows.Media.PixelFormats.Bgra32,
                null,
                0);
            int width = converted.PixelWidth;
            int height = converted.PixelHeight;
            int stride = checked(width * 4);
            var pixels = new byte[checked(stride * height)];
            converted.CopyPixels(pixels, stride, 0);

            float dpiX = SafeDpi((float)frame.DpiX, 300);
            float dpiY = SafeDpi((float)frame.DpiY, dpiX);
            var bitmap = new Bitmap(width, height, PixelFormat.Format32bppArgb);
            bitmap.SetResolution(dpiX, dpiY);
            Rectangle rect = new(0, 0, width, height);
            BitmapData data = bitmap.LockBits(rect, ImageLockMode.WriteOnly, PixelFormat.Format32bppArgb);
            try
            {
                for (int y = 0; y < height; y++)
                {
                    IntPtr destination = IntPtr.Add(data.Scan0, data.Stride >= 0 ? y * data.Stride : (height - 1 - y) * -data.Stride);
                    Marshal.Copy(pixels, y * stride, destination, stride);
                }
            }
            finally
            {
                bitmap.UnlockBits(data);
            }
            return (bitmap, dpiX, dpiY);
        }
        catch (Exception wicError)
        {
            throw new InvalidOperationException($"Bộ đọc ảnh Windows báo lỗi: {wicError.Message}", drawingError);
        }
    }

    private static byte[] ReadPixels(Bitmap bitmap)
    {
        Rectangle rect = new(0, 0, bitmap.Width, bitmap.Height);
        BitmapData data = bitmap.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        try
        {
            int rowBytes = checked(bitmap.Width * 4);
            var pixels = new byte[checked(rowBytes * bitmap.Height)];
            for (int y = 0; y < bitmap.Height; y++)
            {
                IntPtr source = IntPtr.Add(data.Scan0, data.Stride >= 0 ? y * data.Stride : (bitmap.Height - 1 - y) * -data.Stride);
                Marshal.Copy(source, pixels, y * rowBytes, rowBytes);
            }
            return pixels;
        }
        finally
        {
            bitmap.UnlockBits(data);
        }
    }

    private static float SafeDpi(float value, float fallback) =>
        float.IsFinite(value) && value > 1 ? value : fallback;
}
