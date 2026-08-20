using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Globalization;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Text;

namespace XepAnhA3.Windows;

internal static class Exporter
{
    public static void WritePdf(IReadOnlyList<LayoutPage> pages, PageSpec spec, string path)
    {
        if (pages.Count == 0)
            throw new AppException("Chưa có trang nào để xuất.");

        int objectCount = 2 + pages.Count * 3;
        var offsets = new long[objectCount + 1];
        using var output = new FileStream(path, FileMode.Create, FileAccess.Write, FileShare.None);
        WriteAscii(output, "%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");

        WriteObject(output, offsets, 1, "<< /Type /Catalog /Pages 2 0 R >>");
        string kids = string.Join(" ", Enumerable.Range(0, pages.Count).Select(index => $"{3 + index * 3} 0 R"));
        WriteObject(output, offsets, 2, $"<< /Type /Pages /Count {pages.Count} /Kids [{kids}] >>");

        string widthPoints = (spec.WidthMM / 25.4 * 72).ToString("0.####", CultureInfo.InvariantCulture);
        string heightPoints = (spec.HeightMM / 25.4 * 72).ToString("0.####", CultureInfo.InvariantCulture);

        for (int index = 0; index < pages.Count; index++)
        {
            int pageId = 3 + index * 3;
            int contentId = pageId + 1;
            int imageId = pageId + 2;
            string pageBody =
                $"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {widthPoints} {heightPoints}] " +
                $"/Resources << /XObject << /Im0 {imageId} 0 R >> >> /Contents {contentId} 0 R >>";
            WriteObject(output, offsets, pageId, pageBody);

            byte[] content = Encoding.ASCII.GetBytes($"q\n{widthPoints} 0 0 {heightPoints} 0 0 cm\n/Im0 Do\nQ\n");
            WriteStreamObject(output, offsets, contentId, $"<< /Length {content.Length} >>", content);

            using Bitmap rendered = RenderPage(pages[index], spec);
            byte[] compressedRgb = CompressRgb(rendered);
            string imageHeader =
                $"<< /Type /XObject /Subtype /Image /Width {rendered.Width} /Height {rendered.Height} " +
                $"/ColorSpace /DeviceRGB /BitsPerComponent 8 /Interpolate true /Filter /FlateDecode /Length {compressedRgb.Length} >>";
            WriteStreamObject(output, offsets, imageId, imageHeader, compressedRgb);
        }

        long xrefOffset = output.Position;
        WriteAscii(output, $"xref\n0 {objectCount + 1}\n");
        WriteAscii(output, "0000000000 65535 f \n");
        for (int id = 1; id <= objectCount; id++)
            WriteAscii(output, $"{offsets[id]:0000000000} 00000 n \n");
        WriteAscii(output, $"trailer\n<< /Size {objectCount + 1} /Root 1 0 R >>\nstartxref\n{xrefOffset}\n%%EOF\n");
    }

    public static void WriteTiff(IReadOnlyList<LayoutPage> pages, PageSpec spec, string path)
    {
        if (pages.Count == 0)
            throw new AppException("Chưa có trang nào để xuất.");

        ImageCodecInfo codec = ImageCodecInfo.GetImageEncoders()
            .FirstOrDefault(item => item.FormatID == ImageFormat.Tiff.Guid)
            ?? throw new AppException("Windows không có bộ mã hóa TIFF.");

        using Bitmap first = RenderPage(pages[0], spec);
        if (pages.Count == 1)
        {
            using EncoderParameters single = CompressionParameters();
            first.Save(path, codec, single);
            return;
        }

        using (EncoderParameters start = FrameParameters(EncoderValue.MultiFrame))
            first.Save(path, codec, start);

        for (int index = 1; index < pages.Count; index++)
        {
            using Bitmap frame = RenderPage(pages[index], spec);
            using EncoderParameters add = FrameParameters(EncoderValue.FrameDimensionPage);
            first.SaveAdd(frame, add);
        }

        using EncoderParameters finish = new(1);
        finish.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.SaveFlag, (long)EncoderValue.Flush);
        first.SaveAdd(finish);
    }

    public static Bitmap RenderPage(LayoutPage page, PageSpec spec)
    {
        var bitmap = new Bitmap(spec.PixelWidth, spec.PixelHeight, PixelFormat.Format24bppRgb);
        bitmap.SetResolution((float)spec.Dpi, (float)spec.Dpi);
        using Graphics graphics = Graphics.FromImage(bitmap);
        graphics.Clear(Color.White);
        graphics.CompositingMode = CompositingMode.SourceOver;
        graphics.CompositingQuality = CompositingQuality.HighQuality;
        graphics.InterpolationMode = InterpolationMode.HighQualityBicubic;
        graphics.PixelOffsetMode = PixelOffsetMode.HighQuality;
        graphics.SmoothingMode = SmoothingMode.HighQuality;

        foreach (Placement placement in page.Placements)
        {
            Bitmap image = placement.Piece.TransparentImage(placement.Rotation);
            graphics.DrawImage(
                image,
                new Rectangle(placement.X, placement.Y, placement.Width, placement.Height),
                0,
                0,
                image.Width,
                image.Height,
                GraphicsUnit.Pixel);
        }
        return bitmap;
    }

    private static byte[] CompressRgb(Bitmap bitmap)
    {
        Rectangle rect = new(0, 0, bitmap.Width, bitmap.Height);
        BitmapData data = bitmap.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format24bppRgb);
        try
        {
            int stride = Math.Abs(data.Stride);
            var bgr = new byte[stride];
            var rgb = new byte[checked(bitmap.Width * 3)];
            using var compressed = new MemoryStream();
            using (var zlib = new ZLibStream(compressed, CompressionLevel.SmallestSize, leaveOpen: true))
            {
                for (int y = 0; y < bitmap.Height; y++)
                {
                    IntPtr rowPointer = IntPtr.Add(data.Scan0, data.Stride >= 0 ? y * data.Stride : (bitmap.Height - 1 - y) * stride);
                    Marshal.Copy(rowPointer, bgr, 0, stride);
                    for (int x = 0; x < bitmap.Width; x++)
                    {
                        rgb[x * 3] = bgr[x * 3 + 2];
                        rgb[x * 3 + 1] = bgr[x * 3 + 1];
                        rgb[x * 3 + 2] = bgr[x * 3];
                    }
                    zlib.Write(rgb, 0, rgb.Length);
                }
            }
            return compressed.ToArray();
        }
        finally
        {
            bitmap.UnlockBits(data);
        }
    }

    private static EncoderParameters CompressionParameters()
    {
        var parameters = new EncoderParameters(1);
        parameters.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Compression, (long)EncoderValue.CompressionLZW);
        return parameters;
    }

    private static EncoderParameters FrameParameters(EncoderValue saveFlag)
    {
        var parameters = new EncoderParameters(2);
        parameters.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.SaveFlag, (long)saveFlag);
        parameters.Param[1] = new EncoderParameter(System.Drawing.Imaging.Encoder.Compression, (long)EncoderValue.CompressionLZW);
        return parameters;
    }

    private static void WriteObject(Stream stream, long[] offsets, int id, string body)
    {
        offsets[id] = stream.Position;
        WriteAscii(stream, $"{id} 0 obj\n{body}\nendobj\n");
    }

    private static void WriteStreamObject(Stream stream, long[] offsets, int id, string dictionary, byte[] data)
    {
        offsets[id] = stream.Position;
        WriteAscii(stream, $"{id} 0 obj\n{dictionary}\nstream\n");
        stream.Write(data, 0, data.Length);
        WriteAscii(stream, "\nendstream\nendobj\n");
    }

    private static void WriteAscii(Stream stream, string value)
    {
        byte[] bytes = Encoding.Latin1.GetBytes(value);
        stream.Write(bytes, 0, bytes.Length);
    }
}
