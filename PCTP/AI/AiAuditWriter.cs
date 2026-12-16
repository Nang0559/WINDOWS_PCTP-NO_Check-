using System;
using System.Diagnostics;
using System.IO;
using System.Text;

namespace PCTP.AI
{
    internal static class AiAuditWriter
    {
        public static void Record(string providerStatus, string outcome)
        {
            try
            {
                string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "PCTP", "Logs");
                Directory.CreateDirectory(folder);
                string file = Path.Combine(folder, "ai-audit.log");
                string user = PCTP.Security.UserSession.Current == null ? "unknown" : PCTP.Security.UserSession.Current.UserName;
                string line = DateTime.UtcNow.ToString("O") + "\t" + Clean(user) + "\t" + Clean(providerStatus) + "\t" + Clean(outcome) + Environment.NewLine;
                File.AppendAllText(file, line, new UTF8Encoding(false));
            }
            catch (Exception ex)
            {
                Trace.TraceWarning("PCTP AI audit metadata could not be written: " + ex.Message);
            }
        }

        private static string Clean(string value)
        {
            return (value ?? string.Empty).Replace("\r", " ").Replace("\n", " ").Replace("\t", " ");
        }
    }
}
