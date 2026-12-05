using DevExpress.LookAndFeel;
using DevExpress.Skins;
using DevExpress.XtraBars;
using PCTP.Security;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;

namespace PCTP
{
    /// <summary>
    /// Chọn theme (skin) DevExpress ngay trong ribbon: Navigation → Giao diện (Theme). Theme nhớ theo TÀI KHOẢN trên máy này
    /// (máy dùng chung nhiều tài khoản), giống cách nhớ Site gần nhất. Lỗi đọc / ghi file bị nuốt, không được làm hỏng việc mở phần mềm.
    /// </summary>
    public partial class Main_APP
    {
        private const string DefaultThemeName = "Caramel";
        private SkinBarSubItem _themeMenu;
        private bool _applyingTheme;

        /// <summary>Đặt theme đã lưu của tài khoản; không có hoặc skin không còn tồn tại thì dùng theme mặc định.</summary>
        private void ApplySavedTheme()
        {
            string wanted = ThemePreferenceStore.Load(UserSession.Current == null ? null : UserSession.Current.UserName);
            string skin = !string.IsNullOrWhiteSpace(wanted) && SkinExists(wanted) ? wanted : DefaultThemeName;
            _applyingTheme = true;
            try { UserLookAndFeel.Default.SetSkinStyle(skin); }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("ApplySavedTheme(" + skin + "): " + ex.Message);
                if (!string.Equals(skin, DefaultThemeName, StringComparison.OrdinalIgnoreCase))
                    UserLookAndFeel.Default.SetSkinStyle(DefaultThemeName);
            }
            finally { _applyingTheme = false; }
        }

        /// <summary>Thêm danh sách theme (SkinBarSubItem tự liệt kê mọi skin đã đăng ký) vào menu Navigation và nhớ lựa chọn.</summary>
        private void InstallThemeMenu()
        {
            try
            {
                if (_themeMenu != null) return;
                _themeMenu = new SkinBarSubItem { Caption = "Giao diện (Theme)", Name = "barSubItemTheme" };
                ribbonControl.Items.Add(_themeMenu);
                barSubItemNavigation.ItemLinks.Add(_themeMenu, true);   // ngăn cách với Nhập Hàng / Xuất Hàng

                EventHandler onStyleChanged = (s, e) =>
                {
                    if (_applyingTheme) return;
                    ThemePreferenceStore.Save(UserSession.Current == null ? null : UserSession.Current.UserName,
                        UserLookAndFeel.Default.ActiveSkinName);
                };
                UserLookAndFeel.Default.StyleChanged += onStyleChanged;
                FormClosed += (s, e) => UserLookAndFeel.Default.StyleChanged -= onStyleChanged;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("InstallThemeMenu: " + ex.GetBaseException().Message);
            }
        }

        private static bool SkinExists(string name)
        {
            return SkinManager.Default.Skins.Cast<SkinContainer>()
                .Any(x => string.Equals(x.SkinName, name, StringComparison.OrdinalIgnoreCase));
        }
    }

    /// <summary>Nhớ theme gần nhất của TỪNG tài khoản PCTP trên máy này (%LocalAppData%\PCTP\theme-preference.txt, mỗi dòng "tài khoản&lt;TAB&gt;skin").</summary>
    public static class ThemePreferenceStore
    {
        private static string FilePath
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PCTP", "theme-preference.txt"); }
        }

        public static string Load(string userName)
        {
            if (string.IsNullOrWhiteSpace(userName)) return null;
            try
            {
                if (!File.Exists(FilePath)) return null;
                foreach (string line in File.ReadAllLines(FilePath))
                {
                    int tab = line.IndexOf('\t');
                    if (tab > 0 && string.Equals(line.Substring(0, tab), userName.Trim(), StringComparison.OrdinalIgnoreCase))
                        return line.Substring(tab + 1).Trim();
                }
            }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("ThemePreferenceStore.Load: " + ex.Message); }
            return null;
        }

        public static void Save(string userName, string skinName)
        {
            if (string.IsNullOrWhiteSpace(userName) || string.IsNullOrWhiteSpace(skinName)) return;
            try
            {
                string path = FilePath;
                Directory.CreateDirectory(Path.GetDirectoryName(path));
                var lines = new List<string>();
                if (File.Exists(path))
                    foreach (string line in File.ReadAllLines(path))
                    {
                        int tab = line.IndexOf('\t');
                        if (tab <= 0) continue;
                        if (string.Equals(line.Substring(0, tab), userName.Trim(), StringComparison.OrdinalIgnoreCase)) continue;
                        lines.Add(line);
                    }
                lines.Add(userName.Trim() + "\t" + skinName.Trim());
                File.WriteAllLines(path, lines);
            }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("ThemePreferenceStore.Save: " + ex.Message); }
        }
    }
}
