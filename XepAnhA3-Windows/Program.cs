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
        while (true)
        {
            using var loginForm = new LicenseLoginForm(licenseManager);
            if (loginForm.ShowDialog() != DialogResult.OK || loginForm.Session is null)
            {
                return;
            }

            using var mainForm = new MainForm(licenseManager, loginForm.Session);
            mainForm.ShowDialog();
            if (!mainForm.RequiresRelogin)
            {
                return;
            }

            if (mainForm.ShouldClearStoredLicense)
            {
                licenseManager.ClearSession();
            }
        }
    }
}
