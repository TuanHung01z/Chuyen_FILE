using System.Runtime.InteropServices;
using ComTypes = System.Runtime.InteropServices.ComTypes;

namespace XepAnhA3.Windows;

internal static class LayoutPrinter
{
    // Official Windows Photo Printing Wizard drop target. This is the screen
    // titled "Print Pictures", not the classic PrintDocument dialog.
    private static readonly Guid PrintPhotosDropTargetClassId =
        new("60FD46DE-F830-4894-A628-6FA81BC0190D");
    private static readonly Guid DropTargetInterfaceId =
        new("00000122-0000-0000-C000-000000000046");

    private const uint InProcessServer = 0x1;
    private const int LeftMouseButton = 0x0001;
    private const int DropEffectCopy = 0x1;

    public static void ShowPhotoPrintingWizard(
        IReadOnlyList<LayoutPage> pages,
        PageSpec spec,
        Action? preparingStarted = null)
    {
        if (pages.Count == 0)
            throw new AppException("Chưa có trang nào để in.");

        preparingStarted?.Invoke();
        string[] pageFiles = CreateTemporaryPageImages(pages, spec);
        LaunchPhotoPrintingWizard(pageFiles);
    }

    private static string[] CreateTemporaryPageImages(
        IReadOnlyList<LayoutPage> pages,
        PageSpec spec)
    {
        string printCache = Path.Combine(Path.GetTempPath(), "XepAnhA3", "PrintJobs");
        Directory.CreateDirectory(printCache);
        DeleteExpiredPrintJobs(printCache);

        string jobDirectory = Path.Combine(
            printCache,
            $"{DateTime.UtcNow:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}");
        Directory.CreateDirectory(jobDirectory);

        try
        {
            var files = new string[pages.Count];
            for (int index = 0; index < pages.Count; index++)
            {
                string path = Path.Combine(
                    jobDirectory,
                    $"Trang-{index + 1:000}-{spec.PaperName}.tif");
                Exporter.WriteTiff([pages[index]], spec, path);
                files[index] = path;
            }
            return files;
        }
        catch
        {
            TryDeleteDirectory(jobDirectory);
            throw;
        }
    }

    private static void LaunchPhotoPrintingWizard(string[] pageFiles)
    {
        var dataObject = new DataObject();
        dataObject.SetData(DataFormats.FileDrop, false, pageFiles);
        var comDataObject = (ComTypes.IDataObject)dataObject;

        IOleDropTarget? dropTarget = null;
        try
        {
            Guid classId = PrintPhotosDropTargetClassId;
            Guid interfaceId = DropTargetInterfaceId;
            int result = CoCreateInstance(
                ref classId,
                IntPtr.Zero,
                InProcessServer,
                ref interfaceId,
                out dropTarget);
            if (result < 0 || dropTarget is null)
            {
                Marshal.ThrowExceptionForHR(result);
                throw new AppException("Windows không thể mở giao diện Print Pictures.");
            }

            var point = new PointLong();
            int effect = DropEffectCopy;
            result = dropTarget.DragEnter(
                comDataObject,
                LeftMouseButton,
                point,
                ref effect);
            if (result < 0)
                Marshal.ThrowExceptionForHR(result);

            effect = DropEffectCopy;
            result = dropTarget.Drop(
                comDataObject,
                LeftMouseButton,
                point,
                ref effect);
            if (result < 0)
                Marshal.ThrowExceptionForHR(result);
        }
        catch (COMException exception)
        {
            throw new AppException(
                "Không thể mở giao diện Print Pictures của Windows. " +
                $"Mã lỗi: 0x{exception.HResult:X8}.");
        }
        finally
        {
            if (dropTarget is not null && Marshal.IsComObject(dropTarget))
                Marshal.FinalReleaseComObject(dropTarget);
        }
    }

    private static void DeleteExpiredPrintJobs(string printCache)
    {
        DateTime cutoff = DateTime.UtcNow.AddDays(-1);
        try
        {
            foreach (string directory in Directory.EnumerateDirectories(printCache))
            {
                try
                {
                    if (Directory.GetCreationTimeUtc(directory) < cutoff)
                        Directory.Delete(directory, recursive: true);
                }
                catch
                {
                    // A wizard or antivirus may still be using this print job.
                }
            }
        }
        catch
        {
            // Cache cleanup must never prevent the current print operation.
        }
    }

    private static void TryDeleteDirectory(string path)
    {
        try
        {
            Directory.Delete(path, recursive: true);
        }
        catch
        {
            // Preserve the original export error.
        }
    }

    [DllImport("ole32.dll")]
    private static extern int CoCreateInstance(
        ref Guid classId,
        IntPtr outer,
        uint context,
        ref Guid interfaceId,
        [MarshalAs(UnmanagedType.Interface)] out IOleDropTarget? instance);

    [ComImport]
    [Guid("00000122-0000-0000-C000-000000000046")]
    [InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IOleDropTarget
    {
        [PreserveSig]
        int DragEnter(
            [MarshalAs(UnmanagedType.Interface)] ComTypes.IDataObject dataObject,
            int keyState,
            PointLong point,
            ref int effect);

        [PreserveSig]
        int DragOver(int keyState, PointLong point, ref int effect);

        [PreserveSig]
        int DragLeave();

        [PreserveSig]
        int Drop(
            [MarshalAs(UnmanagedType.Interface)] ComTypes.IDataObject dataObject,
            int keyState,
            PointLong point,
            ref int effect);
    }

    [StructLayout(LayoutKind.Sequential)]
    private readonly struct PointLong
    {
        public readonly int X;
        public readonly int Y;
    }
}
