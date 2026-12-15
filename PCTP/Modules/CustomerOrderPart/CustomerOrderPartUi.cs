using System;

namespace PCTP.Modules.CustomerOrderPart
{
    /// <summary>Phần thuần (không phụ thuộc WinForms / cấu hình) của màn CORQ, để kiểm thử được.</summary>
    public static class CustomerOrderPartUi
    {
        /// <summary>1 / true / yes / on (không phân biệt hoa thường) = bật; thiếu hoặc giá trị khác = tắt.</summary>
        public static bool ParseFlag(string raw)
        {
            if (string.IsNullOrWhiteSpace(raw)) return false;
            string v = raw.Trim();
            return v == "1" || v.Equals("true", StringComparison.OrdinalIgnoreCase)
                || v.Equals("yes", StringComparison.OrdinalIgnoreCase) || v.Equals("on", StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>Nhãn tiếng Việt cho cột FulfilmentStatus của MES.vw_FVN_CustomerOrderPartRequestReconciliation (migration 274).</summary>
        public static string FulfilmentLabel(string code)
        {
            switch ((code ?? string.Empty).Trim().ToUpperInvariant())
            {
                case "NOT_ISSUED": return "Chưa xuất";
                case "IN_TRANSIT": return "Đang chuyển, chờ kho FG nhận";
                case "PARTLY_RECEIVED": return "Kho FG nhận một phần";
                case "AT_FG": return "Đã ở kho FG, chưa giao";
                case "PARTLY_DELIVERED": return "Đã giao một phần";
                case "DELIVERED": return "Đã giao hết";
                case "CANCELLED": return "Đã hủy";
                case "": return string.Empty;
                default: return code;
            }
        }
    }
}
