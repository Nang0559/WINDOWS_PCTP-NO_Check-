using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Một dòng linh kiện của phiếu yêu cầu còn phải cấp.</summary>
    public sealed class ComponentLotDemand
    {
        public long DemandLineId;
        public string PartNo = string.Empty;
        public decimal Outstanding;
    }

    /// <summary>Một thùng còn hàng tại 20-PART (một dòng của MES.usp_FVN_ComponentHU_ListIssueCandidates).</summary>
    public sealed class ComponentLotCarton
    {
        public string PartNo = string.Empty;
        public string QrPayload = string.Empty;
        public string ContainerCode = string.Empty;
        public string LotNo = string.Empty;
        public long MaterialLotId;
        public decimal PartRemainingQty;
        /// <summary>Tồn khả dụng của cả LOT tại PART; null = CSDL chưa trả cột này (chưa chạy migration 232).</summary>
        public decimal? LotAvailableQty;
        /// <summary>Phần của LOT đang giữ cho tem ghép FVNG còn mở (migration 235). Không được lấy lẻ, nhưng FIFO của CSDL vẫn tính nó là tồn khả dụng.</summary>
        public decimal LotHeldQty;
        public bool CanSplit;
        /// <summary>Chỉ để thông tin (mã có bật EnforceFifo hay không). Ghép LOT TỰ ĐỘNG luôn theo FIFO, không phụ thuộc cờ này (giống ghép LOT khi giao thành phẩm).</summary>
        public bool EnforceFifo = true;
    }

    public sealed class ComponentLotPick
    {
        public long DemandLineId;
        public string PartNo = string.Empty;
        public string QrPayload = string.Empty;
        public string ContainerCode = string.Empty;
        public string LotNo = string.Empty;
        public long MaterialLotId;
        public decimal CartonQty;
        public decimal Qty;
        public bool NeedsSplit;
    }

    public sealed class ComponentLotLinePlan
    {
        public long DemandLineId;
        public string PartNo = string.Empty;
        public decimal Required;
        public readonly List<ComponentLotPick> Picks = new List<ComponentLotPick>();
        public string Warning = string.Empty;

        public decimal Planned { get { return Picks.Sum(x => x.Qty); } }
        public decimal Shortage { get { return Math.Max(0M, Required - Planned); } }
        public string LotChain
        {
            get { return ComponentLotAllocationPlanner.BuildLotChain(Picks.Select(x => new KeyValuePair<string, decimal>(x.LotNo, x.Qty))); }
        }
    }

    /// <summary>
    /// FIFO khi XUẤT / CẬP NHẬT KHO linh kiện: chỉ buộc với mã được thiết lập EnforceFifo = 1 (màn "Cấu hình FIFO"),
    /// giống giao thành phẩm. Mã chưa có cấu hình không bị buộc. (Ghép LOT TỰ ĐỘNG vẫn luôn theo FIFO, xem ComponentLotAllocationPlanner.)
    /// Khóa FIFO (migration 241): ngày trong mã LOT (yyMMdd), rồi LotNo, giống giao thành phẩm; thứ tự do CSDL trả về.
    /// </summary>
    public static class ComponentFifoPolicy
    {
        /// <summary>Các dòng ứng viên của đúng những thùng đang xét; không thùng nào có trong danh sách thì trả cả danh sách (an toàn hơn).</summary>
        public static IList<T> RowsFor<T>(IList<T> candidates, Func<T, string> qrOf, IEnumerable<string> cartonQrs)
        {
            if (cartonQrs == null) return candidates;
            var wanted = new HashSet<string>(cartonQrs, StringComparer.OrdinalIgnoreCase);
            List<T> matched = candidates.Where(x => wanted.Contains(qrOf(x) ?? string.Empty)).ToList();
            return matched.Count > 0 ? matched : candidates;
        }

        /// <param name="columnPresent">CSDL có trả cột EnforceFifo (từ migration 232).</param>
        /// <param name="flags">Giá trị EnforceFifo của các dòng ứng viên (null = chưa cấu hình).</param>
        public static bool IsEnforced(bool columnPresent, IEnumerable<bool?> flags)
        {
            // CSDL cũ (trước 232) không có cột: SQL vẫn luôn chặn FIFO nên giữ quy tắc cũ.
            if (!columnPresent) return true;
            if (flags == null) return false;
            return flags.Any(f => f.HasValue && f.Value);
        }
    }

    /// <summary>
    /// Ghép LOT tự động cho linh kiện theo phiếu yêu cầu sản xuất (tương tự "Ghép LOT" khi giao thành phẩm): lấy dần các thùng
    /// theo thứ tự FIFO đến khi đủ số lượng còn thiếu; thùng cuối lấy đúng phần còn thiếu (tách tem nếu thùng còn nguyên).
    /// Thuần logic, không đọc/ghi CSDL.
    /// </summary>
    public static class ComponentLotAllocationPlanner
    {
        /// <param name="demands">Các dòng còn phải cấp, theo thứ tự ưu tiên.</param>
        /// <param name="cartonsInFifoOrder">Thùng còn hàng, đã sắp FIFO (giữ nguyên thứ tự CSDL trả về).</param>
        /// <param name="queuedCartonQrs">Thùng đã quét vào hàng chờ xuất (không lấy lại).</param>
        /// <param name="queuedQtyByLot">Số lượng đang chờ xuất theo MaterialLotId (CSDL chưa trừ).</param>
        public static List<ComponentLotLinePlan> Plan(IEnumerable<ComponentLotDemand> demands,
            IList<ComponentLotCarton> cartonsInFifoOrder,
            IEnumerable<string> queuedCartonQrs = null,
            IDictionary<long, decimal> queuedQtyByLot = null)
        {
            if (demands == null) throw new ArgumentNullException("demands");
            if (cartonsInFifoOrder == null) throw new ArgumentNullException("cartonsInFifoOrder");

            var used = new HashSet<string>(queuedCartonQrs ?? Enumerable.Empty<string>(), StringComparer.OrdinalIgnoreCase);
            var cartonLeft = new Dictionary<string, decimal>(StringComparer.OrdinalIgnoreCase);
            var lotLeft = new Dictionary<long, decimal>();      // lấy được: tồn LOT trừ hàng chờ trừ phần tem ghép đang giữ
            var lotGross = new Dictionary<long, decimal>();     // tồn LOT mà FIFO của CSDL nhìn thấy (chưa trừ phần tem ghép giữ)
            foreach (ComponentLotCarton c in cartonsInFifoOrder)
            {
                cartonLeft[c.QrPayload] = c.PartRemainingQty;
                if (!c.LotAvailableQty.HasValue || lotLeft.ContainsKey(c.MaterialLotId)) continue;
                decimal queued = 0M;
                if (queuedQtyByLot != null) queuedQtyByLot.TryGetValue(c.MaterialLotId, out queued);
                lotLeft[c.MaterialLotId] = Math.Max(0M, c.LotAvailableQty.Value - queued - Math.Max(0M, c.LotHeldQty));
                lotGross[c.MaterialLotId] = Math.Max(0M, c.LotAvailableQty.Value - queued);
            }

            var result = new List<ComponentLotLinePlan>();
            foreach (ComponentLotDemand demand in demands)
            {
                if (demand == null || demand.Outstanding <= 0M) continue;
                var line = new ComponentLotLinePlan { DemandLineId = demand.DemandLineId, PartNo = demand.PartNo, Required = demand.Outstanding };
                result.Add(line);

                decimal need = demand.Outstanding;
                ComponentLotCarton previous = null;
                foreach (ComponentLotCarton carton in cartonsInFifoOrder.Where(x => Same(x.PartNo, demand.PartNo)))
                {
                    if (need <= 0M) break;

                    // FIFO bắt buộc: sang LOT mới khi LOT trước còn tồn chưa lấy được thì CSDL sẽ chặn lúc xuất => dừng và báo rõ.
                    decimal older;
                    if (previous != null && previous.MaterialLotId != carton.MaterialLotId &&
                        lotGross.TryGetValue(previous.MaterialLotId, out older) && older > 0M)
                    {
                        decimal heldOlder = Math.Max(0M, previous.LotHeldQty);
                        line.Warning = "LOT " + previous.LotNo + " còn " + Format(older) +
                            (heldOlder > 0M ? " (trong đó " + Format(Math.Min(heldOlder, older)) + " đang giữ cho tem ghép FVNG chưa xuất)" : string.Empty) +
                            " chưa lấy được qua tem thùng; FIFO không cho lấy LOT sau.";
                        break;
                    }
                    previous = carton;

                    if (used.Contains(carton.QrPayload)) continue;
                    decimal inCarton = cartonLeft[carton.QrPayload];
                    decimal inLot;
                    bool hasLot = lotLeft.TryGetValue(carton.MaterialLotId, out inLot);
                    decimal take = Math.Min(need, inCarton);
                    if (hasLot) take = Math.Min(take, inLot);
                    if (take <= 0M) continue;

                    bool needsPartial = take < inCarton;
                    if (needsPartial && (!carton.CanSplit || (hasLot && inLot < inCarton)))
                    {
                        line.Warning = "Thùng LOT " + carton.LotNo + " (" + carton.ContainerCode
                            + ") không thể tách an toàn theo số lượng cần lấy; chọn thùng khác cùng LOT hoặc tách thùng trước.";
                        continue;
                    }
                    bool split = needsPartial;
                    line.Picks.Add(new ComponentLotPick
                    {
                        DemandLineId = demand.DemandLineId,
                        PartNo = carton.PartNo,
                        QrPayload = carton.QrPayload,
                        ContainerCode = carton.ContainerCode,
                        LotNo = carton.LotNo,
                        MaterialLotId = carton.MaterialLotId,
                        CartonQty = inCarton,
                        Qty = take,
                        NeedsSplit = split
                    });
                    need -= take;
                    if (hasLot)
                    {
                        lotLeft[carton.MaterialLotId] = inLot - take;
                        decimal gross;
                        if (lotGross.TryGetValue(carton.MaterialLotId, out gross)) lotGross[carton.MaterialLotId] = Math.Max(0M, gross - take);
                    }

                    // Tách tem: phần còn lại vẫn mang QR gốc nên dòng sau dùng tiếp được. Lấy một phần không tách: QR đã nằm trong phiếu.
                    if (split) cartonLeft[carton.QrPayload] = inCarton - take;
                    else used.Add(carton.QrPayload);
                }

                if (line.Shortage > 0M && line.Warning.Length == 0)
                    line.Warning = "Tồn thùng khả dụng tại PART không đủ, thiếu " + Format(line.Shortage) + ".";
            }
            return result;
        }

        /// <summary>Chuỗi LOT ghép dạng của thành phẩm: "LOT1-SL1,LOT2-SL2" (gộp cùng LOT, giữ thứ tự lấy).</summary>
        public static string BuildLotChain(IEnumerable<KeyValuePair<string, decimal>> lotQuantities)
        {
            var order = new List<string>();
            var total = new Dictionary<string, decimal>(StringComparer.OrdinalIgnoreCase);
            foreach (KeyValuePair<string, decimal> item in lotQuantities)
            {
                if (string.IsNullOrWhiteSpace(item.Key) || item.Value <= 0M) continue;
                if (!total.ContainsKey(item.Key)) { order.Add(item.Key); total[item.Key] = 0M; }
                total[item.Key] += item.Value;
            }
            return string.Join(",", order.Select(lot => lot + "-" + Format(total[lot])));
        }

        private static string Format(decimal value)
        {
            return value.ToString("0.######", CultureInfo.InvariantCulture);
        }

        private static bool Same(string a, string b)
        {
            return string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
        }
    }
}
