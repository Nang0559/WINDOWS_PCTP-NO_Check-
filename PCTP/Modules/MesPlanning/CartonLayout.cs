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
            if (pieces.Select(p => p.Qr.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).Count() != pieces.Count)
                throw new InvalidOperationException("Một QR thùng xuất hiện nhiều lần trong cùng kế hoạch.");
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

            var boxes = new List<List<CartonPiece>>();
            var open = new List<CartonPiece>();
            decimal room = pack;

            Action<CartonPiece, decimal> put = (source, qty) =>
            {
                open.Add(new CartonPiece { Qr = source.Qr, LotNo = source.LotNo, Take = qty, OnHand = source.OnHand });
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
                if (box.Select(p => p.LotNo).Distinct(StringComparer.OrdinalIgnoreCase).Count() == 1
                    && box.Select(p => p.Qr).Distinct(StringComparer.OrdinalIgnoreCase).Count() > 1
                    && box.Any(p => p.OnHand >= pack))
                    throw new InvalidOperationException("Cùng LOT chỉ được ghép các thùng lẻ; thùng nguồn sau tách phải nhỏ hơn quy cách.");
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

        public static string Describe(IList<List<CartonPiece>> boxes)
        {
            return string.Join("\n", boxes.Select((b, n) => "Thùng " + (n + 1) + ": " +
                string.Join(" + ", b.GroupBy(p => p.LotNo).Select(g => g.Key + " " + g.Sum(p => p.Take).ToString("0.######")))));
        }
    }
}
