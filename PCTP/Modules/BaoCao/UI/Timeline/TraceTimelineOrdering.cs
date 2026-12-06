using System;
using System.Collections.Generic;

namespace PCTP.Modules.BaoCao.UI
{
    /// <summary>
    /// Quy tắc thuần (không phụ thuộc DB/UI) cho thứ tự thời gian và gộp số lượng của timeline truy vết.
    /// Tách riêng để kiểm thử được mà không cần dựng cả LotTraceTimelineBuilder.
    /// </summary>
    public static class TraceTimelineOrdering
    {
        /// <summary>
        /// Khóa sắp xếp của node linh kiện.
        /// - Có thời điểm tiêu hao thật: dùng đúng thời điểm đó, để thứ tự khớp với thời gian hiển thị.
        /// - Tiêu hao CÙNG NGÀY với ngày sản xuất: ngày sản xuất (NGAYSX) chỉ có phần ngày (00:00) nên giờ tiêu hao luôn
        ///   lớn hơn; gộp về đúng mốc sản xuất (node linh kiện có SortOrder nhỏ hơn node Sản xuất nên đứng trước,
        ///   các linh kiện cùng ngày giữ thứ tự cây BOM). Linh kiện phải đứng trước thành phẩm làm từ nó.
        /// - Không có thời điểm tiêu hao: dùng mốc sản xuất (MinValue nếu LOT chưa có bản ghi sản xuất).
        /// </summary>
        public static DateTime ComponentSortTime(DateTime? consumedAt, DateTime productionTime)
        {
            if (!consumedAt.HasValue) return productionTime;
            if (productionTime == DateTime.MinValue) return consumedAt.Value;
            return consumedAt.Value.Date == productionTime.Date ? productionTime : consumedAt.Value;
        }

        public const string MoveReceipt = "RECEIPT";
        public const string MoveIssueToProduction = "ISSUE_TO_PRODUCTION";
        public const string MoveReturn = "RETURN";
        public const string MoveWarehouseIssue = "WAREHOUSE_ISSUE";
        public const string MoveScrap = "SCRAP";
        public const string MoveAdjustOut = "ADJUST_OUT";
        public const string MoveProduced = "PRODUCED";
        public const string MoveSkip = "SKIP";

        /// <summary>
        /// Phân loại giao dịch kho của LOT linh kiện. Xuất linh kiện ra sản xuất là MOVE (kho → WIP) với ReferenceType
        /// WH_VOUCHER_ISSUE / COMPONENT_TO_WIP / COMPONENT_REPLACEMENT, KHÔNG phải ISSUE; ISSUE từ trạng thái WIP là tiêu hao
        /// (đã hiện ở node BOM) nên bị bỏ qua để không trùng.
        /// </summary>
        public static string ClassifyComponentMovement(string movementType, string referenceType, string fromStockState)
        {
            string mt = (movementType ?? string.Empty).Trim().ToUpperInvariant();
            string rt = (referenceType ?? string.Empty).Trim().ToUpperInvariant();
            string from = (fromStockState ?? string.Empty).Trim().ToUpperInvariant();
            switch (mt)
            {
                case "RECEIPT":
                case "ADJUST_IN":
                    return MoveReceipt;
                case "RETURN":
                    return MoveReturn;
                case "PROD_RECEIPT":
                    return MoveProduced; // bán thành phẩm được sản xuất ra: ngày / SL của chính BTP
                case "MOVE":
                    if (rt == "WH_VOUCHER_ISSUE" || rt == "COMPONENT_TO_WIP" || rt == "COMPONENT_REPLACEMENT") return MoveIssueToProduction;
                    if (rt == "WH_VOUCHER_RETURN" || rt == "COMPONENT_NG_RETURN") return MoveReturn;
                    return MoveSkip;
                case "ISSUE":
                    return from == "WIP" ? MoveSkip : MoveWarehouseIssue;
                case "SCRAP":
                    return MoveScrap;
                case "ADJUST_OUT":
                    return MoveAdjustOut;
                default:
                    return MoveSkip;
            }
        }

        /// <summary>Thứ tự trong cùng mốc thời gian: nhập LK (2) → xuất LK ra SX (3) → tiêu hao BOM (4) → sản xuất (5).</summary>
        public static int ComponentEventSortOrder(string movementClass)
        {
            return movementClass == MoveReceipt ? 2 : 3;
        }

        /// <summary>
        /// Số dư LOT = đã sản xuất − đã giao. null khi không biết số sản xuất (không suy diễn). Có thể âm: dữ liệu bất thường,
        /// UI phải cảnh báo thay vì che đi. Chưa trừ NG / hoàn trả vì chưa có nguồn đối soát theo LOT.
        /// </summary>
        public static decimal? RemainingQty(decimal? produced, decimal? delivered)
        {
            if (!produced.HasValue) return null;
            return produced.Value - (delivered ?? 0m);
        }

        /// <summary>
        /// Số dư đối soát = đã sản xuất − đã giao + khách trả về − loại bỏ sau QC. null khi không biết số sản xuất.
        /// Chỉ dùng khi nguồn hoàn trả / loại bỏ đọc được; nếu không, dùng <see cref="RemainingQty"/> và nói rõ là số tham chiếu.
        /// </summary>
        public static decimal? ReconciledQty(decimal? produced, decimal? delivered, decimal returned, decimal scrapped)
        {
            if (!produced.HasValue) return null;
            return produced.Value - (delivered ?? 0m) + returned - scrapped;
        }

        /// <summary>
        /// Mã nhà máy dùng để lọc bằng chứng của một phiếu: mã đã resolve theo LOT (nếu mọi LOT cùng một mã) &gt; PartNo của dòng phiếu &gt;
        /// MAHANG (dòng cũ, khi MAHANG chính là mã nhà máy). Hai mã LOT resolve khác nhau là bất thường: bỏ qua để rơi xuống mã dòng phiếu.
        /// </summary>
        public static string ResolveFactoryPart(IEnumerable<string> lotParts, string deliveryFactoryPart, string deliveryMahang)
        {
            var distinct = new List<string>();
            if (lotParts != null)
                foreach (string p in lotParts)
                    if (!string.IsNullOrWhiteSpace(p) && !distinct.Exists(x => string.Equals(x, p.Trim(), StringComparison.OrdinalIgnoreCase)))
                        distinct.Add(p.Trim());
            if (distinct.Count == 1) return distinct[0];
            if (!string.IsNullOrWhiteSpace(deliveryFactoryPart)) return deliveryFactoryPart.Trim();
            return string.IsNullOrWhiteSpace(deliveryMahang) ? null : deliveryMahang.Trim();
        }

        /// <summary>
        /// Phiếu giao có thuộc mã nhà máy đang tính số dư không. Không biết mã cần lọc thì giữ lại; phiếu có PartNo thì so PartNo,
        /// phiếu cũ chưa có PartNo thì so MAHANG.
        /// </summary>
        public static bool DeliveryMatchesPart(string wantedPart, string deliveryFactoryPart, string deliveryMahang)
        {
            if (string.IsNullOrWhiteSpace(wantedPart)) return true;
            string actual = !string.IsNullOrWhiteSpace(deliveryFactoryPart) ? deliveryFactoryPart : deliveryMahang;
            return string.Equals((actual ?? string.Empty).Trim(), wantedPart.Trim(), StringComparison.OrdinalIgnoreCase);
        }

        public const string QrLinkNone = "NONE";
        public const string QrLinkMatch = "MATCH";
        public const string QrLinkMismatch = "MISMATCH";

        /// <summary>
        /// Đánh giá mối ghép QR ↔ dòng phiếu giao. LUUDOCQRCODE không có khóa tới phiếu giao: nó được ghép theo nhà máy + mã hàng +
        /// ngày + cửa/giờ nên có thể ghép nhầm. Kiểm chứng duy nhất có được: LOT trên QR (LOTFCC) có nằm trong các LOT của phiếu không.
        /// NONE = không có QR hoặc QR không ghi LOT (không kiểm chứng được); MATCH; MISMATCH = QR ghi LOT không thuộc phiếu.
        /// </summary>
        public static string AssessQrLink(string qrCode, string qrLotNo, IEnumerable<string> deliveryLots, Func<string, string, bool> equivalent)
        {
            if (string.IsNullOrWhiteSpace(qrCode) || string.IsNullOrWhiteSpace(qrLotNo) || equivalent == null) return QrLinkNone;
            if (deliveryLots != null)
                foreach (string lot in deliveryLots)
                    if (!string.IsNullOrWhiteSpace(lot) && equivalent(qrLotNo, lot)) return QrLinkMatch;
            return QrLinkMismatch;
        }

        /// <summary>
        /// Tổng các số lượng dương; null nếu không có số lượng nào. Dùng khi cùng một LOT xuất hiện nhiều lần
        /// trong LOT ghép (LOT1-5,LOT1-3 = 8) để cảnh báo thiếu dữ liệu không hiện sai số lượng của dòng đầu.
        /// </summary>
        public static decimal? SumPositive(IEnumerable<decimal?> quantities)
        {
            decimal total = 0m;
            bool any = false;
            if (quantities != null)
                foreach (decimal? q in quantities)
                    if (q.HasValue && q.Value > 0m) { total += q.Value; any = true; }
            return any ? (decimal?)total : null;
        }
    }
}
