using System;

namespace PCTP.Shell.Help
{
    internal sealed class WmsHelpTopic
    {
        internal WmsHelpTopic(
            string key,
            string title,
            string purpose,
            string preconditions,
            string steps,
            string confirmation,
            string commonErrors,
            string troubleshooting,
            string mermaid)
        {
            if (string.IsNullOrWhiteSpace(key))
                throw new ArgumentException("key");

            Key = key;
            Title = title ?? string.Empty;
            Purpose = purpose ?? string.Empty;
            Preconditions = preconditions ?? string.Empty;
            Steps = steps ?? string.Empty;
            Confirmation = confirmation ?? string.Empty;
            CommonErrors = commonErrors ?? string.Empty;
            Troubleshooting = troubleshooting ?? string.Empty;
            Mermaid = mermaid ?? string.Empty;
        }

        // Public properties are intentional: WinForms ListBox.DisplayMember
        // resolves properties through reflection and cannot bind to internal-only properties.
        public string Key { get; private set; }
        public string Title { get; private set; }
        public string Group { get { return GetGroup(Key); } }
        public string DisplayTitle { get { return "[" + GetShortGroup(Key) + "] " + Title; } }
        public string ScreenshotFileName { get { return GetScreenshotFileName(Key); } }
        public string Purpose { get; private set; }
        public string Preconditions { get; private set; }
        public string Steps { get; private set; }
        public string Confirmation { get; private set; }
        public string CommonErrors { get; private set; }
        public string Troubleshooting { get; private set; }
        public string Mermaid { get; private set; }

        public override string ToString()
        {
            return DisplayTitle;
        }

        private static string GetScreenshotFileName(string key)
        {
            if (string.Equals(key, "MES.ProductionFlow", StringComparison.OrdinalIgnoreCase)) return "mes-production-flow.png";
            if (string.Equals(key, "MES.Components", StringComparison.OrdinalIgnoreCase)) return "mes-components.png";
            if (string.Equals(key, "MES.CORQ", StringComparison.OrdinalIgnoreCase)) return "mes-corq.png";
            if (string.Equals(key, "MES.Planning", StringComparison.OrdinalIgnoreCase)) return "mes-planning.png";
            if (string.Equals(key, "MES.Execution", StringComparison.OrdinalIgnoreCase)) return "mes-execution.png";
            if (string.Equals(key, "MES.FinishedGoods", StringComparison.OrdinalIgnoreCase)) return "mes-finished-goods.png";
            if (string.Equals(key, "WMS.Components", StringComparison.OrdinalIgnoreCase)) return "wms-components.png";
            if (string.Equals(key, "WMS.Stocktake", StringComparison.OrdinalIgnoreCase)) return "wms-stocktake.png";
            if (string.Equals(key, "WMS.Storage", StringComparison.OrdinalIgnoreCase)) return "wms-storage.png";
            if (string.Equals(key, "GiaoHang.HVN", StringComparison.OrdinalIgnoreCase)) return "delivery-hvn-corq.png";
            if (string.Equals(key, "Dashboard", StringComparison.OrdinalIgnoreCase)) return "wms-dashboard.png";
            return string.Empty;
        }

        private static string GetGroup(string key)
        {
            if (key == null) return "Hỗ trợ";
            if (key.StartsWith("MES.", StringComparison.OrdinalIgnoreCase)) return "MES · Kế hoạch và sản xuất";
            if (key.StartsWith("WMS.", StringComparison.OrdinalIgnoreCase) || key.StartsWith("NhapKho.", StringComparison.OrdinalIgnoreCase)) return "WMS · Kho";
            if (key.StartsWith("GiaoHang.", StringComparison.OrdinalIgnoreCase)) return "Giao hàng";
            if (key.StartsWith("BaoCao.", StringComparison.OrdinalIgnoreCase)) return "Tra cứu và báo cáo";
            if (key.StartsWith("XuLyHangLoi", StringComparison.OrdinalIgnoreCase)) return "Chất lượng";
            if (key.StartsWith("QR.", StringComparison.OrdinalIgnoreCase)) return "Thiết bị và QR";
            return "Tổng quan và hỗ trợ";
        }

        private static string GetShortGroup(string key)
        {
            if (key == null) return "HELP";
            if (key.StartsWith("MES.", StringComparison.OrdinalIgnoreCase)) return "MES";
            if (key.StartsWith("WMS.", StringComparison.OrdinalIgnoreCase) || key.StartsWith("NhapKho.", StringComparison.OrdinalIgnoreCase)) return "WMS";
            if (key.StartsWith("GiaoHang.", StringComparison.OrdinalIgnoreCase)) return "GIAO HÀNG";
            if (key.StartsWith("BaoCao.", StringComparison.OrdinalIgnoreCase)) return "TRA CỨU";
            if (key.StartsWith("XuLyHangLoi", StringComparison.OrdinalIgnoreCase)) return "CHẤT LƯỢNG";
            if (key.StartsWith("QR.", StringComparison.OrdinalIgnoreCase)) return "QR";
            return "CHUNG";
        }

    }
}
