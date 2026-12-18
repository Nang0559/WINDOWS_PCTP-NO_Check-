using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Một thùng (tem) trong danh sách FIFO hoặc trong tem ghép: QR + LOT.</summary>
    public sealed class ComponentTemRef
    {
        public string QrPayload = string.Empty;
        public string LotNo = string.Empty;
        public string ContainerCode = string.Empty;
    }

    /// <summary>
    /// Quy tắc thuần (không đọc / ghi CSDL) cho TÁCH TEM 2/3 và GHÉP LOT THỦ CÔNG của linh kiện (migration 233),
    /// tương tự UF_TACHLOT / FormGhepLotThuCong của Giao hàng.
    /// </summary>
    public static class ComponentTemSplitCombineRules
    {
        /// <summary>QR tem ghép LOT linh kiện: FVNG|&lt;ComponentLotCombineId&gt; (cột tính toán SQL).</summary>
        public const string CombineQrPrefix = "FVNG|";
        public const int MinCombineLots = 2;
        public const int MaxCombineLots = 10;
        public const int MinSplitParts = 2;
        public const int MaxSplitParts = 10;
        public const int MaxLotChainLength = 1000;

        public static bool IsCombineQr(string raw)
        {
            string text = (raw ?? string.Empty).Trim();
            if (!text.StartsWith(CombineQrPrefix, StringComparison.OrdinalIgnoreCase) || text.Length > 40) return false;
            string id = text.Substring(CombineQrPrefix.Length);
            long value;
            return id.Length > 0 && long.TryParse(id, NumberStyles.None, CultureInfo.InvariantCulture, out value) && value > 0;
        }

        /// <summary>Chuẩn hóa QR tem ghép về đúng dạng SQL lưu (tiền tố viết hoa).</summary>
        public static string NormalizeCombineQr(string raw)
        {
            if (!IsCombineQr(raw)) throw new FormatException("QR tem ghép LOT linh kiện phải có dạng " + CombineQrPrefix + "<số>.");
            string text = raw.Trim();
            return CombineQrPrefix + text.Substring(CombineQrPrefix.Length);
        }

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

        /// <summary>Tham số @QuantityList của usp_FVN_ComponentHU_SplitMulti: "q1;q2;q3" (q1 = phần thùng gốc giữ lại).</summary>
        public static string BuildSplitQuantityList(IEnumerable<decimal> parts)
        {
            return string.Join(";", parts.Select(FormatQty));
        }

        // ------------------------------------------------------------------ ghép LOT thủ công

        /// <summary>Tham số @LineList của usp_FVN_ComponentLotCombine_Create: "QR=SL;QR=SL" theo đúng thứ tự quét.</summary>
        public static string BuildCombineLineList(IEnumerable<KeyValuePair<string, decimal>> lines)
        {
            var tokens = new List<string>();
            foreach (KeyValuePair<string, decimal> line in lines)
            {
                string qr = (line.Key ?? string.Empty).Trim();
                if (qr.Length == 0 || qr.Length > 120 || qr.IndexOf(';') >= 0 || qr.IndexOf('=') >= 0)
                    throw new FormatException("QR thùng '" + qr + "' không dùng được trong tem ghép (trống, quá 120 ký tự hoặc chứa ';' / '=').");
                if (line.Value <= 0M) throw new FormatException("Số lượng lấy từ thùng " + qr + " phải lớn hơn 0.");
                tokens.Add(qr + "=" + FormatQty(line.Value));
            }
            return string.Join(";", tokens);
        }

        /// <summary>Kiểm tra một tem ghép trước khi lưu. Null = hợp lệ.</summary>
        public static string ValidateCombine(IList<string> partNos, IList<string> lotNos, IList<string> qrs, IList<decimal> qtys)
        {
            return ValidateCombine(partNos, lotNos, qrs, qtys, null, null);
        }

        /// <summary>Cùng LOT chỉ ghép khi các thùng đều lẻ; tổng thùng kết quả không vượt quy cách.</summary>
        public static string ValidateCombine(IList<string> partNos, IList<string> lotNos, IList<string> qrs,
            IList<decimal> qtys, IList<decimal> cartonQtys, decimal? packQty)
        {
            int n = qrs == null ? 0 : qrs.Count;
            if (n < MinCombineLots) return "Phải ghép từ " + MinCombineLots + " thùng trở lên.";
            if (n > MaxCombineLots) return "Tối đa " + MaxCombineLots + " thùng cho một tem ghép.";
            if (partNos == null || lotNos == null || qtys == null || partNos.Count != n || lotNos.Count != n || qtys.Count != n)
                return "Thiếu dữ liệu dòng ghép.";
            if (partNos.Select(Normalize).Distinct(StringComparer.OrdinalIgnoreCase).Count() != 1)
                return "Tất cả thùng phải cùng mã linh kiện.";
            if (!packQty.HasValue || packQty.Value <= 0M)
                return "Mã hàng chưa khai báo quy cách đóng gói nên không thể ghép tem.";
            if (qrs.Select(x => (x ?? string.Empty).Trim()).Distinct(StringComparer.OrdinalIgnoreCase).Count() != n)
                return "Một thùng chỉ được đọc một lần trong tem ghép.";
            if (qtys.Any(x => x <= 0M)) return "Số lượng lấy của mỗi thùng phải lớn hơn 0.";
            if (packQty.HasValue && packQty.Value > 0M && qtys.Sum() > packQty.Value)
                return "Tổng số lượng ghép " + FormatQty(qtys.Sum()) + " vượt quy cách đóng gói " + FormatQty(packQty.Value) + ".";

            var duplicateLots = lotNos.Select((lot, i) => new { Lot = Normalize(lot), Index = i })
                .GroupBy(x => x.Lot, StringComparer.OrdinalIgnoreCase).Where(g => g.Count() > 1).ToList();
            if (duplicateLots.Count > 0)
            {
                if (!packQty.HasValue || packQty.Value <= 0M || cartonQtys == null || cartonQtys.Count != n)
                    return "Muốn ghép cùng LOT phải có quy cách và số lượng từng thùng để xác nhận thùng lẻ.";
                foreach (var group in duplicateLots)
                {
                    string sameLotProblem = CartonMergeRules.CheckSameLot(group.Key, packQty, group.Select(x => cartonQtys[x.Index]));
                    if (sameLotProblem != null) return sameLotProblem;
                    if (group.Sum(x => qtys[x.Index]) > packQty.Value)
                        return "Tổng thùng ghép cùng LOT " + group.Key + " vượt quy cách đóng gói.";
                }
            }
            string chain = ComponentLotAllocationPlanner.BuildLotChain(lotNos.Select((lot, i) => new KeyValuePair<string, decimal>(lot, qtys[i])));
            if (chain.Length > MaxLotChainLength) return "Chuỗi LOT ghép dài " + chain.Length + " ký tự, vượt " + MaxLotChainLength + ". Giảm số thùng.";
            return null;
        }

        /// <summary>
        /// FIFO theo LOT (đúng quy tắc của usp_FVN_ComponentIssue_PostHandlingUnit): đi theo danh sách thùng FIFO còn lại
        /// (bỏ thùng đã nằm trong hàng chờ) cho đến khi gặp đủ các thùng của tem ghép; mọi thùng đứng trước thuộc LOT KHÔNG có
        /// trong tem ghép là vi phạm (LOT cũ hơn bị bỏ qua). Trả thùng vi phạm đầu tiên, hoặc null nếu hợp lệ.
        /// </summary>
        public static ComponentTemRef FindFifoViolation(IList<ComponentTemRef> candidatesInFifoOrder,
            IEnumerable<ComponentTemRef> combineCartons, IEnumerable<string> queuedQrs = null)
        {
            if (candidatesInFifoOrder == null) throw new ArgumentNullException("candidatesInFifoOrder");
            if (combineCartons == null) throw new ArgumentNullException("combineCartons");
            var queued = new HashSet<string>(queuedQrs ?? Enumerable.Empty<string>(), StringComparer.OrdinalIgnoreCase);
            var wanted = new HashSet<string>(combineCartons.Select(x => x.QrPayload), StringComparer.OrdinalIgnoreCase);
            var lots = new HashSet<string>(combineCartons.Select(x => x.LotNo ?? string.Empty), StringComparer.OrdinalIgnoreCase);
            int seen = 0;
            foreach (ComponentTemRef c in candidatesInFifoOrder)
            {
                if (seen >= wanted.Count) break;
                if (c == null || queued.Contains(c.QrPayload)) continue;
                if (wanted.Contains(c.QrPayload)) { seen++; continue; }
                if (!lots.Contains(c.LotNo ?? string.Empty)) return c;
            }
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