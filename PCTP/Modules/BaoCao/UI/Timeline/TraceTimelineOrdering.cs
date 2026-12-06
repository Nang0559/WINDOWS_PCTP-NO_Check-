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
