namespace XepAnhA3.Windows;

internal static class Program
{
    [STAThread]
    private static void Main()
    {
        Application.SetHighDpiMode(HighDpiMode.PerMonitorV2);
        Application.EnableVisualStyles();
        Application.SetCompatibleTextRenderingDefault(false);

        var licenseManager = new LicenseManager();
        LicenseSession? session = null;
        if (licenseManager.HasStoredLicense)
        {
            try
            {
                session = licenseManager.VerifyCurrentSessionAsync().GetAwaiter().GetResult();
            }
            catch (LicenseException error) when (error.InvalidatesStoredLicense)
            {
                licenseManager.ClearSession();
            }
            catch
            {
                // Nếu chưa thể xác thực key đã lưu, form đăng nhập bên dưới sẽ
                // hiển thị trạng thái cụ thể và cho phép người dùng thử lại.
            }
        }

        while (true)
        {
            if (session is null)
            {
                using var loginForm = new LicenseLoginForm(licenseManager);
                if (loginForm.ShowDialog() != DialogResult.OK || loginForm.Session is null)
                    return;
                session = loginForm.Session;
            }

            using var mainForm = new MainForm(licenseManager, session);
            mainForm.ShowDialog();
            if (!mainForm.RequiresRelogin)
            {
                return;
            }

            if (mainForm.ShouldClearStoredLicense)
            {
                licenseManager.ClearSession();
            }
            session = null;
        }
    }
}
