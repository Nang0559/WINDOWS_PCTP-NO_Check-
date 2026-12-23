using System.Drawing;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows.Forms;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        if (args.Length > 0 && args[0] == "--capture-help-all")
        {
            if (args.Length != 4)
            {
                Console.Error.WriteLine("Usage: HelpCapture --capture-help-all <PCTP.dll> <assets-dir> <manifest.json>");
                Environment.ExitCode = 2;
                return;
            }
            CaptureAll(args[1], args[2], args[3]);
            return;
        }

        if (args.Length < 3)
        {
            Console.Error.WriteLine("Usage: HelpCapture <PCTP.dll> <TopicKey> <Output.png>");
            Console.Error.WriteLine("       HelpCapture --capture-help-all <PCTP.dll> <assets-dir> <manifest.json>");
            Environment.ExitCode = 2;
            return;
        }
        CaptureOne(args[0], args[1], args[2]);
    }

    private static void CaptureAll(string assemblyPath, string assetsDirectory, string manifestPath)
    {
        string fullAssemblyPath = Path.GetFullPath(assemblyPath);
        string outputDirectory = Path.GetFullPath(assetsDirectory);
        string fullManifestPath = Path.GetFullPath(manifestPath);
        Directory.CreateDirectory(outputDirectory);
        Directory.CreateDirectory(Path.GetDirectoryName(fullManifestPath)!);

        Assembly assembly = Assembly.LoadFrom(fullAssemblyPath);
        Type serviceType = assembly.GetType("PCTP.Shell.Help.WmsHelpService", true)!;
        Type formType = assembly.GetType("FormWmsHelp", true)!;
        object service = Activator.CreateInstance(serviceType, true)!;
        IList<object> topics = ((System.Collections.IEnumerable)serviceType.GetMethod("GetAll", BindingFlags.Instance | BindingFlags.NonPublic)!
            .Invoke(service, null)!).Cast<object>().ToList();
        MethodInfo getTopic = serviceType.GetMethod("Get", BindingFlags.Instance | BindingFlags.NonPublic)!;
        JsonObject manifest = ReadManifest(fullManifestPath);
        var skipped = new JsonArray();
        string helpAssetsDirectory = Path.Combine(Path.GetDirectoryName(fullAssemblyPath)!, "HelpAssets");
        Directory.CreateDirectory(helpAssetsDirectory);

        Console.WriteLine($"Capturing {topics.Count} selectable Help topics without opening business forms or writing to DB.");
        foreach (object listedTopic in topics)
        {
            string key = ReadProperty(listedTopic, "Key");
            string imagePath = Path.Combine(outputDirectory, key + ".png");
            try
            {
                object topic = getTopic.Invoke(service, new object[] { key })!;
                using Form form = CreateHelpForm(formType, topic, service);
                string windowTitle = form.Text;
                form.StartPosition = FormStartPosition.CenterScreen;
                form.WindowState = FormWindowState.Normal;
                form.Width = 1180;
                form.Height = 800;
                Exception captureFailure = null;
                form.Shown += (_, _) =>
                {
                    try
                    {
                        Application.DoEvents();
                        Thread.Sleep(700);
                        Capture(form.Handle, imagePath);
                    }
                    catch (Exception ex) { captureFailure = ex; }
                    finally { form.Close(); }
                };
                Application.Run(form);
                if (captureFailure != null) throw captureFailure;

                string localImage = Path.Combine(helpAssetsDirectory, key + ".png");
                File.Copy(imagePath, localImage, true);
                manifest[key] = new JsonObject
                {
                    ["file"] = key + ".png",
                    ["captureKind"] = "FormWmsHelp topic view",
                    ["windowTitle"] = windowTitle,
                    ["width"] = 1180,
                    ["height"] = 800,
                    ["capturedAt"] = DateTimeOffset.Now.ToString("O")
                };
                Console.WriteLine($"CAPTURED {key} -> {imagePath}");
            }
            catch (Exception ex)
            {
                string reason = ex.GetBaseException().Message;
                skipped.Add(new JsonObject { ["helpKey"] = key, ["reason"] = reason });
                Console.WriteLine($"SKIPPED {key}: {reason}");
            }
        }

        manifest["skipped"] = skipped;
        File.WriteAllText(fullManifestPath, manifest.ToJsonString(new JsonSerializerOptions { WriteIndented = true }));
        Console.WriteLine($"Manifest updated: {fullManifestPath}");
        Console.WriteLine($"Result: {topics.Count - skipped.Count} captured, {skipped.Count} skipped.");
        if (skipped.Count > 0) Environment.ExitCode = 1;
    }

    private static void CaptureOne(string assemblyPath, string topicKey, string outputPath)
    {
        Assembly assembly = Assembly.LoadFrom(Path.GetFullPath(assemblyPath));
        Type serviceType = assembly.GetType("PCTP.Shell.Help.WmsHelpService", true)!;
        Type formType = assembly.GetType("FormWmsHelp", true)!;
        object service = Activator.CreateInstance(serviceType, true)!;
        object topic = serviceType.GetMethod("Get", BindingFlags.Instance | BindingFlags.NonPublic)!
            .Invoke(service, new object[] { topicKey })!;
        using Form form = CreateHelpForm(formType, topic, service);
        form.StartPosition = FormStartPosition.CenterScreen;
        form.Width = 1180;
        form.Height = 800;
        form.Shown += (_, _) =>
        {
            Application.DoEvents();
            Thread.Sleep(700);
            Capture(form.Handle, outputPath);
            form.Close();
        };
        Application.Run(form);
    }

    private static Form CreateHelpForm(Type formType, object topic, object service)
    {
        ConstructorInfo constructor = formType.GetConstructors(BindingFlags.Instance | BindingFlags.NonPublic)
            .Single(item => item.GetParameters().Length == 2);
        return (Form)constructor.Invoke(new[] { topic, service });
    }

    private static JsonObject ReadManifest(string path)
    {
        if (!File.Exists(path)) return new JsonObject();
        return JsonNode.Parse(File.ReadAllText(path)) as JsonObject ?? new JsonObject();
    }

    private static string ReadProperty(object value, string name)
    {
        return Convert.ToString(value.GetType().GetProperty(name)!.GetValue(value)) ?? string.Empty;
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
        if (!printed) throw new InvalidOperationException("PrintWindow failed; desktop/RDP session may block window capture.");
        Directory.CreateDirectory(Path.GetDirectoryName(Path.GetFullPath(path))!);
        bitmap.Save(path, System.Drawing.Imaging.ImageFormat.Png);
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr handle, out Rect rect);
    [DllImport("user32.dll")] private static extern bool PrintWindow(IntPtr handle, IntPtr hdc, uint flags);
}
