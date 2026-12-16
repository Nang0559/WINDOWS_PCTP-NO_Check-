using Newtonsoft.Json.Linq;
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;

namespace PCTP.AI
{
    internal sealed class AiProviderOptions
    {
        public string Name { get; private set; }
        public string Endpoint { get; private set; }
        public string ApiKey { get; private set; }
        public string Model { get; private set; }
        public string ApiVersion { get; private set; }
        public bool RequiresApiKey { get; private set; }

        private AiProviderOptions(string name, string endpoint, string apiKey, string model, string apiVersion, bool requiresApiKey)
        {
            Name = name;
            Endpoint = endpoint;
            ApiKey = apiKey;
            Model = model;
            ApiVersion = apiVersion;
            RequiresApiKey = requiresApiKey;
        }

        public static IReadOnlyList<AiProviderOptions> LoadHybrid()
        {
            var providers = new List<AiProviderOptions>();

            // Local inference is always preferred. The encrypted per-Windows-user
            // configuration takes precedence over the optional environment variables.
            string localEndpoint;
            string localModel;
            AiSettingsStore.LoadOllama(out localEndpoint, out localModel);
            if (string.IsNullOrWhiteSpace(localEndpoint))
                localEndpoint = Environment.GetEnvironmentVariable("PCTP_AI_OLLAMA_ENDPOINT");
            if (string.IsNullOrWhiteSpace(localModel))
                localModel = Environment.GetEnvironmentVariable("PCTP_AI_OLLAMA_MODEL");
            AddValues(providers, "Ollama", localEndpoint, null, localModel, null, false);

            // Cloud fallback is opt-in only. A local failure must never silently
            // transmit prompts outside the workstation.
            bool allowCloudFallback = string.Equals(
                Environment.GetEnvironmentVariable("PCTP_AI_ALLOW_CLOUD_FALLBACK"), "true",
                StringComparison.OrdinalIgnoreCase);
            if (allowCloudFallback)
            {
                AddEnvironment(providers, "AzureOpenAI", "PCTP_AI_AZURE_ENDPOINT", "PCTP_AI_AZURE_API_KEY",
                    "PCTP_AI_AZURE_DEPLOYMENT", "PCTP_AI_AZURE_API_VERSION", true);
                AddEnvironment(providers, "OpenAI", "PCTP_AI_OPENAI_ENDPOINT", "PCTP_AI_OPENAI_API_KEY",
                    "PCTP_AI_OPENAI_MODEL", null, true);
            }

            return providers.AsReadOnly();
        }

        private static void AddEnvironment(List<AiProviderOptions> list, string name, string endpointVariable,
            string keyVariable, string modelVariable, string versionVariable, bool requiresKey)
        {
            string endpoint = Environment.GetEnvironmentVariable(endpointVariable);
            string model = Environment.GetEnvironmentVariable(modelVariable);
            string key = keyVariable == null ? null : Environment.GetEnvironmentVariable(keyVariable);
            string version = versionVariable == null ? null : Environment.GetEnvironmentVariable(versionVariable);
            AddValues(list, name, endpoint, key, model, version, requiresKey);
        }

        private static void AddValues(List<AiProviderOptions> list, string name, string endpoint, string key,
            string model, string version, bool requiresKey)
        {
            if (string.IsNullOrWhiteSpace(endpoint) || string.IsNullOrWhiteSpace(model)) return;
            if (requiresKey && string.IsNullOrWhiteSpace(key)) return;
            if (!Uri.TryCreate(endpoint.Trim(), UriKind.Absolute, out Uri uri)) return;
            if (uri.Scheme != Uri.UriSchemeHttps &&
                !(name == "Ollama" && uri.Scheme == Uri.UriSchemeHttp &&
                  (string.Equals(uri.Host, "localhost", StringComparison.OrdinalIgnoreCase) ||
                   string.Equals(uri.Host, "127.0.0.1", StringComparison.OrdinalIgnoreCase))))
                return;
            list.Add(new AiProviderOptions(name, endpoint.Trim().TrimEnd('/'), key, model.Trim(), version, requiresKey));
        }
    }

    /// <summary>
    /// Stores local AI settings encrypted with Windows DPAPI CurrentUser.
    /// The file is user-scoped and contains no chat prompts or responses.
    /// </summary>
    internal static class AiSettingsStore
    {
        private static readonly string SettingsPath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "PCTP", "AI", "settings.bin");

        public static void LoadOllama(out string endpoint, out string model)
        {
            endpoint = null;
            model = null;
            try
            {
                if (!File.Exists(SettingsPath)) return;
                JObject settings = JObject.Parse(System.Text.Encoding.UTF8.GetString(Unprotect(File.ReadAllBytes(SettingsPath))));
                endpoint = (string)settings["ollama"]?["endpoint"];
                model = (string)settings["ollama"]?["model"];
            }
            catch
            {
                // A corrupt or inaccessible settings file must not prevent PCTP startup.
            }
        }

        public static void SaveOllama(string endpoint, string model)
        {
            if (string.IsNullOrWhiteSpace(endpoint) || string.IsNullOrWhiteSpace(model))
                throw new ArgumentException("Cần nhập địa chỉ Ollama và model.");
            JObject settings = new JObject
            {
                ["ollama"] = new JObject
                {
                    ["endpoint"] = endpoint.Trim().TrimEnd('/'),
                    ["model"] = model.Trim()
                }
            };
            byte[] encrypted = Protect(System.Text.Encoding.UTF8.GetBytes(settings.ToString()));
            string folder = Path.GetDirectoryName(SettingsPath);
            Directory.CreateDirectory(folder);
            string temp = SettingsPath + ".tmp";
            File.WriteAllBytes(temp, encrypted);
            if (File.Exists(SettingsPath)) File.Replace(temp, SettingsPath, null);
            else File.Move(temp, SettingsPath);
        }

        internal static byte[] Protect(byte[] value) { return Transform(value, true); }
        internal static byte[] Unprotect(byte[] value) { return Transform(value, false); }

        private static byte[] Transform(byte[] value, bool protect)
        {
            DATA_BLOB input = new DATA_BLOB();
            DATA_BLOB output = new DATA_BLOB();
            input.cbData = value.Length;
            input.pbData = Marshal.AllocHGlobal(value.Length);
            try
            {
                Marshal.Copy(value, 0, input.pbData, value.Length);
                bool ok = protect
                    ? CryptProtectData(ref input, "PCTP AI settings", IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 0, out output)
                    : CryptUnprotectData(ref input, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, 0, out output);
                if (!ok) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                byte[] result = new byte[output.cbData];
                Marshal.Copy(output.pbData, result, 0, output.cbData);
                return result;
            }
            finally
            {
                if (input.pbData != IntPtr.Zero) Marshal.FreeHGlobal(input.pbData);
                if (output.pbData != IntPtr.Zero) LocalFree(output.pbData);
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct DATA_BLOB { public int cbData; public IntPtr pbData; }

        [DllImport("crypt32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool CryptProtectData(ref DATA_BLOB input, string description, IntPtr entropy,
            IntPtr reserved, IntPtr prompt, int flags, out DATA_BLOB output);

        [DllImport("crypt32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool CryptUnprotectData(ref DATA_BLOB input, IntPtr description, IntPtr entropy,
            IntPtr reserved, IntPtr prompt, int flags, out DATA_BLOB output);

        [DllImport("kernel32.dll")]
        private static extern IntPtr LocalFree(IntPtr memory);
    }
}
