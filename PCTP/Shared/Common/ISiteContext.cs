using System;
using System.Configuration;

namespace PCTP.Shared.Common
{
    /// <summary>
    /// SiteCode của máy/nhà máy đang chạy PCTP. FVN_PCTP là DB đa site: mọi truy vấn kho
    /// và mọi lệnh ghi MES ledger phải mang SiteCode này (không được hard-code trong repository).
    /// </summary>
    public interface ISiteContext
    {
        string SiteCode { get; }
    }

    /// <summary>
    /// Nguồn Site DUY NHẤT của phiên đăng nhập, dùng cho dữ liệu RIÊNG của từng nhà máy (kho, slot, chuyền, ledger...).
    /// Không còn hỏi Site khi mở phần mềm: dữ liệu dùng chung giữa các nhà máy không cần Site. Site chỉ được xác định khi
    /// một chức năng thực sự cần dữ liệu riêng của nhà máy, theo thứ tự: (1) tài khoản chỉ có đúng một Site thì tự dùng;
    /// (2) Site người dùng đã chọn ở chức năng trước đó hoặc ở ô chọn Site trong form (ghi vào đây nên mọi nơi thống nhất);
    /// (3) chưa có thì hỏi MỘT lần qua <see cref="Resolver"/> (shell đăng ký hộp thoại chọn Site) rồi nhớ cho cả phiên.
    /// </summary>
    public static class ActiveSiteStore
    {
        private static readonly object Gate = new object();
        private static string _current;
        [ThreadStatic] private static int _quietDepth;

        /// <summary>
        /// Trong phạm vi using này (cùng luồng) KHÔNG bao giờ hiện hộp thoại chọn Site: chưa có Site làm việc thì
        /// <see cref="Resolve"/> trả null và <see cref="AppSettingsSiteContext.SiteCode"/> ném <see cref="SiteNotSelectedException"/>.
        /// Dùng cho việc tự tải ngầm khi mở phần mềm (trang chủ, số liệu tổng quan): người dùng chưa thao tác gì thì không được bị hỏi Site.
        /// </summary>
        public static IDisposable NoPrompt()
        {
            _quietDepth++;
            return new QuietScope();
        }

        private sealed class QuietScope : IDisposable
        {
            private bool _disposed;
            public void Dispose()
            {
                if (_disposed) return;
                _disposed = true;
                if (_quietDepth > 0) _quietDepth--;
            }
        }

        [ThreadStatic] private static System.Collections.Generic.List<SiteScope> _scopes;

        /// <summary>Site của chứng từ đang xử lý (cùng luồng) nếu có <see cref="UseSite"/> đang mở; ngược lại null.</summary>
        public static string ScopedSite
        {
            get
            {
                var scopes = _scopes;
                return scopes == null || scopes.Count == 0 ? null : scopes[scopes.Count - 1].SiteCode;
            }
        }

        /// <summary>
        /// Site THEO CHỨNG TỪ: trong phạm vi using này (cùng luồng) mọi repository và mọi AuthorizationGuard đi qua <see cref="ISiteContext"/>
        /// dùng <paramref name="siteCode"/> thay cho Site làm việc của phiên, nên một tài khoản nhiều Site xử lý chứng từ của Site nào
        /// thì làm việc đúng Site đó mà không phải đổi "chế độ" của cả phần mềm. Quyền kiểm ngay khi vào: tài khoản phải có VIEW
        /// chức năng <paramref name="functionCode"/> và phạm vi SITE cho Site đó (cùng quy tắc HasDataScope, deny thắng); không đủ thì
        /// ném <see cref="UnauthorizedAccessException"/> và không mở phạm vi. Luồng nền phải tự mở lại bằng <see cref="CaptureScope"/>.
        /// </summary>
        public static IDisposable UseSite(string siteCode, string functionCode)
        {
            string site = string.IsNullOrWhiteSpace(siteCode) ? null : siteCode.Trim();
            string function = string.IsNullOrWhiteSpace(functionCode) ? null : functionCode.Trim();
            if (site == null) throw new ArgumentException("Chứng từ chưa có Site.", "siteCode");
            if (function == null) throw new ArgumentException("Thiếu mã chức năng để kiểm quyền Site.", "functionCode");

            var session = PCTP.Security.UserSession.Current;
            if (session == null) throw new UnauthorizedAccessException("Phiên đăng nhập không tồn tại.");
            if (!session.HasPermission(function, "VIEW") || !session.HasDataScope(function, "SITE", site, site))
                throw new UnauthorizedAccessException("Tài khoản không có quyền làm việc với chứng từ của Site " + site +
                    " tại chức năng " + function + ".");

            if (_scopes == null) _scopes = new System.Collections.Generic.List<SiteScope>();
            var scope = new SiteScope(site, function, _scopes);
            _scopes.Add(scope);
            return scope;
        }

        /// <summary>
        /// Ghi lại phạm vi Site theo chứng từ của luồng hiện tại để mở lại ở luồng khác (BackgroundWorker, Task): gọi ở luồng UI,
        /// rồi trong luồng nền <c>using (capture()) { ... }</c>. Không có phạm vi thì trả về phạm vi rỗng. Quyền được kiểm lại khi mở.
        /// </summary>
        public static Func<IDisposable> CaptureScope()
        {
            var scopes = _scopes;
            if (scopes == null || scopes.Count == 0) return () => EmptyScope.Instance;
            SiteScope top = scopes[scopes.Count - 1];
            string site = top.SiteCode, function = top.FunctionCode;
            return () => UseSite(site, function);
        }

        private sealed class EmptyScope : IDisposable
        {
            public static readonly EmptyScope Instance = new EmptyScope();
            public void Dispose() { }
        }

        private sealed class SiteScope : IDisposable
        {
            private readonly System.Collections.Generic.List<SiteScope> _owner;
            private bool _disposed;
            public readonly string SiteCode;
            public readonly string FunctionCode;

            public SiteScope(string siteCode, string functionCode, System.Collections.Generic.List<SiteScope> owner)
            {
                SiteCode = siteCode; FunctionCode = functionCode; _owner = owner;
            }

            public void Dispose()
            {
                if (_disposed) return;
                _disposed = true;
                _owner.Remove(this);
            }
        }

        /// <summary>Phát khi Site làm việc đổi (form đang mở có thể nạp lại dữ liệu riêng của nhà máy).</summary>
        public static event EventHandler Changed;

        /// <summary>
        /// Shell đăng ký: nhận mã chức năng đang cần Site, trả về Site đã chọn (null nếu người dùng hủy hoặc không có Site).
        /// Chỉ được gọi khi chưa có Site làm việc và chức năng cần dữ liệu riêng nhà máy.
        /// </summary>
        public static Func<string, string> Resolver { get; set; }

        public static string Current
        {
            get { lock (Gate) return _current; }
        }

        /// <summary>
        /// Chốt chặn đổi Site (Shell đăng ký): nhận (Site hiện tại, Site đích, nguồn gây đổi) và trả false để TỪ CHỐI đổi.
        /// Chỉ được hỏi khi đang có Site làm việc và đổi sang một Site khác (đặt lần đầu và <see cref="Clear"/> không qua chốt).
        /// Mọi đường đổi Site đều đi qua <see cref="Set(string, object)"/> nên mọi màn hình đang mở được bảo vệ như nhau:
        /// màn nghiệp vụ mở dưới Site cũ không bị ghi nhầm sang Site mới. Chốt chạy ĐỒNG BỘ trên luồng gọi Set.
        /// </summary>
        public static Func<string, string, object, bool> ChangeGuard { get; set; }

        [ThreadStatic] private static int _guardDepth;

        /// <summary>Đặt Site làm việc. Trả về false (Site giữ nguyên) nếu <see cref="ChangeGuard"/> từ chối.</summary>
        public static bool Set(string siteCode) { return Set(siteCode, null); }

        /// <param name="source">Điều khiển/màn hình gây ra việc đổi (ví dụ ô chọn Site); chốt chặn không buộc đóng chính màn hình này.</param>
        public static bool Set(string siteCode, object source)
        {
            string value = string.IsNullOrWhiteSpace(siteCode) ? null : siteCode.Trim();
            string before;
            lock (Gate) before = _current;
            if (string.Equals(before, value, StringComparison.OrdinalIgnoreCase)) return true;

            Func<string, string, object, bool> guard = ChangeGuard;
            if (guard != null && before != null && value != null && _guardDepth == 0)
            {
                _guardDepth++;
                try
                {
                    if (!guard(before, value, source)) return false;
                }
                finally { _guardDepth--; }
            }

            bool changed;
            lock (Gate)
            {
                changed = !string.Equals(_current, value, StringComparison.OrdinalIgnoreCase);
                _current = value;
            }
            if (changed)
            {
                EventHandler handler = Changed;
                if (handler != null) handler(null, EventArgs.Empty);
            }
            return true;
        }

        public static void Clear() { Set(null, null); }

        /// <summary>Site làm việc hiện tại; chưa có thì hỏi một lần qua <see cref="Resolver"/>. Null khi không xác định được.</summary>
        public static string Resolve(string functionCode)
        {
            string scoped = ScopedSite;   // Site của chứng từ đang xử lý thắng Site làm việc của phiên
            if (!string.IsNullOrWhiteSpace(scoped)) return scoped;
            string current = Current;
            if (!string.IsNullOrWhiteSpace(current)) return current;
            if (_quietDepth > 0) return null;
            Func<string, string> resolver = Resolver;
            if (resolver == null) return null;
            string chosen = resolver(functionCode);
            if (!string.IsNullOrWhiteSpace(chosen)) Set(chosen);
            return Current;
        }
    }

    /// <summary>
    /// Site KHÔNG gắn theo máy: nhiều nhà máy dùng chung một máy nên appSettings["PctpSiteCode"] không còn được dùng.
    /// Site do quyền của tài khoản (phạm vi dữ liệu SITE) quyết định. Thứ tự xác định SiteCode:
    /// (2) Site làm việc của phiên (ActiveSiteStore.Resolve: tự dùng khi chỉ có một Site, hoặc hỏi một lần khi cần dữ liệu riêng
    /// nhà máy). Không xác định được thì fail-closed: không đoán Site.
    /// </summary>
    public sealed class AppSettingsSiteContext : ISiteContext
    {
        /// <summary>Khóa cũ (gắn Site theo máy). Không còn hiệu lực; giữ tên để tài liệu/cấu hình cũ không gãy.</summary>
        public const string SettingKey = "PctpSiteCode";
        public static readonly AppSettingsSiteContext Default = new AppSettingsSiteContext();

        public string SiteCode
        {
            get
            {
                string active = ActiveSiteStore.Resolve("SITE_CONTEXT");
                if (!string.IsNullOrWhiteSpace(active))
                {
                    // Chốt chặn cuối: Site làm việc phải còn nằm trong quyền của tài khoản (quyền có thể vừa bị thu hồi sau khi đã chọn Site,
                    // hoặc phiên khác đã đặt Site). Mọi repository kho / giao hàng / MES đi qua ISiteContext này nên không thể dùng Site ngoài quyền.
                    var session = PCTP.Security.UserSession.Current;
                    if (session == null || !session.CanWorkInSite(active))
                        throw new UnauthorizedAccessException(
                            "Tài khoản không có quyền làm việc tại Site " + active + ". Bấm nút \"Site\" ở thanh trạng thái để chọn Site được cấp quyền.");
                    return active;
                }

                throw new SiteNotSelectedException(
                    "Chưa chọn Site làm việc. Bấm nút \"Site\" ở thanh trạng thái để chọn (chỉ các Site tài khoản được cấp quyền).");
            }
        }
    }

    /// <summary>Chưa có Site làm việc (người dùng chưa chọn và tài khoản có nhiều Site). Không phải lỗi hệ thống: UI hiện hướng dẫn chọn Site.</summary>
    public sealed class SiteNotSelectedException : InvalidOperationException
    {
        public SiteNotSelectedException(string message) : base(message) { }
    }

    /// <summary>
    /// Nhớ Site làm việc gần nhất của TỪNG tài khoản PCTP trên máy này (máy dùng chung nhiều tài khoản / nhiều nhà máy nên khóa theo tài khoản,
    /// không theo máy). Chỉ là gợi ý: khi mở phần mềm vẫn phải còn nằm trong danh sách Site tài khoản được cấp quyền thì mới dùng.
    /// Lỗi đọc / ghi file bị nuốt (không được làm hỏng đăng nhập).
    /// </summary>
    public static class SitePreferenceStore
    {
        private static string FilePath
        {
            get
            {
                return System.IO.Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "PCTP", "site-preference.txt");
            }
        }

        public static string Load(string userName)
        {
            if (string.IsNullOrWhiteSpace(userName)) return null;
            try
            {
                if (!System.IO.File.Exists(FilePath)) return null;
                foreach (string line in System.IO.File.ReadAllLines(FilePath))
                {
                    int tab = line.IndexOf('\t');
                    if (tab <= 0) continue;
                    if (string.Equals(line.Substring(0, tab), userName.Trim(), StringComparison.OrdinalIgnoreCase))
                        return line.Substring(tab + 1).Trim();
                }
            }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("SitePreferenceStore.Load: " + ex.Message); }
            return null;
        }

        public static void Save(string userName, string siteCode)
        {
            if (string.IsNullOrWhiteSpace(userName) || string.IsNullOrWhiteSpace(siteCode)) return;
            try
            {
                string path = FilePath;
                System.IO.Directory.CreateDirectory(System.IO.Path.GetDirectoryName(path));
                var lines = new System.Collections.Generic.List<string>();
                if (System.IO.File.Exists(path))
                    foreach (string line in System.IO.File.ReadAllLines(path))
                    {
                        int tab = line.IndexOf('\t');
                        if (tab > 0 && string.Equals(line.Substring(0, tab), userName.Trim(), StringComparison.OrdinalIgnoreCase)) continue;
                        if (tab > 0) lines.Add(line);
                    }
                lines.Add(userName.Trim() + "\t" + siteCode.Trim());
                System.IO.File.WriteAllLines(path, lines);
            }
            catch (Exception ex) { System.Diagnostics.Trace.TraceWarning("SitePreferenceStore.Save: " + ex.Message); }
        }
    }
}
