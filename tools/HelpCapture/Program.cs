using System.Drawing;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Windows.Forms;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args.Length < 3)
        {
            Console.Error.WriteLine("Usage: HelpCapture <PCTP.dll> <TopicKey> <Output.png>");
            Environment.ExitCode = 2;
            return;
        }

        Assembly assembly = Assembly.LoadFrom(Path.GetFullPath(args[0]));
        Type serviceType = assembly.GetType("PCTP.Shell.Help.WmsHelpService", true);
        Type formType = assembly.GetType("FormWmsHelp", true);
        object service = Activator.CreateInstance(serviceType, true);
        object topic = serviceType.GetMethod("Get", BindingFlags.Instance | BindingFlags.NonPublic)
            .Invoke(service, new object[] { args[1] });
        ConstructorInfo constructor = formType.GetConstructors(BindingFlags.Instance | BindingFlags.NonPublic).Single();
        var form = (Form)constructor.Invoke(new[] { topic, service });
        form.StartPosition = FormStartPosition.CenterScreen;
        form.WindowState = FormWindowState.Normal;
        form.Width = 1180;
        form.Height = 800;
        form.Shown += (_, _) =>
        {
            var timer = new System.Windows.Forms.Timer { Interval = 5000 };
            timer.Tick += (_, _) =>
            {
                timer.Stop();
                Capture(form.Handle, args[2]);
                form.Close();
            };
            timer.Start();
        };

        Application.Run(form);
    }

    private static void Capture(IntPtr handle, string path)
    {
        if (!GetWindowRect(handle, out Rect rect)) throw new InvalidOperationException("GetWindowRect failed.");
        int width = rect.Right - rect.Left;
        int height = rect.Bottom - rect.Top;
        using var bitmap = new Bitmap(width, height);
        using Graphics graphics = Graphics.FromImage(bitmap);
        IntPtr hdc = graphics.GetHdc();
        bool printed;
        try { printed = PrintWindow(handle, hdc, 2); }
        finally { graphics.ReleaseHdc(hdc); }
        if (!printed) throw new InvalidOperationException("PrintWindow failed; check desktop/RDP state.");
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        bitmap.Save(path, System.Drawing.Imaging.ImageFormat.Png);
        Console.WriteLine($"Captured real Help viewer for {path} ({width}x{height}).");
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr handle, out Rect rect);
    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr handle, IntPtr hdc, uint flags);
}
