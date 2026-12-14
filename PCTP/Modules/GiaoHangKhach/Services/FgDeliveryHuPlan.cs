using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Một thùng trong kế hoạch ghép của dòng giao (kết quả usp_FVN_Delivery_FgCombinePicks, migration 309).</summary>
    public sealed class FgDeliveryPick
    {
        public long LotId;
        public string LotNo = string.Empty;
        public int Seq;
        public string Qr = string.Empty;
        public decimal Eff;
        public decimal Take;
        /// <summary>WHOLE: lấy nguyên thùng. SPLIT: phải tách thùng (lấy Take, phần còn lại Eff-Take thành HU mới). SHORT: thiếu thùng.</summary>
        public string Action = string.Empty;
        public decimal Rest { get { return Eff - Take; } }
    }

    /// <summary>Kế hoạch ghép của MỘT dòng giao: các thùng nguồn, thùng cần tách và phần thiếu.</summary>
    public sealed class FgDeliveryLinePlan
    {
        public long LineId;
        public string Mh = string.Empty;
        public string Chain = string.Empty;
        public string PartNo = string.Empty;
        public decimal ScannedQty;
        public decimal? PackQty;
        public readonly List<FgDeliveryPick> Picks = new List<FgDeliveryPick>();

        public IEnumerable<FgDeliveryPick> Wholes { get { return Picks.Where(p => p.Action == "WHOLE"); } }
        public IEnumerable<FgDeliveryPick> Splits { get { return Picks.Where(p => p.Action == "SPLIT"); } }
        public decimal ShortQty { get { return Picks.Where(p => p.Action == "SHORT").Sum(p => p.Take); } }
        public int LotCount { get { return Picks.Where(p => p.Action != "SHORT").Select(p => p.LotId).Distinct().Count(); } }
        public decimal TotalQty { get { return Picks.Where(p => p.Action != "SHORT").Sum(p => p.Take); } }
        public bool ExceedsPackQty { get { return PackQty.HasValue && PackQty.Value > 0m && TotalQty > PackQty.Value; } }
    }

    /// <summary>
    /// Logic thuần (không SQL, không giao diện) của WP5: từ chi tiết thùng suy ra việc phải làm trước khi in tem ghép ở phiếu giao.
    /// Mỗi thùng phải tách đều thành HU MỚI (không giao một phần); ghép nhiều LOT thành một HU nhiều LOT mới.
    /// </summary>
    public static class FgDeliveryHuPlanner
    {
        public const int MaxSplitsPerLine = 8;

        public static string Key(string mh, string chain)
        {
            return (mh ?? string.Empty).Trim() + "|" + (chain ?? string.Empty).Trim();
        }

        /// <summary>Gom các dòng thùng theo dòng giao, chỉ giữ dòng được chọn (khớp MH + chuỗi LOT như lưới KIỂM TRA GHÉP LOT).</summary>
        public static IList<FgDeliveryLinePlan> Build(DataTable picks, IEnumerable<KeyValuePair<string, string>> selected)
        {
            if (picks == null) throw new ArgumentNullException("picks");
            if (selected == null) throw new ArgumentNullException("selected");
            var wanted = new HashSet<string>(selected.Select(s => Key(s.Key, s.Value)), StringComparer.OrdinalIgnoreCase);
            var plans = new Dictionary<long, FgDeliveryLinePlan>();
            foreach (DataRow r in picks.Rows)
            {
                string mh = Convert.ToString(r["MH"]);
                string chain = Convert.ToString(r["LG"]);
                if (!wanted.Contains(Key(mh, chain))) continue;
                long lineId = Convert.ToInt64(r["DeliverySessionLineId"], CultureInfo.InvariantCulture);
                FgDeliveryLinePlan plan;
                if (!plans.TryGetValue(lineId, out plan))
                {
                    plan = new FgDeliveryLinePlan
                    {
                        LineId = lineId, Mh = mh.Trim(), Chain = chain.Trim(), PartNo = Convert.ToString(r["PartNo"]).Trim(),
                        ScannedQty = Dec(r["ScannedQty"]) ,
                        PackQty = r["PackQty"] == DBNull.Value ? (decimal?)null : Dec(r["PackQty"])
                    };
                    plans.Add(lineId, plan);
                }
                plan.Picks.Add(new FgDeliveryPick
                {
                    LotId = Convert.ToInt64(r["MaterialLotId"], CultureInfo.InvariantCulture),
                    LotNo = Convert.ToString(r["LotNo"]),
                    Seq = Convert.ToInt32(r["Seq"], CultureInfo.InvariantCulture),
                    Qr = r["QrPayload"] == DBNull.Value ? string.Empty : Convert.ToString(r["QrPayload"]).Trim(),
                    Eff = Dec(r["Eff"]),
                    Take = Dec(r["TakeQty"]),
                    Action = Convert.ToString(r["Action"]).Trim().ToUpperInvariant()
                });
            }
            return plans.Values.OrderBy(p => p.LineId).ToList();
        }

        /// <summary>Lý do dòng này KHÔNG thể ghép bằng chứng từ HU chung (null = làm được). Kiểm trước khi tách bất kỳ thùng nào.</summary>
        public static string Problem(FgDeliveryLinePlan plan, bool multiLotEnabled)
        {
            if (plan == null) throw new ArgumentNullException("plan");
            if (plan.ShortQty > 0m)
                return plan.Mh + ": thiếu " + plan.ShortQty.ToString("N0", CultureInfo.CurrentCulture) + " (kho cần tạo thùng HU cho LOT còn thiếu).";
            if (plan.ScannedQty > 0m)
                return plan.Mh + ": dòng đã quét " + plan.ScannedQty.ToString("N0", CultureInfo.CurrentCulture)
                    + "; ghép bằng chứng từ HU chỉ làm được khi dòng chưa quét tem nào (làm ở bước chuẩn bị hàng).";
            if (plan.Picks.Count == 0 || plan.LotCount < 2)
                return plan.Mh + ": dòng chỉ dùng một LOT, không cần ghép.";
            if (!multiLotEnabled)
                return plan.Mh + ": ghép các LOT khác nhau thành 1 HU cần chế độ HU nhiều LOT (MULTILOT_HU_MODE=ALLOW_FG), hiện chưa được bật. Chưa tách / ghép gì.";
            if (plan.Splits.Count() > MaxSplitsPerLine)
                return plan.Mh + ": cần tách " + plan.Splits.Count() + " thùng (tối đa " + MaxSplitsPerLine + " mỗi dòng); chia nhỏ dòng giao.";
            foreach (FgDeliveryPick p in plan.Picks.Where(x => x.Action == "WHOLE" || x.Action == "SPLIT"))
            {
                if (p.Qr.Length == 0) return plan.Mh + ": thùng của LOT " + p.LotNo + " không có QR.";
                if (p.Action == "SPLIT" && !(p.Take > 0m && p.Take < p.Eff))
                    return plan.Mh + ": thùng LOT " + p.LotNo + " cần tách nhưng số lấy (" + p.Take.ToString("N0", CultureInfo.CurrentCulture)
                        + ") không nhỏ hơn số trong thùng (" + p.Eff.ToString("N0", CultureInfo.CurrentCulture) + ").";
                if (p.Action == "WHOLE" && p.Take != p.Eff)
                    return plan.Mh + ": thùng LOT " + p.LotNo + " lấy nguyên thùng nhưng số lấy khác số trong thùng.";
            }
            return null;
        }

        /// <summary>Tóm tắt trước khi làm, để người vận hành xác nhận.</summary>
        public static string Describe(FgDeliveryLinePlan plan)
        {
            int splits = plan.Splits.Count();
            string text = plan.Mh + " (" + plan.Chain + "): ghép " + plan.Picks.Count(p => p.Action != "SHORT") + " thùng thành 1 HU mới, " + plan.TotalQty.ToString("N0", CultureInfo.CurrentCulture) + " cái";
            if (splits > 0) text += "; tách trước " + splits + " thùng (mỗi thùng thành 2 HU mới, thùng gốc khóa)";
            if (plan.ExceedsPackQty) text += "; CẢNH BÁO vượt quy cách đóng gói " + plan.PackQty.Value.ToString("N0", CultureInfo.CurrentCulture);
            return text + ".";
        }

        private static decimal Dec(object value)
        {
            return value == DBNull.Value ? 0m : Convert.ToDecimal(value, CultureInfo.InvariantCulture);
        }
    }
}
