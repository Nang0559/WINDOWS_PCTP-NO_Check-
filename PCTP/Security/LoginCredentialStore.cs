using System;
using System.IO;
using System.Security.Cryptography;
using System.Text;

namespace PCTP.Security
{
    /// <summary>
    /// "Ghi nhớ đăng nhập": lưu tên đăng nhập và mật khẩu đã mã hoá bằng Windows DPAPI (phạm vi CurrentUser) trong
    /// %LocalAppData%\PCTP\login-remember.dat. File chỉ giải mã được bởi đúng tài khoản Windows trên đúng máy đó.
    /// Mọi lỗi đọc / ghi đều bị nuốt: không bao giờ được làm hỏng việc đăng nhập.
    /// </summary>
    public static class LoginCredentialStore
    {
        private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("PCTP.MES.Login.v1");

        private static string FilePath
        {
            get
            {
                return Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PCTP", "login-remember.dat");
            }
        }

        public static bool TryLoad(out string userName, out string password)
        {
            userName = null;
            password = null;
            try
            {
                if (!File.Exists(FilePath)) return false;
                string[] lines = File.ReadAllLines(FilePath, Encoding.UTF8);
                if (lines.Length == 0 || string.IsNullOrWhiteSpace(lines[0])) return false;
                userName = lines[0].Trim();
                if (lines.Length > 1 && !string.IsNullOrWhiteSpace(lines[1]))
                {
                    byte[] plain = ProtectedData.Unprotect(
                        Convert.FromBase64String(lines[1].Trim()), Entropy, DataProtectionScope.CurrentUser);
                    password = Encoding.UTF8.GetString(plain);
                }
                return true;
            }
            catch
            {
                // File hỏng hoặc không giải mã được (đổi tài khoản Windows): coi như chưa lưu.
                password = null;
                return userName != null;
            }
        }

        public static void Save(string userName, string password)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(userName)) { Clear(); return; }
                string dir = Path.GetDirectoryName(FilePath);
                if (!Directory.Exists(dir)) Directory.CreateDirectory(dir);
                string protectedPassword = string.IsNullOrEmpty(password)
                    ? string.Empty
                    : Convert.ToBase64String(ProtectedData.Protect(
                        Encoding.UTF8.GetBytes(password), Entropy, DataProtectionScope.CurrentUser));
                File.WriteAllLines(FilePath, new[] { userName.Trim(), protectedPassword }, Encoding.UTF8);
            }
            catch { /* không chặn đăng nhập */ }
        }

        public static void Clear()
        {
            try { if (File.Exists(FilePath)) File.Delete(FilePath); }
            catch { /* không chặn đăng nhập */ }
        }
    }
}
