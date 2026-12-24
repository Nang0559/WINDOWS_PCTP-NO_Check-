using System;
using System.Collections.Generic;
using System.Globalization;

namespace PCTP.Shared.Labels
{
    /// <summary>Một dòng LOT trên tem in: "LOT  Qty UOM".</summary>
    public sealed class FvnLabelPrintLine
    {
        public string LotNo { get; set; }
        public string QuantityText { get; set; } // "60 PCS"
    }

    /// <summary>
    /// Nội dung tem in cho CARTON/PALLET (UNIFIED_LABEL_STANDARD.md §5), dựng từ CHÍNH snapshot đã mã hóa vào QR
    /// để chữ in và QR không thể lệch nhau (acceptance #22). Mọi mẫu in (RDLC/GDI/ZPL) lấy dữ liệu từ đây,
    /// không tự ghép chuỗi PartNo/LOT/Qty. HU nhiều LOT in từng dòng LOT/Qty, không in một LOT đại diện.
    /// </summary>
    public sealed class FvnLabelPrintModel
    {
        public string Title { get; private set; }     // "FVN - CARTON" / "FVN - PALLET"
        public string LabelId { get; private set; }
        public string PartNo { get; private set; }
        /// <summary>Mỗi LOT một dòng, giữ đúng thứ tự contents[] trong QR.</summary>
        public IList<FvnLabelPrintLine> Lines { get; private set; }
        /// <summary>"100 PCS" khi mọi dòng cùng Uom; null khi nhiều Uom (không in tổng giả, §4.3/§5).</summary>
        public string TotalText { get; private set; }
        /// <summary>true khi cần in dòng TOTAL (nhiều LOT và có tổng hợp lệ). HU một LOT chỉ in một dòng.</summary>
        public bool ShowTotal { get { return Lines != null && Lines.Count > 1 && TotalText != null; } }
        public string Site { get; private set; }
        public string QrText { get; private set; }

        private FvnLabelPrintModel() { }

        public static FvnLabelPrintModel FromSnapshot(FvnLabelSnapshot s, string originalQr = null)
        {
            string qr = originalQr ?? FvnLabelCodec.Encode(s); // ném ArgumentException nếu snapshot sai contract
            var lines = new List<FvnLabelPrintLine>(s.Contents.Count);
            foreach (var c in s.Contents)
                lines.Add(new FvnLabelPrintLine { LotNo = c.LotNo, QuantityText = FormatQuantity(c.Quantity) + " " + c.Uom });
            return new FvnLabelPrintModel
            {
                Title = "FVN - " + s.LabelType,
                LabelId = s.LabelId,
                PartNo = s.PartNo,
                Lines = lines,
                TotalText = TotalText_(s),
                Site = s.Site,
                QrText = qr
            };
        }

        private static string TotalText_(FvnLabelSnapshot s)
        {
            decimal? total = s.TotalQuantity;
            return total.HasValue ? FormatQuantity(total.Value) + " " + s.Contents[0].Uom : null;
        }

        /// <summary>Số lượng in cho người đọc: phân cách nghìn ',' và '.' thập phân (bất biến theo culture máy in).</summary>
        public static string FormatQuantity(decimal q)
        {
            decimal n = q / 1.000000000000000000000000000000000m;
            return n.ToString("#,0.####", CultureInfo.InvariantCulture);
        }

        /// <summary>
        /// true khi mọi trường in khớp snapshot giải mã từ <see cref="QrText"/>: từng dòng LOT/Qty (đúng thứ tự), tổng, Site.
        /// Dùng làm chốt trước khi gửi máy in và trong test nghiệm thu.
        /// </summary>
        public bool MatchesQr(out string error)
        {
            string referenceId;
            if (FvnLabelCodec.TryParseReference(QrText, out referenceId))
            {
                error = referenceId == LabelId ? null : "LabelId in không khớp QR.";
                return error == null;
            }
            FvnLabelSnapshot s;
            if (!FvnLabelCodec.TryDecode(QrText, out s, out error)) return false;
            if (Title != "FVN - " + s.LabelType) { error = "Tiêu đề tem không khớp labelType trong QR."; return false; }
            if (LabelId != s.LabelId) { error = "LabelId in không khớp QR."; return false; }
            if (PartNo != s.PartNo) { error = "PartNo in không khớp QR."; return false; }
            if (Site != s.Site) { error = "Site in không khớp QR."; return false; }
            if (Lines == null || Lines.Count != s.Contents.Count) { error = "Số dòng LOT in không khớp QR."; return false; }
            for (int i = 0; i < Lines.Count; i++)
            {
                if (Lines[i].LotNo != s.Contents[i].LotNo) { error = "LOT in dòng " + (i + 1) + " không khớp QR."; return false; }
                if (Lines[i].QuantityText != FormatQuantity(s.Contents[i].Quantity) + " " + s.Contents[i].Uom)
                { error = "Số lượng in dòng " + (i + 1) + " không khớp QR."; return false; }
            }
            if (TotalText != TotalText_(s)) { error = "Tổng số lượng in không khớp QR."; return false; }
            error = null;
            return true;
        }
    }
}
