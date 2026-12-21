using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using PCTP.Shared;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Quy tắc thuần (không đọc / ghi CSDL) cho TÁCH TEM 2/3 và ghép bù thùng lẻ của linh kiện. Tách/ghép đi qua chứng từ HU chung
    /// (HandlingUnitOperationService); tem ghép FVNG cũ (migration 233) đã gỡ.
    /// </summary>
    public static class ComponentTemSplitCombineRules
    {
        public const int MinSplitParts = 2;
        public const int MaxSplitParts = 10;

        public static string FormatQty(decimal qty)
        {
            return qty.ToString("0.######", CultureInfo.InvariantCulture);
        }

        // ------------------------------------------------------------------ tách tem

        /// <summary>
        /// Chia SL thùng như màn hình Giao hàng: 2 phần = phần 2 luôn là phần còn lại; 3 phần = phần 2 nhập được
        /// (mặc định dồn phần còn lại), phần 3 nhận phần còn lại cuối cùng. Trả null nếu số nhập không hợp lệ.
        /// </summary>
        public static decimal[] SplitQuantities(decimal total, int parts, decimal first, decimal? second)
        {
            if (parts != 2 && parts != 3) throw new ArgumentOutOfRangeException("parts", "Màn hình tách tem hỗ trợ 2 hoặc 3 phần.");
            if (total <= 0M || first < 0M || first > total) return null;
            decimal remainder = total - first;
            if (parts == 2) return new[] { first, remainder };
            decimal s = second ?? remainder;
            if (s < 0M || s > remainder) s = remainder;
            return new[] { first, s, remainder - s };
        }

        /// <summary>Null = hợp lệ; ngược lại là lý do. Tổng các phần phải bằng đúng SL thùng, mỗi phần &gt; 0.</summary>
        public static string ValidateSplit(decimal total, IList<decimal> parts)
        {
            if (total <= 0M) return "Thùng có số lượng 0 hoặc không hợp lệ nên không thể tách.";
            if (parts == null || parts.Count < MinSplitParts || parts.Count > MaxSplitParts)
                return "Tách tem phải chia thành " + MinSplitParts + " đến " + MaxSplitParts + " phần.";
            if (parts.Any(x => x <= 0M)) return "Không tạo tem con có số lượng 0 hoặc âm.";
            if (parts.Sum() != total)
                return "Tổng số lượng các phần (" + FormatQty(parts.Sum()) + ") phải bằng đúng số lượng thùng gốc (" + FormatQty(total) + ").";
            return null;
        }

        /// <summary>
        /// Ghép bù thùng lẻ: lấy HẾT thùng đang chọn, lấy thêm <paramref name="take"/> từ thùng của LOT khác, tổng không vượt
        /// quy cách đóng gói. Null = hợp lệ; ngược lại là lý do.
        /// </summary>
        public static string ValidateTopUp(string baseLot, decimal baseQty, string donorLot, decimal donorQty, decimal take, decimal packQty)
        {
            if (packQty <= 0M) return "Mã hàng chưa khai báo quy cách đóng gói nên không thể ghép.";
            if (baseQty <= 0M || donorQty <= 0M) return "Thùng không còn số lượng để ghép.";
            if (baseQty >= packQty) return "Thùng đang chọn đã đủ quy cách (" + FormatQty(packQty) + ") nên không được ghép.";
            bool sameLot = string.Equals(Normalize(baseLot), Normalize(donorLot), StringComparison.OrdinalIgnoreCase);
            if (sameLot)
            {
                string sameLotProblem = CartonMergeRules.CheckSameLot(Normalize(baseLot), packQty, new[] { baseQty, donorQty });
                if (sameLotProblem != null) return sameLotProblem;
            }
            if (take <= 0M) return "Số lượng lấy từ thùng thứ hai phải lớn hơn 0.";
            if (take > donorQty) return "Số lượng lấy vượt số còn trong thùng thứ hai (" + FormatQty(donorQty) + ").";
            if (baseQty + take > packQty)
                return "Tổng " + FormatQty(baseQty + take) + " vượt quy cách đóng gói " + FormatQty(packQty) + ".";
            return null;
        }

        private static string Normalize(string partNo)
        {
            return (partNo ?? string.Empty).Trim();
        }
    }
}