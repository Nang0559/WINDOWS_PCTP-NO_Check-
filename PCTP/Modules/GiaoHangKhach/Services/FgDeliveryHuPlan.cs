using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;
using System.Linq;
using PCTP.Modules.MesPlanning;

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
        public static string Problem(FgDeliveryLinePlan plan)
        {
            // Không biết cờ MULTILOT_HU_MODE (ví dụ unit test thuần): coi như đã bật; SQL vẫn là chốt chặn cuối khi DraftMerge.
            return Problem(plan, true);
        }

        /// <param name="multiLotEnabled">MULTILOT_HU_MODE cho phép HU nhiều LOT với thành phẩm (ALLOW_FG hoặc ALLOW). Lấy bằng
        /// <c>FgDeliveryHuMergeService.IsMultiLotAllowedForFg()</c> để chặn TRƯỚC khi tách bất kỳ thùng nào.</param>
        public static string Problem(FgDeliveryLinePlan plan, bool multiLotEnabled)
        {
            if (plan == null) throw new ArgumentNullException("plan");
            if (plan.ShortQty > 0m)
                return plan.Mh + ": thiếu " + plan.ShortQty.ToString("N0", CultureInfo.CurrentCulture) + " (kho cần tạo thùng HU cho LOT còn thiếu).";
            if (plan.ScannedQty > 0m)
                return plan.Mh + ": dòng đã quét " + plan.ScannedQty.ToString("N0", CultureInfo.CurrentCulture)
                    + "; ghép bằng chứng từ HU chỉ làm được khi dòng chưa quét tem nào (làm ở bước chuẩn bị hàng).";
            if (plan.Picks.Count < 2)
                return plan.Mh + ": cần ít nhất hai thùng nguồn để thực hiện tách/ghép.";
            if (plan.LotCount > 1 && !multiLotEnabled)
                return plan.Mh + ": ghép các LOT khác nhau thành 1 HU cần chế độ HU nhiều LOT (MULTILOT_HU_MODE=ALLOW_FG), hiện chưa được bật. Chưa tách / ghép gì.";
            // Đếm theo HU (QR), không theo dòng LOT: HU nhiều LOT có nhiều dòng SPLIT nhưng chỉ là một lần tách.
            int splitCartons = plan.Splits.Select(x => x.Qr).Distinct(StringComparer.Ordinal).Count();
            if (splitCartons > MaxSplitsPerLine)
                return plan.Mh + ": cần tách " + splitCartons + " thùng (tối đa " + MaxSplitsPerLine + " mỗi dòng); chia nhỏ dòng giao.";
            if (!plan.PackQty.HasValue || plan.PackQty.Value <= 0m)
                return plan.Mh + ": mã hàng chưa khai báo quy cách đóng gói nên không chia thùng được.";

            // Luật cùng LOT (chỉ ghép thùng lẻ) do CartonLayout.Build kiểm THEO TỪNG THÙNG GIAO ở cuối hàm; không kiểm theo cả dòng giao,
            // vì nhiều thùng nguyên cùng LOT trong một dòng giao (mỗi thùng giao nguyên) là hợp lệ.

            foreach (FgDeliveryPick p in plan.Picks.Where(x => x.Action == "WHOLE" || x.Action == "SPLIT"))
            {
                if (string.IsNullOrWhiteSpace(p.Qr)) return plan.Mh + ": thùng của LOT " + p.LotNo + " không có QR.";
                if (p.Action == "SPLIT" && !(p.Take > 0m && p.Take < p.Eff))
                    return plan.Mh + ": thùng LOT " + p.LotNo + " cần tách nhưng số lấy (" + p.Take.ToString("N0", CultureInfo.CurrentCulture)
                        + ") không nhỏ hơn số trong thùng (" + p.Eff.ToString("N0", CultureInfo.CurrentCulture) + ").";
                if (p.Action == "WHOLE" && p.Take != p.Eff)
                    return plan.Mh + ": thùng LOT " + p.LotNo + " lấy nguyên thùng nhưng số lấy khác số trong thùng.";
            }
            try { CartonLayout.Build(Pieces(plan), plan.PackQty.Value); }
            catch (Exception ex) { return plan.Mh + ": " + ex.Message; }
            return null;
        }

        /// <summary>Tóm tắt trước khi làm, để người vận hành xác nhận.</summary>
        public static string Describe(FgDeliveryLinePlan plan)
        {
            string text = plan.Mh + " (" + plan.Chain + "): " + plan.TotalQty.ToString("N0", CultureInfo.CurrentCulture) + " cái";
            if (plan.PackQty.HasValue && plan.PackQty.Value > 0m)
                text += "\n" + CartonLayout.Describe(CartonLayout.Build(Pieces(plan), plan.PackQty.Value));
            foreach (FgDeliveryPick p in plan.Picks.Where(x => x.Action != "SHORT"))
                text += "\nLấy " + p.Take.ToString("0.######", CultureInfo.InvariantCulture) + " từ " + p.Qr +
                    " (LOT " + p.LotNo + ", trong thùng " + p.Eff.ToString("0.######", CultureInfo.InvariantCulture) + ")";
            return text;
        }

        /// <summary>Các phần lấy theo thứ tự FIFO LOT mà kế hoạch đã xếp.</summary>
        public static IList<CartonPiece> Pieces(FgDeliveryLinePlan plan)
        {
            return plan.Picks.Where(p => p.Action != "SHORT")
                .Select(p => new CartonPiece { Qr = p.Qr, LotNo = p.LotNo, LotId = p.LotId, Take = p.Take, OnHand = p.Eff }).ToList();
        }

        /// <summary>
        /// Không lấy được thùng đề xuất: thay bằng thùng khác CÙNG LOT, giữ nguyên LOT và số lượng của kế hoạch.
        /// Thùng thay ít hơn phần cần thì phần còn thiếu vẫn nằm ở thùng cũ để quét thay tiếp.
        /// </summary>
        public static void Replace(FgDeliveryLinePlan plan, string missingQr, string newQr, long newLotId, decimal onHand)
        {
            string missing = (missingQr ?? string.Empty).Trim();
            if (!plan.Picks.Any(p => string.Equals(p.Qr, missing, StringComparison.Ordinal)))
                throw new InvalidOperationException("Tem cần thay không nằm trong kế hoạch.");
            // HU nhiều LOT là nhiều dòng cùng QR: thay đúng dòng của LOT mà thùng thay mang; các dòng LOT khác của thùng thiếu phải
            // được thay riêng (mỗi LOT một thùng cùng LOT), nếu không kế hoạch vẫn trỏ vào thùng không lấy được.
            int at = plan.Picks.FindIndex(p => string.Equals(p.Qr, missing, StringComparison.Ordinal) && p.LotId == newLotId);
            if (at < 0)
                throw new InvalidOperationException("Thùng thay phải cùng LOT với dòng cần thay của " + missing + " (LOT: "
                    + string.Join(", ", plan.Picks.Where(p => string.Equals(p.Qr, missing, StringComparison.Ordinal)).Select(p => p.LotNo)) + ").");
            FgDeliveryPick old = plan.Picks[at];
            newQr = (newQr ?? string.Empty).Trim();
            if (newLotId != old.LotId) throw new InvalidOperationException("Thùng thay phải cùng LOT " + old.LotNo + " (giữ FIFO).");
            if (newQr.Length == 0 || newQr.Length > PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength)
                throw new InvalidOperationException("QR thùng thay trống hoặc vượt " + PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength + " ký tự.");
            if (string.Equals(newQr, (missingQr ?? string.Empty).Trim(), StringComparison.Ordinal))
                throw new InvalidOperationException("Thùng thay phải khác thùng không lấy được.");
            if (plan.Picks.Any(p => string.Equals(p.Qr, newQr, StringComparison.Ordinal)))
                throw new InvalidOperationException("Thùng thay đã nằm trong kế hoạch.");
            if (onHand <= 0m) throw new InvalidOperationException("Thùng thay không còn số lượng.");

            decimal take = Math.Min(old.Take, onHand);
            var added = new FgDeliveryPick
            {
                LotId = old.LotId, LotNo = old.LotNo, Seq = old.Seq, Qr = newQr, Eff = onHand, Take = take,
                Action = take == onHand ? "WHOLE" : "SPLIT"
            };

            // Làm trên bản sao rồi kiểm luật ghép trước khi áp vào kế hoạch: thay thùng không được làm kế hoạch hỏng.
            // Ví dụ thùng 20 không lấy được mà thay bằng thùng NGUYÊN 50 cùng LOT: nếu thùng giao đó còn thùng lẻ cùng LOT khác
            // thì đây là lấy thùng nguyên để bù (cấm) -> từ chối ngay, hướng dẫn quét thùng lẻ.
            var snapshot = plan.Picks.Select(Clone).ToList();
            old.Take -= take;
            if (old.Take == 0m) plan.Picks[at] = added;
            else { old.Action = "SPLIT"; plan.Picks.Insert(at, added); }
            if (plan.PackQty.HasValue && plan.PackQty.Value > 0m)
            {
                try { CartonLayout.Build(Pieces(plan), plan.PackQty.Value); }
                catch (InvalidOperationException ex)
                {
                    plan.Picks.Clear();
                    plan.Picks.AddRange(snapshot);
                    throw new InvalidOperationException("Không thay được bằng thùng " + newQr + " (còn " + onHand.ToString("0.######", CultureInfo.InvariantCulture)
                        + "): " + ex.Message);
                }
            }
        }

        private static FgDeliveryPick Clone(FgDeliveryPick p)
        {
            return new FgDeliveryPick { LotId = p.LotId, LotNo = p.LotNo, Seq = p.Seq, Qr = p.Qr, Eff = p.Eff, Take = p.Take, Action = p.Action };
        }

        private static decimal Dec(object value)
        {
            return value == DBNull.Value ? 0m : Convert.ToDecimal(value, CultureInfo.InvariantCulture);
        }
    }
}
