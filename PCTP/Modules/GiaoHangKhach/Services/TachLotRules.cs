using System;
using System.Collections.Generic;
using System.Globalization;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Tem gốc được quét để tách / in lại: QR "LOT+SL:ITEM:NGAYSX:SL" đã bỏ hậu tố SL khỏi LOT.</summary>
    public sealed class TachLotSource
    {
        public string LotBase { get; set; }
        public string ItemCode { get; set; }
        public string NgaySx { get; set; }
        public int Qty { get; set; }
    }

    /// <summary>Một tem sẽ in: LOT in = LOT gốc + 4 số SL; khớp dbo.FVN_TachLotPrintLineType.</summary>
    public sealed class TachLotLine
    {
        public int Stt { get; set; }
        public string PartNo { get; set; }
        public string LotFull { get; set; }
        public int Qty { get; set; }
        public string SourceLotNo { get; set; }
        public int SourceQty { get; set; }
    }

    /// <summary>
    /// Quy tắc thuần (không SQL, không giao diện) cho TÁCH LOT / IN LẠI TEM GỐC của Giao hàng
    /// (thay các quy tắc nằm rải trong UF_TACHLOT). Cùng quy ước với migration 289.
    /// </summary>
    public static class TachLotRules
    {
        public const int MaxQty = 9999;
        public const int MinParts = 2;
        public const int MaxParts = 3;

        /// <summary>Hậu tố SL đệm 0 thành đúng 4 chữ số (SL 1..9999).</summary>
        public static string Suffix(int qty)
        {
            if (qty < 1 || qty > MaxQty) throw new ArgumentOutOfRangeException("qty", "Số lượng tem phải từ 1 đến " + MaxQty + ".");
            return qty.ToString("D4", CultureInfo.InvariantCulture);
        }

        public static string LotFull(string lotBase, int qty)
        {
            string lot = (lotBase ?? string.Empty).Trim();
            if (lot.Length == 0) throw new ArgumentException("LOT gốc trống.", "lotBase");
            return lot + Suffix(qty);
        }

        /// <summary>
        /// Chia SL tem gốc như màn hình cũ: 2 phần = phần 2 là phần còn lại; 3 phần = phần 2 nhập được (mặc định dồn phần còn lại),
        /// phần 3 nhận phần còn lại. Trả null khi SL phần 1 không hợp lệ.
        /// </summary>
        public static int[] SplitQuantities(int total, int parts, int first, int? second)
        {
            if (parts < MinParts || parts > MaxParts) throw new ArgumentOutOfRangeException("parts", "Tách 2 hoặc 3 phần.");
            if (total <= 0 || first < 0 || first > total) return null;
            int remainder = total - first;
            if (parts == 2) return new[] { first, remainder };
            int s = second ?? remainder;
            if (s < 0 || s > remainder) s = remainder;
            return new[] { first, s, remainder - s };
        }

        /// <summary>Null = hợp lệ; ngược lại là lý do bằng tiếng Việt.</summary>
        public static string ValidateSplit(int total, IList<int> parts)
        {
            if (total <= 0) return "Tem gốc có số lượng 0 hoặc không hợp lệ nên không thể tách.";
            if (total > MaxQty) return "Số lượng tem gốc vượt " + MaxQty + " nên LOT in (4 chữ số SL) không biểu diễn được.";
            if (parts == null || parts.Count < MinParts || parts.Count > MaxParts) return "Tách phải chia thành 2 hoặc 3 tem.";
            int sum = 0;
            foreach (int p in parts)
            {
                if (p <= 0) return "Không tạo tem con có số lượng 0 hoặc âm.";
                sum += p;
            }
            if (sum != total) return "Tổng số lượng các tem con (" + sum + ") phải bằng đúng số lượng tem gốc (" + total + ").";
            return null;
        }

        public static IList<TachLotLine> BuildSplit(int startStt, TachLotSource source, IList<int> parts)
        {
            RequireSource(source);
            string error = ValidateSplit(source.Qty, parts);
            if (error != null) throw new InvalidOperationException(error);
            var lines = new List<TachLotLine>();
            for (int i = 0; i < parts.Count; i++)
                lines.Add(NewLine(startStt + i, source, parts[i]));
            return lines;
        }

        /// <summary>In lại một tem đúng LOT và SL của tem gốc (tem rách / hỏng); không tách.</summary>
        public static IList<TachLotLine> BuildReprint(int startStt, TachLotSource source)
        {
            RequireSource(source);
            if (source.Qty <= 0) throw new InvalidOperationException("Tem gốc có số lượng 0 hoặc không hợp lệ nên không thể in lại.");
            if (source.Qty > MaxQty) throw new InvalidOperationException("Số lượng tem gốc vượt " + MaxQty + " nên không in lại được.");
            return new List<TachLotLine> { NewLine(startStt, source, source.Qty) };
        }

        private static TachLotLine NewLine(int stt, TachLotSource source, int qty)
        {
            return new TachLotLine
            {
                Stt = stt,
                PartNo = source.ItemCode.Trim(),
                LotFull = LotFull(source.LotBase, qty),
                Qty = qty,
                SourceLotNo = source.LotBase.Trim(),
                SourceQty = source.Qty
            };
        }

        private static void RequireSource(TachLotSource source)
        {
            if (source == null) throw new ArgumentNullException("source");
            if (string.IsNullOrWhiteSpace(source.LotBase)) throw new InvalidOperationException("Tem gốc thiếu LOT.");
            if (string.IsNullOrWhiteSpace(source.ItemCode)) throw new InvalidOperationException("Tem gốc thiếu mã hàng.");
        }
    }
}
