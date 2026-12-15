using System;

namespace PCTP.Common
{
    /// <summary>
    /// Khóa STOCKTP theo layout (lớp thuần, không phụ thuộc model kho) để test được độc lập.
    /// LOT được đọc theo layout đã lưu trên MaterialLot, không bao giờ cắt cứng 20 ký tự.
    /// </summary>
    public static class LotStockKey
    {
        public static string FromLayout(string rawLotNo, LotNoLayout layout)
        {
            if (string.IsNullOrWhiteSpace(rawLotNo)) return rawLotNo;
            if (layout == null) throw new ArgumentNullException("layout");
            string canonical = LotCodeHelper.StripCounterAndQty(rawLotNo.Trim(), layout);
            LotNoParts parts;
            string error;
            if (!LotNoLayoutReader.TryRead(layout, canonical, out parts, out error))
                throw new FormatException("LOT không khớp LayoutId=" + layout.LayoutId + ": " + error);
            return parts.LotNo;
        }
    }
}
