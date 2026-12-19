using System;
using System.Globalization;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Nội dung tem in cho CARTON/PALLET (UNIFIED_LABEL_STANDARD.md §5), dựng từ CHÍNH snapshot đã mã hóa vào QR
    /// để chữ in và QR không thể lệch nhau (acceptance #22). Mọi mẫu in (RDLC/GDI/ZPL) lấy dữ liệu từ đây,
    /// không tự ghép chuỗi PartNo/LOT/Qty.
    /// </summary>
    public sealed class FvnLabelPrintModel
    {
        public string Title { get; private set; }     // "FVN - CARTON" / "FVN - PALLET"
        public string LabelId { get; private set; }
        public string PartNo { get; private set; }
        public string LotNo { get; private set; }
        public string QuantityText { get; private set; } // "100 PCS", "1,000 PCS"
        public string Site { get; private set; }
        public string QrText { get; private set; }

        private FvnLabelPrintModel() { }

        public static FvnLabelPrintModel FromSnapshot(FvnLabelSnapshot s)
        {
            string qr = FvnLabelCodec.Encode(s); // ném ArgumentException nếu snapshot sai contract
            return new FvnLabelPrintModel
            {
                Title = "FVN - " + s.LabelType,
                LabelId = s.LabelId,
                PartNo = s.PartNo,
                LotNo = s.LotNo,
                QuantityText = FormatQuantity(s.Quantity) + " " + s.Uom,
                Site = s.Site,
                QrText = qr
            };
        }

        /// <summary>Số lượng in cho người đọc: phân cách nghìn ',' và '.' thập phân (bất biến theo culture máy in).</summary>
        public static string FormatQuantity(decimal q)
        {
            decimal n = q / 1.000000000000000000000000000000000m;
            return n.ToString("#,0.####", CultureInfo.InvariantCulture);
        }

        /// <summary>
        /// true khi mọi trường in khớp snapshot giải mã từ <see cref="QrText"/>. Dùng làm chốt trước khi gửi máy in
        /// và trong test nghiệm thu.
        /// </summary>
        public bool MatchesQr(out string error)
        {
            FvnLabelSnapshot s;
            if (!FvnLabelCodec.TryDecode(QrText, out s, out error)) return false;
            if (Title != "FVN - " + s.LabelType) { error = "Tiêu đề tem không khớp labelType trong QR."; return false; }
            if (LabelId != s.LabelId) { error = "LabelId in không khớp QR."; return false; }
            if (PartNo != s.PartNo) { error = "PartNo in không khớp QR."; return false; }
            if (LotNo != s.LotNo) { error = "LOT in không khớp QR."; return false; }
            if (Site != s.Site) { error = "Site in không khớp QR."; return false; }
            if (QuantityText != FormatQuantity(s.Quantity) + " " + s.Uom) { error = "Số lượng in không khớp QR."; return false; }
            error = null;
            return true;
        }
    }
}
