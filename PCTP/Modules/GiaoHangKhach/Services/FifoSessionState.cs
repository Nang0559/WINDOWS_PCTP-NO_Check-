using PCTP.Common;
using System;
using System.Collections.Generic;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public sealed class FifoSessionState
    {
        private readonly Dictionary<string, FifoPartState> _parts = new Dictionary<string, FifoPartState>(StringComparer.OrdinalIgnoreCase);
        private readonly Dictionary<int, FifoReservation> _reservations = new Dictionary<int, FifoReservation>();

        /// <summary>
        /// true = mỗi Gear (ký tự thứ 13 của LOT) có hàng đợi FIFO riêng (YMVN).
        /// LOT gear 4 chỉ bị so với các LOT gear 4 của cùng mã hàng, gear 0 không chặn gear 4.
        /// </summary>
        public bool PerGear { get; set; }

        private static string GearOf(string lotKey)
        {
            return LotNoLayoutAmbient.GetGearCode(lotKey);
        }

        private bool SameQueue(string gearA, string gearB)
        {
            return !PerGear || string.Equals(gearA, gearB, StringComparison.OrdinalIgnoreCase);
        }

        public void Reset()
        {
            _parts.Clear();
            _reservations.Clear();
        }

        public void Initialize(string maHang, int soLuongCanGiao, IEnumerable<FifoStockLine> fifoStock)
        {
            string part = Normalize(maHang);
            if (string.IsNullOrEmpty(part)) return;

            var stock = (fifoStock ?? Enumerable.Empty<FifoStockLine>())
                .Where(x => x != null && x.AvailableQty > 0 && !string.IsNullOrEmpty(x.LotKey))
                .OrderBy(x => x.FifoRank)
                .ThenBy(x => x.LotKey, StringComparer.OrdinalIgnoreCase)
                .ToList();

            var state = new FifoPartState { ItemCode = part, NeedQty = Math.Max(soLuongCanGiao, 0) };

            // PerGear: mỗi Gear là một hàng đợi FIFO độc lập (nhu cầu tính riêng cho từng Gear).
            // Không PerGear: một hàng đợi chung như cũ.
            IEnumerable<IGrouping<string, FifoStockLine>> queues = PerGear
                ? stock.GroupBy(x => GearOf(x.LotKey), StringComparer.OrdinalIgnoreCase)
                : stock.GroupBy(x => string.Empty);

            foreach (IGrouping<string, FifoStockLine> queue in queues)
            {
                int remainingNeed = state.NeedQty;

                foreach (FifoStockLine row in queue)
                {
                    if (remainingNeed <= 0) break;
                    int allowed = Math.Min(remainingNeed, row.AvailableQty);
                    if (allowed <= 0) continue;

                    state.Lots.Add(new FifoLotState
                    {
                        LotKey = NormalizeLot(row.LotKey),
                        DisplayLot = row.DisplayLot,
                        Gear = GearOf(row.LotKey),
                        OriginalAvailableQty = row.AvailableQty,
                        RemainingAllowedQty = allowed,
                        FifoRank = row.FifoRank
                    });
                    remainingNeed -= allowed;
                }
            }

            _parts[part] = state;
        }

        public bool TryConsume(int stt, string maHang, string lot, int quantity, out string message)
        {
            message = string.Empty;
            string part = Normalize(maHang);
            if (string.IsNullOrEmpty(part) || string.IsNullOrWhiteSpace(lot) || quantity <= 0)
                return true;

            FifoPartState state;
            if (!_parts.TryGetValue(part, out state))
                return true;

            Release(stt);

            List<LotSelection> selections;
            string parseError;
            if (!TryParseLotSelections(lot, quantity, out selections, out parseError))
            {
                message = string.Format("CẢNH BÁO FIFO\n\nMã hàng: {0}\nLOT đang quét: {1}\nSố lượng: {2}\n\nLOT ghép không hợp lệ: {3}\n\nKhông thể xuất LOT này vì dữ liệu LOT không hợp lệ.", part, lot.Trim(), quantity, parseError);
                return false;
            }

            int parsedQuantity = selections.Sum(x => x.Quantity);
            if (parsedQuantity != quantity)
            {
                message = string.Format("CẢNH BÁO FIFO\n\nMã hàng: {0}\nLOT đang quét: {1}\nSố lượng: {2}\nTổng số lượng trong LOT ghép: {3}\n\nDữ liệu LOT ghép không khớp số lượng QR.", part, lot.Trim(), quantity, parsedQuantity);
                return false;
            }

            // Thứ tự thành phần trong chuỗi LOT ghép không nhất thiết theo FIFO (vd tem "LOT_MOI-8,LOT_CU-62").
            // Kiểm tra theo thứ tự FIFO của hàng đợi (LOT cũ trước) thay vì thứ tự trong chuỗi, nếu không
            // tem ghép hợp lệ về tổng (LOT cũ còn 62 + 8 ở LOT sau) bị từ chối chỉ vì vị trí trong chuỗi.
            selections = OrderByFifo(state, selections);

            var trial = state.Lots.ToDictionary(x => x.LotKey, x => x.RemainingAllowedQty, StringComparer.OrdinalIgnoreCase);
            var consumed = new List<FifoReservationLine>();

            foreach (LotSelection selection in selections)
            {
                FifoLotState allowedLot = state.Lots.FirstOrDefault(x => string.Equals(x.LotKey, selection.LotKey, StringComparison.OrdinalIgnoreCase));
                int remaining;
                string selectionGear = GearOf(selection.LotKey);
                FifoLotState required = state.Lots
                    .Where(x => trial.ContainsKey(x.LotKey) && trial[x.LotKey] > 0 && SameQueue(x.Gear, selectionGear))
                    .OrderBy(x => x.FifoRank)
                    .ThenBy(x => x.LotKey, StringComparer.OrdinalIgnoreCase)
                    .FirstOrDefault();

                if (allowedLot == null || !trial.TryGetValue(selection.LotKey, out remaining) || remaining < selection.Quantity ||
                    required == null || !string.Equals(required.LotKey, selection.LotKey, StringComparison.OrdinalIgnoreCase))
                {
                    FifoLotState firstOfQueue = state.Lots
                        .Where(x => SameQueue(x.Gear, selectionGear))
                        .OrderBy(x => x.FifoRank)
                        .ThenBy(x => x.LotKey, StringComparer.OrdinalIgnoreCase)
                        .FirstOrDefault();
                    string requiredLot = required != null
                        ? required.DisplayLot
                        : (firstOfQueue == null ? "(không còn LOT FIFO hợp lệ)" : firstOfQueue.DisplayLot);
                    if (PerGear && selectionGear.Length > 0)
                        requiredLot += " (Gear " + selectionGear + ")";
                    int allowedQty = required != null && trial.ContainsKey(required.LotKey) ? trial[required.LotKey] : 0;
                    message = string.Format("CẢNH BÁO FIFO\n\nMã hàng: {0}\nLOT đang quét: {1}\nLOT thành phần sai FIFO: {2}\nSố lượng LOT thành phần: {3}\nLOT FIFO hiện tại: {4}\nSố lượng còn được phép: {5}\n\nKhông thể xuất LOT này vì chưa đúng thứ tự FIFO.", part, lot.Trim(), selection.Lot, selection.Quantity, requiredLot, allowedQty);
                    return false;
                }

                trial[selection.LotKey] = remaining - selection.Quantity;
                consumed.Add(new FifoReservationLine { LotKey = selection.LotKey, Quantity = selection.Quantity });
            }

            foreach (FifoReservationLine line in consumed)
            {
                FifoLotState row = state.Lots.First(x => string.Equals(x.LotKey, line.LotKey, StringComparison.OrdinalIgnoreCase));
                row.RemainingAllowedQty -= line.Quantity;
            }

            _reservations[stt] = new FifoReservation { Stt = stt, ItemCode = part, Lines = consumed };
            return true;
        }

        /// <summary>
        /// Trừ vào ngân sách FIFO lượng LOT ĐÃ dùng nhưng kho chưa trừ (tem đã đọc chưa Hoàn thành, hoặc dòng
        /// phiếu đã có LOT nhưng chưa Cập nhật kho). Không kiểm tra thứ tự vì các dòng này đã được duyệt khi
        /// phát sinh; chỉ ghi nhận để lượng còn lại của từng LOT đúng khi mở lại form / khởi tạo phiên.
        /// </summary>
        public void ConsumeExisting(int stt, string maHang, string lot, int quantity)
        {
            string part = Normalize(maHang);
            if (string.IsNullOrEmpty(part) || string.IsNullOrWhiteSpace(lot) || quantity <= 0)
                return;

            FifoPartState state;
            if (!_parts.TryGetValue(part, out state))
                return;

            Release(stt);

            List<LotSelection> selections;
            string parseError;
            if (!TryParseLotSelections(lot, quantity, out selections, out parseError))
                return;

            var consumed = new List<FifoReservationLine>();
            foreach (LotSelection selection in OrderByFifo(state, selections))
            {
                FifoLotState row = state.Lots.FirstOrDefault(x => string.Equals(x.LotKey, selection.LotKey, StringComparison.OrdinalIgnoreCase));
                if (row == null) continue;

                int take = Math.Min(row.RemainingAllowedQty, selection.Quantity);
                if (take <= 0) continue;

                row.RemainingAllowedQty -= take;
                consumed.Add(new FifoReservationLine { LotKey = row.LotKey, Quantity = take });
            }

            if (consumed.Count > 0)
                _reservations[stt] = new FifoReservation { Stt = stt, ItemCode = part, Lines = consumed };
        }

        private static List<LotSelection> OrderByFifo(FifoPartState state, List<LotSelection> selections)
        {
            return selections
                .Select((selection, index) => new
                {
                    Selection = selection,
                    Index = index,
                    Lot = state.Lots.FirstOrDefault(x => string.Equals(x.LotKey, selection.LotKey, StringComparison.OrdinalIgnoreCase))
                })
                .OrderBy(x => x.Lot == null ? int.MaxValue : x.Lot.FifoRank)
                .ThenBy(x => x.Selection.LotKey, StringComparer.OrdinalIgnoreCase)
                .ThenBy(x => x.Index)
                .Select(x => x.Selection)
                .ToList();
        }

        public void Release(int stt)
        {
            FifoReservation reservation;
            if (!_reservations.TryGetValue(stt, out reservation)) return;
            foreach (FifoReservationLine line in reservation.Lines)
                Release(reservation.ItemCode, line.LotKey, line.Quantity);
            _reservations.Remove(stt);
        }

        public void Release(string maHang, string lot, int quantity)
        {
            if (quantity <= 0) return;
            FifoPartState state;
            if (!_parts.TryGetValue(Normalize(maHang), out state)) return;
            string lotKey = NormalizeLot(lot);
            FifoLotState row = state.Lots.FirstOrDefault(x => string.Equals(x.LotKey, lotKey, StringComparison.OrdinalIgnoreCase));
            if (row == null) return;
            row.RemainingAllowedQty = Math.Min(row.OriginalAvailableQty, row.RemainingAllowedQty + quantity);
        }

        public IReadOnlyList<FifoRamEntry> GetRamSnapshot()
        {
            var result = new List<FifoRamEntry>();
            foreach (FifoPartState part in _parts.Values.OrderBy(x => x.ItemCode, StringComparer.OrdinalIgnoreCase))
            {
                foreach (FifoLotState lot in part.Lots.OrderBy(x => x.FifoRank).ThenBy(x => x.LotKey, StringComparer.OrdinalIgnoreCase))
                {
                    result.Add(new FifoRamEntry
                    {
                        ItemCode = part.ItemCode,
                        NeedQty = part.NeedQty,
                        LotKey = lot.LotKey,
                        DisplayLot = lot.DisplayLot,
                        OriginalAvailableQty = lot.OriginalAvailableQty,
                        RemainingAllowedQty = lot.RemainingAllowedQty,
                        FifoRank = lot.FifoRank
                    });
                }
            }
            return result;
        }

        private static bool TryParseLotSelections(string value, int qrQuantity, out List<LotSelection> result, out string error)
        {
            result = new List<LotSelection>();
            error = string.Empty;
            if (string.IsNullOrWhiteSpace(value))
            {
                error = "LOT rỗng.";
                return false;
            }

            string[] tokens = value.Split(new[] { ',' }, StringSplitOptions.None);
            bool isCompound = tokens.Length > 1;

            foreach (string token in tokens)
            {
                string part = token.Trim();
                if (string.IsNullOrEmpty(part))
                {
                    error = "LOT ghép chứa thành phần rỗng.";
                    return false;
                }

                int separator = part.LastIndexOf('-');
                string lot;
                int lotQuantity;
                if (separator > 0 && separator < part.Length - 1 && int.TryParse(part.Substring(separator + 1).Trim(), out lotQuantity) && lotQuantity > 0)
                {
                    lot = part.Substring(0, separator).Trim();
                }
                else if (!isCompound)
                {
                    lot = part;
                    lotQuantity = qrQuantity;
                }
                else
                {
                    error = string.Format("Thành phần '{0}' phải có định dạng LOT-SỐ_LƯỢNG.", part);
                    return false;
                }

                if (string.IsNullOrEmpty(lot))
                {
                    error = string.Format("Thành phần '{0}' không có mã LOT.", part);
                    return false;
                }

                result.Add(new LotSelection { LotKey = NormalizeLot(lot), Lot = lot, Quantity = lotQuantity });
            }

            if (result.Count == 0)
            {
                error = "Không có thành phần LOT hợp lệ.";
                return false;
            }
            return true;
        }

        private static string Normalize(string value)
        {
            return (value ?? string.Empty).Trim();
        }

        public static string NormalizeLot(string value)
        {
            // Preserve the complete 20-character production LOT identity.
            // Only historical LOTs use the 13-character legacy key; truncating every new LOT to 13
            // merges different line/department LOTs and can create duplicate FIFO dictionary keys.
            return LotCodeHelper.GetSearchKey(value);
        }

        private sealed class FifoPartState
        {
            public string ItemCode { get; set; }
            public int NeedQty { get; set; }
            public List<FifoLotState> Lots { get; } = new List<FifoLotState>();
        }

        private sealed class FifoLotState
        {
            public string LotKey { get; set; }
            public string DisplayLot { get; set; }
            public string Gear { get; set; }
            public int OriginalAvailableQty { get; set; }
            public int RemainingAllowedQty { get; set; }
            public int FifoRank { get; set; }
        }

        private sealed class LotSelection
        {
            public string LotKey { get; set; }
            public string Lot { get; set; }
            public int Quantity { get; set; }
        }

        private sealed class FifoReservation
        {
            public int Stt { get; set; }
            public string ItemCode { get; set; }
            public List<FifoReservationLine> Lines { get; set; }
        }

        private sealed class FifoReservationLine
        {
            public string LotKey { get; set; }
            public int Quantity { get; set; }
        }
    }

    public sealed class FifoRamEntry
    {
        public string ItemCode { get; set; }
        public int NeedQty { get; set; }
        public string LotKey { get; set; }
        public string DisplayLot { get; set; }
        public int OriginalAvailableQty { get; set; }
        public int RemainingAllowedQty { get; set; }
        public int FifoRank { get; set; }
    }

    public sealed class FifoStockLine
    {
        public string LotKey { get; set; }
        public string DisplayLot { get; set; }
        public int AvailableQty { get; set; }
        public int FifoRank { get; set; }
    }
}