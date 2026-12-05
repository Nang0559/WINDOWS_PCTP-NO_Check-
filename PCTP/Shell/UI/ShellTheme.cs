using DevExpress.LookAndFeel;
using DevExpress.Utils.Svg;
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.IO;
using System.Text;

namespace PCTP.Shell.UI
{
    /// <summary>
    /// Icon + màu của Shell theo SKIN DevExpress đang chọn.
    /// Icon là SVG vẽ bằng nét (stroke) với màu lấy từ chữ của skin hiện tại, nên đổi theme là icon đổi màu theo
    /// (Main_APP gọi lại <see cref="Create"/> mỗi khi <c>UserLookAndFeel.Default.StyleChanged</c>). Không còn màu cố định
    /// (màu cố định thì mất tương phản trên skin tối hoặc quá nhạt trên skin sáng).
    /// </summary>
    internal static class ShellTheme
    {
        // ── Thư viện icon (24x24, nét 1.7) ───────────────────────────────────────────────
        internal const string Home = "M3 11 12 4l9 7 M5 10v10h14V10 M10 20v-6h4v6";
        internal const string Folder = "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V7Z";
        internal const string Document = "M7 3h8l4 4v14H7z M15 3v5h4 M10 12h6 M10 16h6";
        internal const string Receive = "M4 13v6h16v-6 M12 3v10 M8 9l4 4 4-4";
        internal const string Dispatch = "M4 13v6h16v-6 M12 13V3 M8 7l4-4 4 4";
        internal const string Truck = "M3 7h11v10H3z M14 10h4l3 3v4h-7z M7 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z M18 20a2 2 0 1 0 0-4 2 2 0 0 0 0 4Z";
        internal const string Stack = "M12 3 3 7.5 12 12l9-4.5L12 3Z M3 12l9 4.5 9-4.5 M3 16.5 12 21l9-4.5";
        internal const string Box = "M3 7.5 12 3l9 4.5v9L12 21l-9-4.5v-9Z M3 7.5l9 4.5 9-4.5 M12 12v9";
        internal const string Warehouse = "M3 21V8l9-5 9 5v13 M3 8h18 M8 21v-7h8v7";
        internal const string Factory = "M3 21V10l6 3V10l6 3V6h6v15H3Z M7 17h2 M12 17h2 M17 17h2";
        internal const string Chart = "M4 20V10 M10 20V4 M16 20v-7 M22 20H2";
        internal const string Search = "M10 3a7 7 0 1 0 0 14 7 7 0 0 0 0-14Z M15 15l6 6";
        internal const string Gear = "M12 8a4 4 0 1 0 0 8 4 4 0 0 0 0-8Z M12 2v3 M12 19v3 M2 12h3 M19 12h3 M5 5l2 2 M17 17l2 2 M19 5l-2 2 M7 17l-2 2";
        internal const string ShieldCheck = "M12 3 20 6v5c0 5-3.4 8.2-8 10-4.6-1.8-8-5-8-10V6l8-3Z M8.5 12l2.2 2.2 4.8-5";
        internal const string Warning = "M12 3 21 19H3L12 3Z M12 9v4 M12 16.5h.01";
        internal const string Tag = "M4 4h7l9 9-7 7-9-9V4Z M8 8h.01";
        internal const string Tree = "M4 4h6v4H4z M14 10h6v4h-6z M14 16h6v4h-6z M7 8v10h7 M7 12h7";
        internal const string Calendar = "M4 6h16v14H4z M4 10h16 M8 3v4 M16 3v4";
        internal const string Dashboard = "M4 4h7v7H4z M13 4h7v4h-7z M13 10h7v10h-7z M4 13h7v7H4z";
        internal const string Flow = "M4 6h6v4H4z M14 6h6v4h-6z M9 14h6v4H9z M10 8h4 M12 10v4";
        internal const string Swap = "M4 8h13 M14 4l4 4-4 4 M20 16H7 M10 12l-4 4 4 4";
        internal const string Split = "M12 3v6 M12 9 6 15 M12 9l6 6 M6 15v6 M18 15v6";
        internal const string Qr = "M4 4h6v6H4z M14 4h6v6h-6z M4 14h6v6H4z M14 14h2v2h-2z M18 14h2 M14 18h2v2 M18 18h2v2";
        internal const string User = "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8Z M4 21a8 8 0 0 1 16 0";
        internal const string Link = "M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1 M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1";
        internal const string Clipboard = "M9 4h6v3H9z M7 5H5v16h14V5h-2 M9 14l2 2 4-4";
        internal const string Cart = "M3 4h2l2 12h11l2-8H6 M9 20h.01 M17 20h.01";
        internal const string Trace = "M3 12h4l3-7 4 14 3-7h4";
        internal const string Image = "M4 5h16v14H4z M4 16l5-5 4 4 3-3 4 4 M9 9h.01";
        internal const string Refresh = "M20 11a8 8 0 1 0-2.3 5.7 M20 4v7h-7";
        internal const string Palette = "M12 3a9 9 0 1 0 0 18c1.5 0 2-1 1.5-2-.6-1.2.2-2.5 1.5-2.5H17a4 4 0 0 0 4-4c0-5-4-9.5-9-9.5Z M7.5 11h.01 M10 7.5h.01 M14.5 7.5h.01";
        internal const string Monitor = "M3 5h18v11H3z M8 20h8 M12 16v4";
        internal const string Database = "M4 6c0-1.7 3.6-3 8-3s8 1.3 8 3-3.6 3-8 3-8-1.3-8-3Z M4 6v6c0 1.7 3.6 3 8 3s8-1.3 8-3V6 M4 12v6c0 1.7 3.6 3 8 3s8-1.3 8-3v-6";
        internal const string Help = "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Z M9.5 9.5a2.5 2.5 0 1 1 3.5 2.3c-.7.4-1 .9-1 1.7 M12 17h.01";
        internal const string Globe = "M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18Z M3 12h18 M12 3c3 3 3 15 0 18 M12 3c-3 3-3 15 0 18";

        private static readonly Dictionary<string, SvgImage> Cache = new Dictionary<string, SvgImage>(StringComparer.Ordinal);

        // ── Màu theo skin ──────────────────────────────────────────────────────────────────
        /// <summary>Màu chữ thường của skin hiện tại (icon, số liệu).</summary>
        internal static Color Foreground()
        {
            try { return DXSkinColors.ForeColors.ControlText; }
            catch (Exception) { return SystemColors.ControlText; }
        }

        /// <summary>Màu chữ phụ (mô tả, dòng ghi chú) của skin hiện tại.</summary>
        internal static Color Muted()
        {
            try { return DXSkinColors.ForeColors.DisabledText; }
            catch (Exception) { return SystemColors.GrayText; }
        }

        /// <summary>Nền ô / thẻ (nền "Window" của skin).</summary>
        internal static Color Surface()
        {
            try { return DevExpress.Skins.CommonSkins.GetSkin(UserLookAndFeel.Default).GetSystemColor(SystemColors.Window); }
            catch (Exception) { return SystemColors.Window; }
        }

        /// <summary>Nền khung chứa (nền "Control" của skin), khác nhẹ với <see cref="Surface"/> để thẻ nổi lên.</summary>
        internal static Color Canvas()
        {
            try { return DevExpress.Skins.CommonSkins.GetSkin(UserLookAndFeel.Default).GetSystemColor(SystemColors.Control); }
            catch (Exception) { return SystemColors.Control; }
        }

        /// <summary>Màu khi rê chuột: pha một chút chữ vào nền thẻ, đúng cho cả skin sáng lẫn tối.</summary>
        internal static Color Hover()
        {
            return Blend(Surface(), Foreground(), 0.08);
        }

        internal static Color Blend(Color baseColor, Color overlay, double amount)
        {
            if (amount < 0) amount = 0;
            if (amount > 1) amount = 1;
            return Color.FromArgb(
                (int)Math.Round(baseColor.R + (overlay.R - baseColor.R) * amount),
                (int)Math.Round(baseColor.G + (overlay.G - baseColor.G) * amount),
                (int)Math.Round(baseColor.B + (overlay.B - baseColor.B) * amount));
        }

        // ── SVG ────────────────────────────────────────────────────────────────────────────
        /// <summary>Icon theo màu chữ của skin hiện tại.</summary>
        internal static SvgImage Create(string pathData)
        {
            return Create(pathData, Foreground());
        }

        internal static SvgImage Create(string pathData, Color color)
        {
            string key = pathData + "|" + ToHex(color);
            SvgImage image;
            lock (Cache)
            {
                if (Cache.TryGetValue(key, out image)) return image;
                string svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"24\" height=\"24\" viewBox=\"0 0 24 24\">" +
                             "<path d=\"" + pathData + "\" fill=\"none\" stroke=\"" + ToHex(color) +
                             "\" stroke-width=\"1.7\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/></svg>";
                using (var stream = new MemoryStream(Encoding.UTF8.GetBytes(svg)))
                    image = SvgImage.FromStream(stream);
                Cache[key] = image;
                return image;
            }
        }

        private static string ToHex(Color c)
        {
            return "#" + c.R.ToString("X2", CultureInfo.InvariantCulture)
                       + c.G.ToString("X2", CultureInfo.InvariantCulture)
                       + c.B.ToString("X2", CultureInfo.InvariantCulture);
        }

        // ── Chọn icon cho mục menu chưa được gán icon riêng ────────────────────────────────
        /// <summary>
        /// Icon mặc định theo nội dung tên mục menu (các mục tạo bằng CreateMenuItem không có icon riêng).
        /// Luôn trả về một icon: một menu chỗ có icon chỗ không là lỗi giao diện.
        /// </summary>
        internal static string ForMenuText(string name, string text, bool isGroup)
        {
            string t = ((text ?? string.Empty) + " " + (name ?? string.Empty)).ToLowerInvariant();

            if (t.Contains("sơ đồ chức năng") || t.StartsWith("menuflow_", StringComparison.Ordinal)) return Flow;
            if (t.Contains("control tower") || t.Contains("dòng chảy")) return Dashboard;
            if (t.Contains("điều hành")) return Dashboard;
            if (t.Contains("timeline") || t.Contains("truy xuất") || t.Contains("truy vết")) return Trace;
            if (t.Contains("báo cáo") || t.Contains("thống kê") || t.Contains("lịch sử")) return Chart;
            if (t.Contains("tra cứu") || t.Contains("tìm")) return Search;
            if (t.Contains("điều chuyển")) return Swap;
            if (t.Contains("tách") || t.Contains("ghép")) return Split;
            if (t.Contains("hàng lỗi") || t.Contains("rework") || t.Contains("bất thường")) return Warning;
            if (t.Contains("qc") || t.Contains("xác nhận") || t.Contains("duyệt")) return ShieldCheck;
            if (t.Contains("đặt hàng")) return Cart;
            if (t.Contains("quy cách") || t.Contains("đóng gói") || t.Contains("bom") || t.Contains("cấu trúc sản phẩm")) return Box;
            if (t.Contains("kiểm kê")) return Clipboard;
            if (t.Contains("quản lý linh kiện") || t.Contains("tồn kho")) return Stack;
            if (t.Contains("in tem") || t.Contains("nhãn") || t.Contains("label")) return Tag;
            if (t.Contains("máy đọc")) return Qr;
            if (t.Contains("kế hoạch") || t.Contains("giờ") || t.Contains("ca ")) return Calendar;
            if (t.Contains("nhập")) return Receive;
            if (t.Contains("xuất") || t.Contains("yêu cầu")) return Dispatch;
            if (t.Contains("giao")) return Truck;
            if (t.Contains("bản đồ kho") || t.Contains("slot") || t.Contains("rack") || t.Contains("kho")) return Warehouse;
            if (t.Contains("tồn")) return Stack;
            if (t.Contains("qr")) return Qr;
            if (t.Contains("phân quyền") || t.Contains("tài khoản") || t.Contains("người dùng") || t.Contains("security")) return User;
            if (t.Contains("ifs") || t.Contains("map") || t.Contains("site") || t.Contains("khách hàng")) return Link;
            if (t.Contains("hình ảnh") || t.Contains("image")) return Image;
            if (t.Contains("cấu hình") || t.Contains("thiết lập") || t.Contains("quản trị")) return Gear;
            return isGroup ? Folder : Document;
        }
    }
}
