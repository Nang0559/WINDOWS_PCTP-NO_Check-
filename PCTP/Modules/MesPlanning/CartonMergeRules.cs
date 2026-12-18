using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Luật ghép thùng dùng chung cho thành phẩm và linh kiện (một nơi duy nhất, không lặp lại ở từng màn hình):
    ///  - Khác LOT: ghép được, thùng nguồn có thể là thùng nguyên (lấy một phần).
    ///  - Cùng LOT: chỉ ghép các thùng lẻ (số trong thùng trước tách &lt; quy cách); không mở thùng nguyên để bù.
    ///  - Tổng thùng sau ghép không vượt quy cách; thiếu quy cách thì không ghép.
    /// </summary>
    public static class CartonMergeRules
    {
        public const string NoPackMessage = "Mã hàng chưa khai báo quy cách đóng gói nên không thể ghép.";

        /// <summary>Thùng lẻ = còn số lượng và nhỏ hơn quy cách.</summary>
        public static bool IsPartial(decimal cartonQty, decimal pack)
        {
            return cartonQty > 0m && pack > 0m && cartonQty < pack;
        }

        /// <summary>
        /// Các thùng CÙNG LOT trong một lần ghép: mọi thùng phải là thùng lẻ. <paramref name="cartonQtys"/> là số đang có trong thùng
        /// (trước khi tách), không phải số lấy. Null = hợp lệ.
        /// </summary>
        public static string CheckSameLot(string lotNo, decimal? pack, IEnumerable<decimal> cartonQtys)
        {
            if (!pack.HasValue || pack.Value <= 0m) return NoPackMessage;
            if (cartonQtys.Any(q => !IsPartial(q, pack.Value)))
                return "Cùng LOT chỉ được ghép các thùng lẻ (nhỏ hơn quy cách " + Fmt(pack.Value) + "); LOT " + lotNo
                    + " có thùng nguyên, không lấy thùng nguyên để bù — chọn thùng lẻ khác của LOT này hoặc lấy phần thiếu từ LOT khác.";
            return null;
        }

        /// <summary>
        /// Kiểm ghép bù: lấy HẾT thùng gốc (một hoặc nhiều LOT) + <paramref name="take"/> từ thùng thứ hai. Thùng thứ hai nhiều LOT
        /// chỉ được lấy nguyên thùng (không đoán phần lấy theo LOT). Cùng LOT chỉ ghép thùng lẻ; tổng không vượt quy cách.
        /// Trả null nếu hợp lệ và <paramref name="merged"/> là nội dung theo từng LOT của thùng kết quả.
        /// </summary>
        public static string CheckTopUp(IDictionary<long, decimal> baseLots, IDictionary<long, decimal> donorLots, decimal take,
            decimal? pack, Func<long, string> lotName, out SortedDictionary<long, decimal> merged)
        {
            merged = null;
            if (!pack.HasValue || pack.Value <= 0m) return NoPackMessage;
            if (baseLots == null || donorLots == null || baseLots.Count == 0 || donorLots.Count == 0
                || baseLots.Values.Any(q => q <= 0m) || donorLots.Values.Any(q => q <= 0m))
                return "Thùng không còn số lượng để ghép.";
            decimal baseQty = baseLots.Values.Sum(), donorQty = donorLots.Values.Sum();
            if (!IsPartial(baseQty, pack.Value))
                return "Thùng đang chọn đã đủ quy cách (" + Fmt(pack.Value) + ") nên không được ghép bù.";
            if (take <= 0m || take > donorQty) return "Số lượng lấy từ thùng thứ hai không hợp lệ.";
            if (donorLots.Count > 1 && take != donorQty)
                return "Thùng ghép thêm chứa nhiều LOT chỉ được lấy nguyên thùng; hãy tách theo từng LOT trước.";
            foreach (long lot in baseLots.Keys.Where(donorLots.ContainsKey))
            {
                string problem = CheckSameLot(lotName == null ? lot.ToString(CultureInfo.InvariantCulture) : lotName(lot), pack, new[] { baseQty, donorQty });
                if (problem != null) return problem;
            }
            var result = new SortedDictionary<long, decimal>();
            foreach (var l in baseLots) result[l.Key] = l.Value;
            if (donorLots.Count == 1)
            {
                long donorLot = donorLots.Keys.First();
                result[donorLot] = (result.ContainsKey(donorLot) ? result[donorLot] : 0m) + take;
            }
            else
                foreach (var l in donorLots) result[l.Key] = (result.ContainsKey(l.Key) ? result[l.Key] : 0m) + l.Value;
            string total = CheckTotal(pack, result);
            if (total != null) return total;
            merged = result;
            return null;
        }

        /// <summary>Tổng thùng ghép (theo từng LOT) phải có quy cách và không vượt quy cách. Null = hợp lệ.</summary>
        public static string CheckTotal(decimal? pack, IDictionary<long, decimal> perLot)
        {
            if (!pack.HasValue || pack.Value <= 0m) return NoPackMessage;
            if (perLot == null || perLot.Count == 0 || perLot.Values.Any(q => q <= 0m)) return "Số lượng theo LOT của thùng ghép không hợp lệ.";
            decimal total = perLot.Values.Sum();
            if (total > pack.Value)
                return "Tổng số lượng ghép " + Fmt(total) + " vượt quy cách đóng gói " + Fmt(pack.Value) + ".";
            return null;
        }

        private static string Fmt(decimal v) { return v.ToString("0.######", CultureInfo.InvariantCulture); }
    }
}
