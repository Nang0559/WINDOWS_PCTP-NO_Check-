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
    /// Chọn theme (skin) DevExpress ngay trong ribbon: nhóm Module, ngang hàng Navigation → Giao diện (Theme). Theme nhớ theo TÀI KHOẢN trên máy này
    /// (máy dùng chung nhiều tài khoản), giống cách nhớ Site gần nhất. Lỗi đọc / ghi file bị nuốt, không được làm hỏng việc mở phần mềm.
    /// </summary>
    public partial class Main_APP
    {
        private const string DefaultThemeName = "Caramel";
        private BarSubItem _themeMenu;
        private DevExpress.XtraBars.Ribbon.RibbonPageGroup _themeGroup;
        private readonly Dictionary<DevExpress.XtraBars.Ribbon.RibbonPageGroup, string> _groupIconPaths =
            new Dictionary<DevExpress.XtraBars.Ribbon.RibbonPageGroup, string>();
        private readonly List<BarCheckItem> _themeItems = new List<BarCheckItem>();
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

        /// <summary>
        /// Thêm nút "Giao diện (Theme)" vào nhóm Module, NGANG HÀNG nút Navigation. Danh sách skin tự dựng (mỗi skin một ô chọn)
        /// và gọi thẳng <c>UserLookAndFeel.Default.SetSkinStyle</c> khi bấm, không dựa vào SkinBarSubItem tự điền
        /// (loại mục đó không điền / không phản hồi khi lồng trong BarSubItem của ribbon).
        /// </summary>
        private void InstallThemeMenu()
        {
            try
            {
                if (_themeMenu != null) return;
                _themeMenu = new BarSubItem { Caption = "Giao diện (Theme)", Name = "barSubItemTheme" };
                ribbonControl.Items.Add(_themeMenu);
                _themeMenu.RibbonStyle = DevExpress.XtraBars.Ribbon.RibbonItemStyles.Large;
                _themeMenu.Hint = "Chọn giao diện (skin) DevExpress. Lựa chọn được nhớ theo tài khoản; icon và màu thẻ đổi theo giao diện.";

                string active = UserLookAndFeel.Default.ActiveSkinName;
                foreach (string name in SkinManager.Default.Skins.Cast<SkinContainer>()
                             .Select(x => x.SkinName).OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
                {
                    string skinName = name;
                    var item = new BarCheckItem { Caption = skinName, Name = "barCheckTheme_" + skinName.Replace(' ', '_'), GroupIndex = 1 };
                    ribbonControl.Items.Add(item);
                    item.Checked = string.Equals(skinName, active, StringComparison.OrdinalIgnoreCase);
                    item.ItemClick += (s, e) => SelectTheme(skinName);
                    _themeMenu.ItemLinks.Add(item);
                    _themeItems.Add(item);
                }
                // Nhóm "Giao diện" RIÊNG, đứng ngay sau nhóm "Điều hướng": không lồng trong Navigation, không lẫn với nhóm Hệ thống (bên phải).
                _themeGroup = new DevExpress.XtraBars.Ribbon.RibbonPageGroup("Giao diện (Theme)") { Name = "ribbonPageGroupTheme" };
                _themeGroup.ItemLinks.Add(_themeMenu);
                int at = Math.Min(ribbonPage.Groups.IndexOf(ribbonPageGroupNavigation) + 1, ribbonPage.Groups.Count);
                ribbonPage.Groups.Insert(at, _themeGroup);

                EventHandler onStyleChanged = (s, e) =>
                {
                    SyncThemeChecks();
                    RefreshThemedIcons();   // icon menu / ribbon / thẻ trang chủ tô lại theo màu của skin mới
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

        /// <summary>
        /// Ribbon có chữ đi kèm icon: nhóm "Navigation" (Nhập / Xuất hàng), nhóm "Giao diện (Theme)", nhóm "Hệ thống" (máy / QR / database / tài khoản).
        /// Icon là SVG tô theo màu chữ của skin (ShellTheme), nên đổi theme vẫn rõ, không còn nút trống chữ.
        /// </summary>
        private void InstallRibbonIcons()
        {
            try
            {
                ribbonPageGroupNavigation.Text = "Navigation";
                // Hiển thị hành động ngay trên Ribbon, không gom thành một nút xổ xuống "Module" nhỏ.
                ribbonPageGroupNavigation.ItemLinks.Clear();
                ribbonPageGroupNavigation.ItemLinks.Add(NHBarButtonItem);
                ribbonPageGroupNavigation.ItemLinks.Add(XHBarButtonItem);
                NHBarButtonItem.RibbonStyle = DevExpress.XtraBars.Ribbon.RibbonItemStyles.Large;
                XHBarButtonItem.RibbonStyle = DevExpress.XtraBars.Ribbon.RibbonItemStyles.Large;
                SetGroupIcon(ribbonPageGroupNavigation, PCTP.Shell.UI.ShellTheme.Stack);
                SetRibbonIcon(NHBarButtonItem, PCTP.Shell.UI.ShellTheme.Receive);
                SetRibbonIcon(XHBarButtonItem, PCTP.Shell.UI.ShellTheme.Dispatch);
                SetRibbonIcon(btHelp, PCTP.Shell.UI.ShellTheme.Help);

                if (_themeGroup != null) SetGroupIcon(_themeGroup, PCTP.Shell.UI.ShellTheme.Palette);
                SetRibbonIcon(_themeMenu, PCTP.Shell.UI.ShellTheme.Palette);

                foreach (DevExpress.XtraBars.Ribbon.RibbonPageGroup group in ribbonPage.Groups)
                    if (string.Equals(group.Name, "ribbonPageGroupSystemInfo", StringComparison.Ordinal))
                        SetGroupIcon(group, PCTP.Shell.UI.ShellTheme.Monitor);
                if (_systemInfo != null) _systemInfo.ApplyIcons();
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("InstallRibbonIcons: " + ex.GetBaseException().Message);
            }
        }

        private void SetGroupIcon(DevExpress.XtraBars.Ribbon.RibbonPageGroup group, string pathData)
        {
            if (group == null) return;
            _groupIconPaths[group] = pathData;
            group.ImageOptions.SvgImage = PCTP.Shell.UI.ShellTheme.Create(pathData);
        }

        private void SelectTheme(string skinName)
        {
            try { UserLookAndFeel.Default.SetSkinStyle(skinName); }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("SelectTheme(" + skinName + "): " + ex.Message);
                DevExpress.XtraEditors.XtraMessageBox.Show(this, "Không đổi được giao diện \"" + skinName + "\".\r\n\r\n" + ex.Message,
                    "Giao diện (Theme)", System.Windows.Forms.MessageBoxButtons.OK, System.Windows.Forms.MessageBoxIcon.Warning);
            }
            SyncThemeChecks();
        }

        /// <summary>Ô chọn theme luôn khớp skin đang dùng (kể cả khi skin đổi từ nơi khác).</summary>
        private void SyncThemeChecks()
        {
            string active = UserLookAndFeel.Default.ActiveSkinName;
            foreach (BarCheckItem item in _themeItems)
                item.Checked = string.Equals(item.Caption, active, StringComparison.OrdinalIgnoreCase);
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
