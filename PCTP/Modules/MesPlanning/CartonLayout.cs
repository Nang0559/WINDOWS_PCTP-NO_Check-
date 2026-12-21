using System;
using System.Collections.Generic;
using System.Linq;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Phần lấy từ một thùng nguồn. Danh sách đưa vào phải đã sắp theo FIFO LOT.</summary>
    public sealed class CartonPiece
    {
        public string Qr = string.Empty;
        public string LotNo = string.Empty;
        /// <summary>Khóa LOT thực trong MES; cần để tách HU nhiều LOT mà không gộp nhầm theo chuỗi hiển thị.</summary>
        public long LotId;
        public decimal Take;
        /// <summary>Số đang có trong thùng; lớn hơn Take thì phần dư ở lại kho.</summary>
        public decimal OnHand;
    }

    /// <summary>
    /// Chia số lượng lấy thành các thùng giao theo quy cách (thuần C#, không CSDL):
    /// thùng đủ quy cách giữ nguyên; thùng lẻ LOT cũ ghép bù bằng LOT kế tiếp; chỉ thùng cuối được lẻ.
    /// </summary>
    public static class CartonLayout
    {
        public static List<List<CartonPiece>> Build(IList<CartonPiece> pieces, decimal pack)
        {
            if (pieces == null) throw new ArgumentNullException("pieces");
            if (pack <= 0m) throw new InvalidOperationException("Mã hàng chưa khai báo quy cách đóng gói.");
            if (pieces.Count == 0) throw new InvalidOperationException("Kế hoạch không có thùng nguồn.");
            if (pieces.Any(p => p == null || string.IsNullOrWhiteSpace(p.Qr) || string.IsNullOrWhiteSpace(p.LotNo)
                || p.Take <= 0m || p.OnHand <= 0m || p.Take > p.OnHand))
                throw new InvalidOperationException("Dữ liệu thùng nguồn không hợp lệ: QR/LOT trống hoặc số lượng lấy không hợp lệ.");
            // Một HU nhiều LOT xuất hiện thành nhiều dòng (mỗi dòng là một MaterialLotId).
            // Chỉ chấp nhận lặp QR khi mỗi cặp QR+LOT là duy nhất và số lấy của từng LOT không vượt nội dung LOT đó.
            foreach (var source in pieces.GroupBy(p => p.Qr.Trim(), StringComparer.OrdinalIgnoreCase))
            {
                foreach (var lot in source.GroupBy(p => p.LotId > 0 ? "ID:" + p.LotId : "NOID:" + p.LotNo.Trim(), StringComparer.OrdinalIgnoreCase))
                {
                    if (lot.Count() > 1)
                        throw new InvalidOperationException("QR " + source.Key + " có dòng LOT bị lặp trong kế hoạch.");
                    decimal onHand = lot.First().OnHand;
                    if (lot.Any(p => p.OnHand != onHand) || lot.Sum(p => p.Take) > onHand)
                        throw new InvalidOperationException("Số lượng lấy theo LOT vượt nội dung thực tế của QR " + source.Key + ".");
                }
            }
            var seenLots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            string previousLot = null;
            foreach (CartonPiece piece in pieces)
            {
                string lot = piece.LotNo.Trim();
                if (!string.Equals(previousLot, lot, StringComparison.OrdinalIgnoreCase))
                {
                    if (seenLots.Contains(lot))
                        throw new InvalidOperationException("Thứ tự LOT không đúng FIFO: LOT " + lot + " xuất hiện lại sau LOT mới hơn.");
                    seenLots.Add(lot);
                    previousLot = lot;
                }
            }

            // Số trong thùng nguồn = TỔNG mọi dòng LOT của QR đó. HU nhiều LOT (A20+B30=50) là thùng nguyên: không được coi là
            // "thùng lẻ" chỉ vì dòng LOT A có 20 (nếu không, "không lấy thùng nguyên để bù" bị lách qua HU nhiều LOT).
            var cartonTotal = new Dictionary<string, decimal>(StringComparer.OrdinalIgnoreCase);
            foreach (var source in pieces.GroupBy(p => p.Qr.Trim(), StringComparer.OrdinalIgnoreCase))
                cartonTotal[source.Key] = source.GroupBy(p => p.LotId > 0 ? "ID:" + p.LotId : "NOID:" + p.LotNo.Trim(), StringComparer.OrdinalIgnoreCase)
                    .Sum(g => g.First().OnHand);

            var boxes = new List<List<CartonPiece>>();
            var open = new List<CartonPiece>();
            decimal room = pack;

            Action<CartonPiece, decimal> put = (source, qty) =>
            {
                open.Add(new CartonPiece { Qr = source.Qr, LotNo = source.LotNo, LotId = source.LotId, Take = qty, OnHand = source.OnHand });
                room -= qty;
                if (room > 0m) return;
                boxes.Add(open);
                open = new List<CartonPiece>();
                room = pack;
            };

            int i = 0;
            while (i < pieces.Count)
            {
                string lot = pieces[i].LotNo;
                var fulls = new List<CartonPiece>();
                var partials = new List<CartonPiece>();
                for (; i < pieces.Count && string.Equals(pieces[i].LotNo, lot, StringComparison.OrdinalIgnoreCase); i++)
                    (pieces[i].Take >= pack ? fulls : partials).Add(pieces[i]);

                var left = new Dictionary<CartonPiece, decimal>();
                foreach (CartonPiece p in fulls.Concat(partials)) left[p] = p.Take;

                // 1) Lấp thùng đang mở của LOT cũ: thùng lẻ vừa chỗ trước, rồi mới tách.
                while (open.Count > 0 && left.Values.Any(q => q > 0m))
                {
                    CartonPiece p = partials.FirstOrDefault(x => left[x] > 0m && left[x] <= room)
                        ?? partials.FirstOrDefault(x => left[x] > 0m)
                        ?? fulls.First(x => left[x] > 0m);
                    decimal qty = Math.Min(room, left[p]);
                    left[p] -= qty;
                    put(p, qty);
                }
                // 2) Thùng nguyên đi thẳng.
                foreach (CartonPiece p in fulls)
                    while (left[p] >= pack) { left[p] -= pack; put(p, pack); }
                // 3) Phần lẻ còn lại: ưu tiên mảnh vừa khít chỗ trống để khỏi tách.
                while (left.Values.Any(q => q > 0m))
                {
                    List<CartonPiece> rest = partials.Concat(fulls).Where(x => left[x] > 0m).ToList();
                    CartonPiece p = rest.FirstOrDefault(x => left[x] <= room) ?? rest[0];
                    decimal qty = Math.Min(room, left[p]);
                    left[p] -= qty;
                    put(p, qty);
                }
            }
            if (open.Count > 0) boxes.Add(open);
            foreach (List<CartonPiece> box in boxes)
            {
                if (box.Sum(p => p.Take) > pack)
                    throw new InvalidOperationException("Thùng kết quả vượt quy cách đóng gói " + pack.ToString("0.######") + ".");
                // Cùng LOT trong một thùng giao chỉ được ghép các thùng lẻ (số trong thùng trước tách < quy cách); khác LOT thì tự do.
                foreach (var sameLot in box.GroupBy(p => p.LotNo, StringComparer.OrdinalIgnoreCase))
                {
                    if (sameLot.Select(p => p.Qr).Distinct(StringComparer.OrdinalIgnoreCase).Count() < 2) continue;
                    string problem = CartonMergeRules.CheckSameLot(sameLot.Key, pack,
                        sameLot.Select(p => p.Qr.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).Select(qr => cartonTotal[qr]));
                    if (problem != null) throw new InvalidOperationException(problem);
                }
            }
            return boxes;
        }

        /// <summary>
        /// Thực hiện cách chia: mỗi thùng nguồn tách một lần (các phần lấy + phần dư), rồi ghép từng thùng giao có từ 2 mảnh.
        /// split(qr, các phần) trả QR mới đúng thứ tự; merge(các QR, số thùng, nội dung) trả QR thùng ghép.
        /// </summary>
        public static List<string> Execute(IList<List<CartonPiece>> boxes, Func<string, IList<decimal>, IList<string>> split,
            Func<IList<string>, int, IList<CartonPiece>, string> merge)
        {
            var pieceQr = new Dictionary<CartonPiece, string>();
            foreach (var carton in boxes.SelectMany(b => b).GroupBy(p => p.Qr, StringComparer.Ordinal))
            {
                List<CartonPiece> takes = carton.ToList();
                List<decimal> parts = takes.Select(p => p.Take).ToList();
                decimal rest = takes[0].OnHand - parts.Sum();
                if (rest < 0m) throw new InvalidOperationException("Số lấy vượt số trong thùng " + carton.Key + ".");
                if (rest > 0m) parts.Add(rest);
                IList<string> qrs = parts.Count == 1 ? new[] { carton.Key } : split(carton.Key, parts);
                if (qrs.Count != parts.Count) throw new InvalidOperationException("Tách thùng không đủ số tem mới.");
                for (int k = 0; k < takes.Count; k++) pieceQr[takes[k]] = qrs[k];
            }

            var result = new List<string>();
            for (int n = 0; n < boxes.Count; n++)
            {
                List<string> sources = boxes[n].Select(p => pieceQr[p]).ToList();
                result.Add(sources.Count == 1 ? sources[0] : merge(sources, n + 1, boxes[n]));
            }
            return result;
        }

        /// <summary>
        /// Thực thi layout bảo toàn nội dung từng LOT trong HU nguồn.
        /// Với một QR nguồn, split nhận một dictionary MaterialLotId->Qty cho mỗi HU đầu ra và phần dư;
        /// nhờ vậy một HU nhiều LOT được chia đúng từng LOT thay vì tách theo tổng số lượng.
        /// </summary>
        public static List<string> ExecuteByLot(IList<List<CartonPiece>> boxes,
            Func<string, IList<IDictionary<long, decimal>>, IList<string>> split,
            Func<IList<string>, int, IList<CartonPiece>, string> merge)
        {
            if (boxes == null) throw new ArgumentNullException("boxes");
            if (split == null) throw new ArgumentNullException("split");
            if (merge == null) throw new ArgumentNullException("merge");
            var pieceQr = new Dictionary<CartonPiece, string>();
            var sourceGroups = boxes.SelectMany(b => b).GroupBy(p => p.Qr, StringComparer.Ordinal).ToList();
            foreach (var source in sourceGroups)
            {
                var byBox = new SortedDictionary<int, Dictionary<long, decimal>>();
                var totals = new Dictionary<long, decimal>();
                var onHands = new Dictionary<long, decimal>();
                for (int boxIndex = 0; boxIndex < boxes.Count; boxIndex++)
                {
                    foreach (CartonPiece p in boxes[boxIndex].Where(x => string.Equals(x.Qr, source.Key, StringComparison.Ordinal)))
                    {
                        if (p.LotId <= 0)
                            throw new InvalidOperationException("Không thể tách HU theo LOT khi thiếu MaterialLotId (QR " + source.Key + ").");
                        Dictionary<long, decimal> allocation;
                        if (!byBox.TryGetValue(boxIndex, out allocation))
                            byBox.Add(boxIndex, allocation = new Dictionary<long, decimal>());
                        allocation[p.LotId] = (allocation.ContainsKey(p.LotId) ? allocation[p.LotId] : 0m) + p.Take;
                        totals[p.LotId] = (totals.ContainsKey(p.LotId) ? totals[p.LotId] : 0m) + p.Take;
                        decimal previous;
                        if (onHands.TryGetValue(p.LotId, out previous) && previous != p.OnHand)
                            throw new InvalidOperationException("Số lượng nội dung LOT không nhất quán trong QR " + source.Key + ".");
                        onHands[p.LotId] = p.OnHand;
                    }
                }
                var parts = byBox.Values.Select(x => (IDictionary<long, decimal>)x).ToList();
                var remainder = new Dictionary<long, decimal>();
                foreach (var lot in onHands)
                {
                    decimal rest = lot.Value - (totals.ContainsKey(lot.Key) ? totals[lot.Key] : 0m);
                    if (rest < 0m) throw new InvalidOperationException("Số lấy vượt nội dung LOT của thùng " + source.Key + ".");
                    if (rest > 0m) remainder.Add(lot.Key, rest);
                }
                if (remainder.Count > 0) parts.Add(remainder);

                bool unchanged = byBox.Count == 1 && remainder.Count == 0
                    && totals.Count == onHands.Count && totals.All(x => onHands.ContainsKey(x.Key) && onHands[x.Key] == x.Value);
                IList<string> outputQrs = unchanged ? new[] { source.Key } : split(source.Key, parts);
                if (outputQrs == null || outputQrs.Count != parts.Count)
                    throw new InvalidOperationException("Tách HU theo LOT không trả đủ QR đầu ra cho " + source.Key + ".");
                int partIndex = 0;
                foreach (var allocation in byBox)
                {
                    string qr = outputQrs[partIndex++];
                    foreach (CartonPiece p in boxes[allocation.Key].Where(x => string.Equals(x.Qr, source.Key, StringComparison.Ordinal)))
                        pieceQr[p] = qr;
                }
            }

            var result = new List<string>();
            for (int i = 0; i < boxes.Count; i++)
            {
                List<CartonPiece> box = boxes[i];
                List<string> qrs = box.Select(p => pieceQr[p]).Distinct(StringComparer.Ordinal).ToList();
                result.Add(qrs.Count == 1 ? qrs[0] : merge(qrs, i + 1, box));
            }
            return result;
        }

        public static string Describe(IList<List<CartonPiece>> boxes)
        {
            return string.Join("\n", boxes.Select((b, n) => "Thùng " + (n + 1) + ": " +
                string.Join(" + ", b.GroupBy(p => p.LotNo).Select(g => g.Key + " " + g.Sum(p => p.Take).ToString("0.######")))));
        }
    }
}
