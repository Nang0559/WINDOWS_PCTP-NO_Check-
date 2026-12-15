using PCTP.Common;
using PCTP.Modules.BaoCao.Application.Contracts;
using PCTP.Modules.BaoCao.Application.Contracts.Queries;
using PCTP.Modules.BaoCao.Infrastructure.Queries;
using PCTP.Modules.BaoCao.Infrastructure.Repositories;
using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace PCTP.Modules.BaoCao.UI
{
    /// <summary>
    /// Dựng LotTraceTimelineBuilder với các nguồn dữ liệu mặc định (giao hàng, sản xuất, lịch sử kho).
    /// Các form ngoài BaoCao (vd. FormDoiChieuPhieuGiao) dùng chung để khỏi lặp cách ghép nguồn.
    /// </summary>
    public static class LotTraceTimelineBuilderFactory
    {
        public static LotTraceTimelineBuilder CreateDefault()
        {
            var delivery = new DeliveryTraceReadService();
            var bom = new ComponentBomTraceRepository();
            return new LotTraceTimelineBuilder(
                delivery,
                delivery,
                new ProductionLotTraceRepository(),
                new StockHistoryQueryService(),
                bom,
                new ComponentLotLifecycleRepository(),
                new ComponentLotReconciliationRepository())
                .WithReplacementSource(new ComponentLotReplacementRepository())
                // Khóa tra cứu chính xác theo MaterialLotId (migration 095) + công đoạn MES; không có thì quay về khóa theo chuỗi LOT.
                .WithKeyedSources(new DeliveryLotKeyRepository(), bom, new ProductionOperationRepository());
        }
    }

    public sealed class TraceTimelineResult
    {
        public List<TraceTimelineNode> Nodes = new List<TraceTimelineNode>();
        public int LotCount;
        public int DeliveryCount;
        public string Summary;
    }

    /// <summary>
    /// Dựng timeline truy vết dùng chung cho 2 màn hình:
    ///  - Truy vết NGƯỢC: phiếu giao hàng -> tách LOT ghép (LOT1-SL1,LOT2-SL2...) -> sản xuất + lịch sử kho của TỪNG LOT.
    ///  - Truy vết XUÔI : LOT sản xuất / lịch sử kho -> sản xuất + lịch sử kho -> các phiếu giao hàng chứa LOT đó.
    /// Khóa tra cứu luôn là từng LotNo (20 ký tự đầu, hoặc 13 ký tự với LOT chuẩn cũ), không dùng chuỗi LOT ghép.
    /// Read-only.
    /// </summary>
    public sealed class LotTraceTimelineBuilder
    {
        private sealed class LotRef
        {
            public string LotNo;
            public decimal? Quantity;
            public int Index;
            public int Total;
            /// <summary>Dòng phân bổ gốc trên phiếu giao (truy vết ngược). Giữ lại để mỗi lần xuất hiện của LOT có số lượng riêng.</summary>
            public DeliveryLotTraceRow Allocation;
            /// <summary>Khóa chính xác từ FVN_LUUPHIEUGIAOHANG_Lot (chỉ khi RESOLVED); null = tra theo chuỗi LOT như trước.</summary>
            public long? MaterialLotId;
            public string SiteCode;
            public string ResolveStatus;
            /// <summary>Inventory Part nhà máy thật của LOT (chi tiết 095/119); null nếu chưa resolve.</summary>
            public string PartNo;
        }

        private readonly IQrTraceQuery _qrQuery;
        private readonly ILotTraceQuery _lotQuery;
        private readonly IProductionLotTraceQuery _productionQuery;
        private readonly IStockHistoryQuery _stockQuery;
        private readonly IComponentBomTraceQuery _bomQuery;
        private readonly IComponentLotLifecycleQuery _lifecycleQuery;
        private readonly IComponentLotReconciliationQuery _reconciliationQuery;
        private IDeliveryLotKeyQuery _lotKeyQuery;
        private IComponentBomTraceByIdQuery _bomByIdQuery;
        private IProductionOperationQuery _operationQuery;
        private IComponentLotReplacementQuery _replacementQuery;

        public LotTraceTimelineBuilder(
            IQrTraceQuery qrQuery,
            ILotTraceQuery lotQuery,
            IProductionLotTraceQuery productionQuery,
            IStockHistoryQuery stockQuery)
            : this(qrQuery, lotQuery, productionQuery, stockQuery, null)
        {
        }

        /// <param name="bomQuery">Nguồn LOT linh kiện theo cây BOM; null = timeline không có phần linh kiện.</param>
        public LotTraceTimelineBuilder(
            IQrTraceQuery qrQuery,
            ILotTraceQuery lotQuery,
            IProductionLotTraceQuery productionQuery,
            IStockHistoryQuery stockQuery,
            IComponentBomTraceQuery bomQuery)
            : this(qrQuery, lotQuery, productionQuery, stockQuery, bomQuery, null)
        {
        }

        /// <param name="lifecycleQuery">Nguồn nhập kho / xuất ra SX của LOT linh kiện trong cây BOM; null = không có node vòng đời kho linh kiện.</param>
        public LotTraceTimelineBuilder(
            IQrTraceQuery qrQuery,
            ILotTraceQuery lotQuery,
            IProductionLotTraceQuery productionQuery,
            IStockHistoryQuery stockQuery,
            IComponentBomTraceQuery bomQuery,
            IComponentLotLifecycleQuery lifecycleQuery)
            : this(qrQuery, lotQuery, productionQuery, stockQuery, bomQuery, lifecycleQuery, null)
        {
        }

        /// <param name="reconciliationQuery">Nguồn hoàn trả / loại bỏ theo LOT; null = số dư chỉ là SX − giao (số tham chiếu).</param>
        public LotTraceTimelineBuilder(
            IQrTraceQuery qrQuery,
            ILotTraceQuery lotQuery,
            IProductionLotTraceQuery productionQuery,
            IStockHistoryQuery stockQuery,
            IComponentBomTraceQuery bomQuery,
            IComponentLotLifecycleQuery lifecycleQuery,
            IComponentLotReconciliationQuery reconciliationQuery)
        {
            if (qrQuery == null) throw new ArgumentNullException("qrQuery");
            if (lotQuery == null) throw new ArgumentNullException("lotQuery");
            if (productionQuery == null) throw new ArgumentNullException("productionQuery");
            if (stockQuery == null) throw new ArgumentNullException("stockQuery");
            _qrQuery = qrQuery;
            _lotQuery = lotQuery;
            _productionQuery = productionQuery;
            _stockQuery = stockQuery;
            _bomQuery = bomQuery;
            _lifecycleQuery = lifecycleQuery;
            _reconciliationQuery = reconciliationQuery;
        }

        /// <summary>
        /// Nguồn tra cứu theo khóa chính xác: LOT đã resolve MaterialLotId của dòng phiếu giao (migration 095), cây BOM theo MaterialLotId
        /// và các công đoạn MES. Mỗi nguồn có thể null; thiếu thì builder quay về khóa theo chuỗi LOT.
        /// </summary>
        public LotTraceTimelineBuilder WithKeyedSources(
            IDeliveryLotKeyQuery lotKeyQuery, IComponentBomTraceByIdQuery bomByIdQuery, IProductionOperationQuery operationQuery)
        {
            _lotKeyQuery = lotKeyQuery;
            _bomByIdQuery = bomByIdQuery;
            _operationQuery = operationQuery;
            return this;
        }

        /// <summary>Nguồn liên kết giao bù theo ticket + part, không tạo quan hệ chéo giữa các LOT.</summary>
        public LotTraceTimelineBuilder WithReplacementSource(IComponentLotReplacementQuery replacementQuery)
        {
            _replacementQuery = replacementQuery;
            return this;
        }

        /// <summary>
        /// Gắn MaterialLotId đã resolve (FVN_LUUPHIEUGIAOHANG_Lot) vào từng LOT của phiếu. Mỗi dòng chi tiết chỉ được dùng một lần;
        /// khớp theo khóa LOT (và số lượng khi LOT lặp). Không khớp được dòng nào thì để nguyên khóa theo chuỗi LOT.
        /// </summary>
        private async Task ApplyResolvedKeysAsync(DeliveryTraceRow row, IList<LotRef> lots, CancellationToken ct)
        {
            if (_lotKeyQuery == null || row == null || !row.DeliveryRowId.HasValue || string.IsNullOrWhiteSpace(row.SiteCode)) return;
            IReadOnlyList<DeliveryLotKeyRow> keys;
            try { keys = await _lotKeyQuery.GetAsync(row.SiteCode, row.DeliveryRowId.Value, ct); }
            catch (OperationCanceledException) { throw; }
            catch (Exception) { return; }
            if (keys == null || keys.Count == 0) return;

            var used = new HashSet<int>();
            foreach (LotRef lot in lots)
            {
                DeliveryLotKeyRow match = keys
                    .Where(k => !used.Contains(k.LotSeq) && LotCodeHelper.AreLotKeysEquivalent(k.LotNo, lot.LotNo)
                        && (!lot.Quantity.HasValue || !k.Quantity.HasValue || lot.Quantity.Value == k.Quantity.Value))
                    .OrderBy(k => k.LotSeq).FirstOrDefault();
                if (match == null) continue;
                used.Add(match.LotSeq);
                lot.SiteCode = row.SiteCode;
                lot.ResolveStatus = match.ResolveStatus;
                if (!string.IsNullOrWhiteSpace(match.PartNo)) lot.PartNo = match.PartNo;
                if (string.Equals(match.ResolveStatus, "RESOLVED", StringComparison.OrdinalIgnoreCase) && match.MaterialLotId.HasValue)
                    lot.MaterialLotId = match.MaterialLotId;
            }
        }

        /// <summary>Truy vết ngược: từ 1 dòng giao hàng.</summary>
        public async Task<TraceTimelineResult> BuildForDeliveryAsync(DeliveryTraceRow row, CancellationToken ct)
        {
            if (row == null) throw new ArgumentNullException("row");
            var result = new TraceTimelineResult();

            IReadOnlyList<DeliveryLotTraceRow> allocations = await _qrQuery.GetLotsAsync(row.DeliveryKey, row.QRCode, ct);
            var parts = (allocations ?? new List<DeliveryLotTraceRow>()).Where(x => x != null).ToList();

            var valid = new List<LotRef>();
            foreach (DeliveryLotTraceRow a in parts)
            {
                if (!string.IsNullOrWhiteSpace(a.ParseError) || string.IsNullOrWhiteSpace(a.LotNo)) continue;
                valid.Add(new LotRef { LotNo = a.LotNo, Quantity = a.Quantity > 0 ? (decimal?)a.Quantity : null, Allocation = a });
            }
            for (int i = 0; i < valid.Count; i++) { valid[i].Index = i + 1; valid[i].Total = valid.Count; }
            await ApplyResolvedKeysAsync(row, valid, ct);

            result.Nodes.Add(TraceTimelineNode.ForDelivery(row, valid.Count));
            if (TraceTimelineOrdering.AssessQrLink(row.QRCode, row.QrLotNo, valid.Select(x => x.LotNo), LotCodeHelper.AreLotKeysEquivalent)
                == TraceTimelineOrdering.QrLinkMismatch)
                result.Nodes.Add(TraceTimelineNode.QrLinkUncertain(row));
            foreach (DeliveryLotTraceRow a in parts.Where(x => !string.IsNullOrWhiteSpace(x.ParseError)))
                result.Nodes.Add(TraceTimelineNode.InvalidLot(row, a.LotNo, a.ParseError));

            // Mỗi dòng phân bổ một node, dùng đúng dòng của nó: cùng một LOT có thể lặp trong LOT ghép với số lượng khác nhau
            // (trước đây First(...) theo LotNo khiến mọi lần lặp lấy số lượng của dòng đầu).
            foreach (LotRef lot in valid)
                result.Nodes.Add(TraceTimelineNode.ForDeliveryLot(row, lot.Allocation, lot.Index, lot.Total));

            // Bằng chứng sản xuất / kho chỉ tra một lần cho mỗi LOT; số lượng dùng cho cảnh báo thiếu dữ liệu là tổng các lần lặp.
            var distinctLots = valid
                .GroupBy(x => LotCodeHelper.GetSearchKey(x.LotNo), StringComparer.OrdinalIgnoreCase)
                .Select(g => new LotRef
                {
                    LotNo = g.First().LotNo,
                    Quantity = TraceTimelineOrdering.SumPositive(g.Select(x => x.Quantity)),
                    Index = g.First().Index,
                    Total = g.First().Total,
                    // Cùng khóa LOT nhưng resolve ra các MaterialLotId khác nhau là bất thường: bỏ khóa, quay về tra theo chuỗi LOT.
                    MaterialLotId = g.Select(x => x.MaterialLotId).Where(x => x.HasValue).Distinct().Count() == 1
                        ? g.Select(x => x.MaterialLotId).First(x => x.HasValue) : null,
                    SiteCode = g.Select(x => x.SiteCode).FirstOrDefault(x => !string.IsNullOrWhiteSpace(x)),
                    ResolveStatus = g.Select(x => x.ResolveStatus).FirstOrDefault(x => !string.IsNullOrWhiteSpace(x)),
                    PartNo = g.Select(x => x.PartNo).FirstOrDefault(x => !string.IsNullOrWhiteSpace(x))
                }).ToList();
            // Mã dùng để lọc sản xuất / STOCKTP / lịch sử kho / hoàn trả phải là mã NHÀ MÁY thật, không phải MAHANG (mã khách ở luồng 119).
            string evidencePart = TraceTimelineOrdering.ResolveFactoryPart(
                distinctLots.Select(x => x.PartNo), row.FactoryPartNo, row.PartNo);
            await AddLotEvidenceAsync(result.Nodes, distinctLots, evidencePart, row.QRCode, row.CustomerName, row.DocumentNo, ct);

            result.LotCount = valid.Count;
            result.DeliveryCount = 1;
            Finish(result, "Truy vết ngược: " + valid.Count + " LOT trong LOT ghép");
            return result;
        }

        private static List<DeliveryLotTraceRow> ParseAllocations(DeliveryTraceRow d)
        {
            var list = new List<DeliveryLotTraceRow>();
            if (d == null || string.IsNullOrWhiteSpace(d.LotNoRaw)) return list;
            foreach (LotAllocation part in LotCodeHelper.ParseCompositeLotTolerant(d.LotNoRaw, d.Quantity))
            {
                list.Add(new DeliveryLotTraceRow
                {
                    DeliveryKey = d.DeliveryKey,
                    QRCode = string.Empty,
                    LotNo = part.LotNo,
                    Quantity = part.HasQuantity ? part.Quantity : 0m,
                    ParseError = part.Error
                });
            }
            return list;
        }

        /// <summary>Truy vết xuôi: từ 1 LOT (hoặc LOT ghép nhập tay) + mã hàng.</summary>
        public async Task<TraceTimelineResult> BuildForLotAsync(
            string lotInput, string partNo, DateTime? deliveryFrom, DateTime? deliveryTo, CancellationToken ct)
        {
            var result = new TraceTimelineResult();
            var requested = new List<LotRef>();
            foreach (LotAllocation p in LotCodeHelper.ParseCompositeLotTolerant(lotInput, null))
            {
                if (!p.IsValid) continue;
                string key = LotCodeHelper.GetSearchKey(p.LotNo);
                if (requested.Any(x => string.Equals(x.LotNo, key, StringComparison.OrdinalIgnoreCase))) continue;
                requested.Add(new LotRef { LotNo = key, Quantity = p.HasQuantity ? (decimal?)p.Quantity : null });
            }
            for (int i = 0; i < requested.Count; i++) { requested[i].Index = i + 1; requested[i].Total = requested.Count; }
            if (requested.Count == 0)
            {
                result.Summary = "Không nhận diện được LOT để truy vết.";
                return result;
            }

            // Sản xuất + lịch sử kho của (các) LOT đang tra cứu.
            await AddLotEvidenceAsync(result.Nodes, requested, partNo, null, null, null, ct);

            // Các phiếu giao chứa LOT: mỗi phiếu chỉ 1 lần (kết quả có thể nhân theo số lần đọc QR).
            IReadOnlyList<DeliveryTraceRow> hits = await _lotQuery.SearchAsync(
                string.Join(",", requested.Select(x => x.LotNo)), partNo, null, deliveryFrom, deliveryTo, ct);
            var deliveries = (hits ?? new List<DeliveryTraceRow>())
                .Where(x => x != null)
                .GroupBy(x => x.DeliveryKey ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                .Select(g => g.First())
                .ToList();

            foreach (DeliveryTraceRow d in deliveries)
            {
                ct.ThrowIfCancellationRequested();
                // LOT ghép đã có sẵn trong d.LotNoRaw (cùng cách tách với GetLotsAsync): không truy vấn lại DB cho từng phiếu.
                IReadOnlyList<DeliveryLotTraceRow> allocations = ParseAllocations(d);
                var all = (allocations ?? new List<DeliveryLotTraceRow>())
                    .Where(x => x != null && string.IsNullOrWhiteSpace(x.ParseError) && !string.IsNullOrWhiteSpace(x.LotNo)).ToList();
                var mine = all.Where(x => requested.Any(r => LotCodeHelper.AreLotKeysEquivalent(x.LotNo, r.LotNo))).ToList();

                TraceTimelineNode delivery = TraceTimelineNode.ForDelivery(d, all.Count);
                if (all.Count > 1)
                    delivery.Note += Environment.NewLine + Environment.NewLine + "Các LOT trong cùng phiếu giao: " +
                        string.Join(", ", all.Select(x => x.LotNo + " (SL " + x.Quantity.ToString("N0") + ")"));
                result.Nodes.Add(delivery);

                for (int i = 0; i < mine.Count; i++)
                {
                    int idx = all.IndexOf(mine[i]) + 1;
                    result.Nodes.Add(TraceTimelineNode.ForDeliveryLot(d, mine[i], idx, all.Count));
                }
            }

            result.LotCount = requested.Count;
            result.DeliveryCount = deliveries.Count;
            Finish(result, "Truy vết xuôi: " + requested.Count + " LOT → " + deliveries.Count + " phiếu giao");
            return result;
        }

        /// <summary>Sản xuất + lịch sử kho cho TẤT CẢ LOT của LOT ghép (1 lần gọi sp_GetStockHistory cho cả nhóm).</summary>
        private async Task AddLotEvidenceAsync(
            List<TraceTimelineNode> nodes, IList<LotRef> lots, string partNo,
            string qr, string customer, string document, CancellationToken ct)
        {
            if (lots == null || lots.Count == 0) return;

            var balanceInputs = new List<BalanceInput>();
            foreach (LotRef lot in lots)
            {
                ct.ThrowIfCancellationRequested();
                IReadOnlyList<ProductionLotTraceRow> production = await _productionQuery.FindByLotAsync(lot.LotNo, partNo, ct);
                bool hasStocktp = production != null && production.Count > 0;
                if (hasStocktp)
                {
                    foreach (ProductionLotTraceRow p in production)
                    {
                        nodes.Add(TraceTimelineNode.ForProduction(lot.LotNo, partNo, p, qr, customer, document));
                        // Nhập kho thành phẩm là một node riêng (trước đây chỉ nằm trong Subtitle của node Sản xuất).
                        if (p.ReceivedDate.HasValue)
                            nodes.Add(TraceTimelineNode.ForFinishedGoodsReceipt(lot.LotNo, p, qr, customer, document));
                    }
                }

                DateTime bomTime = (hasStocktp && production[0].ProductionDate.HasValue)
                    ? production[0].ProductionDate.Value : DateTime.MinValue;
                MesProductionInfo mes = await AddComponentEvidenceAsync(nodes, lot.LotNo, partNo, bomTime, qr, customer, document, ct, lot);

                // Chỉ báo "Thiếu dữ liệu sản xuất" khi CẢ HAI nguồn (STOCKTP và MES) đều không có LOT.
                if (!hasStocktp && mes == null)
                    nodes.Add(TraceTimelineNode.MissingProduction(lot.LotNo, partNo, lot.Quantity, qr, customer, document));
                if (hasStocktp && mes != null)
                    AddProductionReconciliation(nodes, lot.LotNo, partNo, production, mes, bomTime);

                RecordBalanceInput(balanceInputs, lot.LotNo, production, mes);
            }

            // Số dư: MỘT lần đọc phiếu giao + MỘT lần đọc hoàn trả / loại bỏ cho cả nhóm LOT (không còn truy vấn riêng từng LOT).
            await AddLotBalancesAsync(nodes, balanceInputs, partNo, ct);

            var criteria = new HistorySearchCriteria
            {
                LotNos = lots.Select(x => x.LotNo).ToList(),
                PartNo = string.IsNullOrWhiteSpace(partNo) ? null : partNo.Trim(),
                From = null,
                To = null
            };
            IReadOnlyList<ItemHistoryRow> history = await _stockQuery.SearchAsync(criteria, ct);
            var rows = (history ?? new List<ItemHistoryRow>()).Where(x => x != null).ToList();

            foreach (LotRef lot in lots)
            {
                int matched = 0;
                foreach (ItemHistoryRow item in rows)
                {
                    if (!LotCodeHelper.AreLotKeysEquivalent(item.LotNo, lot.LotNo)) continue;
                    nodes.Add(TraceTimelineNode.ForStock(item, lot.LotNo, customer, document));
                    // Sự kiện phiếu hàng lỗi không phải giao dịch kho: không được che cảnh báo "Thiếu lịch sử kho".
                    if (!item.IsDefectTicketEvent) matched++;
                }
                if (matched == 0)
                    nodes.Add(TraceTimelineNode.MissingStockHistory(lot.LotNo, partNo, lot.Quantity, qr, customer, document));
            }
        }

        private sealed class MesProductionInfo
        {
            public DateTime? At;
            public decimal? Good;
            public decimal? Ng;
        }

        /// <summary>
        /// Số liệu sản xuất theo MES; khác nhau về ngày (&gt; 1 ngày) hoặc số lượng (không khớp SL đạt, cũng không khớp đạt + NG)
        /// so với STOCKTP thì thêm cảnh báo. Ca đêm qua nửa đêm lệch 1 ngày là bình thường nên không báo.
        /// </summary>
        private static void AddProductionReconciliation(
            List<TraceTimelineNode> nodes, string lotNo, string partNo,
            IReadOnlyList<ProductionLotTraceRow> production, MesProductionInfo mes, DateTime sortTime)
        {
            var problems = new List<string>();
            DateTime? stDate = production[0].ProductionDate;
            if (stDate.HasValue && mes.At.HasValue && Math.Abs((stDate.Value.Date - mes.At.Value.Date).TotalDays) > 1)
                problems.Add("ngày SX STOCKTP " + stDate.Value.ToString("dd/MM/yyyy") + " ≠ MES " + mes.At.Value.ToString("dd/MM/yyyy"));

            decimal? stQty = TraceTimelineOrdering.SumPositive(production.Select(x => x.ProducedQty));
            if (stQty.HasValue && mes.Good.HasValue)
            {
                bool matchGood = Math.Abs(stQty.Value - mes.Good.Value) < 0.0001m;
                bool matchTotal = mes.Ng.HasValue && Math.Abs(stQty.Value - (mes.Good.Value + mes.Ng.Value)) < 0.0001m;
                if (!matchGood && !matchTotal)
                    problems.Add("SL SX STOCKTP " + stQty.Value.ToString("N0") + " ≠ MES đạt " + mes.Good.Value.ToString("N0") +
                        (mes.Ng.HasValue ? " / NG " + mes.Ng.Value.ToString("N0") : string.Empty));
            }

            if (problems.Count > 0)
                nodes.Add(TraceTimelineNode.ProductionMismatch(lotNo, partNo, string.Join("; ", problems), sortTime));
        }

        private sealed class BalanceInput
        {
            public string LotNo;
            public decimal? Produced;
            public string Source;
        }

        private static void RecordBalanceInput(
            List<BalanceInput> inputs, string lotNo, IReadOnlyList<ProductionLotTraceRow> production, MesProductionInfo mes)
        {
            // LOT lặp trong LOT ghép chỉ cần một node số dư (số dư là của cả LOT, không phải của từng dòng phân bổ).
            if (inputs.Any(x => string.Equals(x.LotNo, lotNo, StringComparison.OrdinalIgnoreCase))) return;
            var input = new BalanceInput { LotNo = lotNo };
            if (mes != null && mes.Good.HasValue) { input.Produced = mes.Good; input.Source = "MES.FVN_ProductionLot"; }
            else
            {
                input.Produced = production == null ? null : TraceTimelineOrdering.SumPositive(production.Select(x => x.ProducedQty));
                input.Source = "MES.vw_FVN_FgLotRegister";
            }
            inputs.Add(input);
        }

        /// <summary>Số lượng đã giao theo từng LOT, đọc phiếu giao một lần cho cả nhóm (chia lô nhỏ để không tạo quá nhiều LIKE).</summary>
        private async Task<Dictionary<string, KeyValuePair<decimal, int>>> ReadDeliveredAsync(
            IList<BalanceInput> inputs, string partNo, CancellationToken ct)
        {
            const int chunk = 25;
            var result = new Dictionary<string, KeyValuePair<decimal, int>>(StringComparer.OrdinalIgnoreCase);
            for (int offset = 0; offset < inputs.Count; offset += chunk)
            {
                ct.ThrowIfCancellationRequested();
                List<BalanceInput> part = inputs.Skip(offset).Take(chunk).ToList();
                string keys = string.Join(",", part.Select(x => LotCodeHelper.GetSearchKey(x.LotNo)));
                // Không lọc mã hàng trong SQL (MAHANG có thể là mã khách); lọc theo mã nhà máy trong bộ nhớ.
                IReadOnlyList<DeliveryTraceRow> hits = await _lotQuery.SearchAsync(keys, null, null, null, null, ct);

                // Một phiếu có thể ra nhiều dòng (nhân theo số lần đọc QR): chỉ tính mỗi phiếu một lần.
                List<DeliveryTraceRow> deliveries = (hits ?? new List<DeliveryTraceRow>())
                    .Where(x => x != null && TraceTimelineOrdering.DeliveryMatchesPart(partNo, x.FactoryPartNo, x.PartNo))
                    .GroupBy(x => x.DeliveryKey ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                    .Select(g => g.First())
                    .ToList();
                foreach (BalanceInput input in part)
                {
                    decimal delivered = 0m;
                    int count = 0;
                    foreach (DeliveryTraceRow d in deliveries)
                    {
                        decimal qty = 0m;
                        foreach (DeliveryLotTraceRow a in ParseAllocations(d))
                            if (string.IsNullOrWhiteSpace(a.ParseError) && a.Quantity > 0 && LotCodeHelper.AreLotKeysEquivalent(a.LotNo, input.LotNo))
                                qty += a.Quantity;
                        if (qty > 0) { delivered += qty; count++; }
                    }
                    result[input.LotNo] = new KeyValuePair<decimal, int>(delivered, count);
                }
            }
            return result;
        }

        /// <summary>Số dư LOT = SX − giao + khách trả − loại bỏ (khi đọc được chứng từ hoàn trả); lỗi đọc không làm hỏng timeline.</summary>
        private async Task AddLotBalancesAsync(
            List<TraceTimelineNode> nodes, IList<BalanceInput> inputs, string partNo, CancellationToken ct)
        {
            if (inputs == null || inputs.Count == 0) return;

            Dictionary<string, KeyValuePair<decimal, int>> delivered;
            try { delivered = await ReadDeliveredAsync(inputs, partNo, ct); }
            catch (OperationCanceledException) { throw; }
            catch (Exception) { return; }

            IReadOnlyDictionary<string, LotReconciliation> reconciliation = null;
            if (_reconciliationQuery != null)
            {
                try
                {
                    reconciliation = await _reconciliationQuery.GetAsync(
                        inputs.Select(x => new KeyValuePair<string, string>(partNo, LotCodeHelper.GetSearchKey(x.LotNo))).ToList(), ct);
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception) { reconciliation = null; }
            }

            foreach (BalanceInput input in inputs)
            {
                KeyValuePair<decimal, int> d;
                if (!delivered.TryGetValue(input.LotNo, out d)) d = new KeyValuePair<decimal, int>(0m, 0);
                if (!input.Produced.HasValue && d.Value == 0) continue;

                LotReconciliation rec = null;
                if (reconciliation != null)
                    reconciliation.TryGetValue(LotCodeHelper.GetSearchKey(input.LotNo), out rec);
                // Có nguồn nhưng LOT không có chứng từ nào => rec vẫn có (0 / 0): đối soát được, kết quả là "không có hoàn trả".
                nodes.Add(TraceTimelineNode.LotBalance(input.LotNo, partNo, input.Produced, d.Key, d.Value, input.Source, rec));
            }
        }

        /// <summary>
        /// LOT linh kiện đã tiêu hao cho LOT thành phẩm, đúng cấu trúc cây BOM (cha trước con), kèm vòng đời kho của từng LOT
        /// (nhập kho, xuất ra SX, hoàn trả) và số liệu sản xuất MES. Các node cây BOM nằm dưới một node đầu nhóm để UI mở / thu gọn.
        /// Lỗi đọc BOM không làm hỏng timeline: chỉ thêm một node cảnh báo thiếu bằng chứng.
        /// Trả về số liệu sản xuất MES của LOT (null nếu MES không có bản ghi hoặc không có quyền xem).
        /// </summary>
        private async Task<MesProductionInfo> AddComponentEvidenceAsync(
            List<TraceTimelineNode> nodes, string lotNo, string partNo, DateTime sortTime,
            string qr, string customer, string document, CancellationToken ct, LotRef keyed = null)
        {
            if (_bomQuery == null) return null;

            IReadOnlyList<ComponentBomTraceResult> traces;
            try
            {
                traces = null;
                // Khóa chính xác: MaterialLotId đã resolve lúc lưu phiếu, không LIKE theo chuỗi LOT (mơ hồ giữa Site / mã hàng / chuẩn 13-20 ký tự).
                if (keyed != null && keyed.MaterialLotId.HasValue && _bomByIdQuery != null && !string.IsNullOrWhiteSpace(keyed.SiteCode))
                {
                    ComponentBomTraceResult exact = await _bomByIdQuery.GetByMaterialLotIdAsync(keyed.SiteCode, keyed.MaterialLotId.Value, ct);
                    if (exact != null) traces = new List<ComponentBomTraceResult> { exact };
                }
                else if (keyed != null && !string.IsNullOrWhiteSpace(keyed.ResolveStatus)
                    && !string.Equals(keyed.ResolveStatus, "RESOLVED", StringComparison.OrdinalIgnoreCase))
                {
                    nodes.Add(TraceTimelineNode.MissingBom(lotNo, partNo, keyed.SiteCode, "LOT phiếu giao chưa resolve sang MES (" + keyed.ResolveStatus + ")",
                        "Khi lưu phiếu, LOT này không xác định được đúng một MaterialLotId (" + keyed.ResolveStatus +
                        "). Dưới đây tra theo chuỗi LOT và có thể có nhiều ứng viên; chạy lại MES.usp_FVN_DeliveryLot_Resolve sau khi sửa dữ liệu LOT.", sortTime));
                }
                if (traces == null)
                    traces = await _bomQuery.GetByFinishedLotAsync(lotNo, partNo, ct);
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex)
            {
                nodes.Add(TraceTimelineNode.MissingBom(lotNo, partNo, null, "Không đọc được dữ liệu BOM",
                    "Lỗi truy vấn linh kiện theo BOM: " + ex.Message, sortTime));
                return null;
            }

            MesProductionInfo mes = null;
            foreach (ComponentBomTraceResult t in (traces ?? new List<ComponentBomTraceResult>()).Where(x => x != null))
            {
                string finishedLot = string.IsNullOrWhiteSpace(t.FinishedLotNo) ? lotNo : t.FinishedLotNo;
                string finishedPart = string.IsNullOrWhiteSpace(t.FinishedPartNo) ? partNo : t.FinishedPartNo;

                // Sản xuất MES là nguồn chính; STOCKTP chỉ để đối soát. Không có quyền Site thì không lộ số liệu của Site đó.
                if (t.Status != ComponentTraceStatus.Denied && t.MesProducedAt.HasValue)
                {
                    nodes.Add(TraceTimelineNode.ForMesProduction(lotNo, partNo, t, qr, customer, document));
                    if (mes == null) mes = new MesProductionInfo { At = t.MesProducedAt, Good = t.MesGoodQty, Ng = t.MesNgQty };
                }
                if (t.Status != ComponentTraceStatus.Denied)
                    await AddOperationNodesAsync(nodes, t, finishedLotFallback: lotNo, partFallback: partNo, qr: qr, customer: customer, document: document, ct: ct, sortTime: sortTime);

                // Mốc sản xuất dùng để xếp linh kiện: STOCKTP nếu có, nếu không thì MES, cuối cùng mới là MinValue.
                DateTime prodTime = sortTime != DateTime.MinValue ? sortTime : (t.MesProducedAt ?? DateTime.MinValue);

                switch (t.Status)
                {
                    case ComponentTraceStatus.Found:
                        await AddBomTreeAsync(nodes, t, finishedLot, finishedPart, prodTime, qr, customer, document, ct);
                        break;
                    case ComponentTraceStatus.Denied:
                        nodes.Add(TraceTimelineNode.MissingBom(finishedLot, finishedPart, t.SiteCode, "Không có quyền xem LOT linh kiện",
                            "Tài khoản chưa có quyền " + ComponentTraceAccess.FunctionCode + " (VIEW) cho Site " + t.SiteCode + ".", sortTime));
                        break;
                    case ComponentTraceStatus.NotLinkedToMes:
                        nodes.Add(TraceTimelineNode.MissingBom(finishedLot, finishedPart, t.SiteCode, "LOT chưa gắn MES",
                            "LOT thành phẩm chưa gắn MaterialLotId của MES (LOT cũ, sản xuất trước khi có BOM/genealogy).", sortTime));
                        break;
                    default:
                        nodes.Add(TraceTimelineNode.MissingBom(finishedLot, finishedPart, t.SiteCode, "Chưa ghi nhận tiêu hao linh kiện",
                            "LOT đã có trong MES nhưng chưa có LOT linh kiện nào được ghi nhận tiêu hao.", prodTime));
                        foreach (ComponentBomGapRow gap in t.MissingLines)
                            nodes.Add(TraceTimelineNode.MissingComponentLine(finishedLot, t.SiteCode, gap, prodTime, 0));
                        break;
                }
            }
            return mes;
        }

        /// <summary>Từng công đoạn của LOT (FVN_ProductionOperationExecution) theo MaterialLotId của kết quả BOM. LOT không có routing thì không thêm gì.</summary>
        private async Task AddOperationNodesAsync(
            List<TraceTimelineNode> nodes, ComponentBomTraceResult t, string finishedLotFallback, string partFallback,
            string qr, string customer, string document, CancellationToken ct, DateTime sortTime)
        {
            if (_operationQuery == null || t.FinishedMaterialLotId <= 0) return;
            string lot = string.IsNullOrWhiteSpace(t.FinishedLotNo) ? finishedLotFallback : t.FinishedLotNo;
            string part = string.IsNullOrWhiteSpace(t.FinishedPartNo) ? partFallback : t.FinishedPartNo;
            try
            {
                IReadOnlyList<ProductionOperationRow> ops = await _operationQuery.GetAsync(t.SiteCode, t.FinishedMaterialLotId, ct);
                foreach (ProductionOperationRow op in (ops ?? new List<ProductionOperationRow>()).Where(x => x != null))
                    nodes.Add(TraceTimelineNode.ForOperation(lot, part, t.SiteCode, op, qr, customer, document));
            }
            catch (OperationCanceledException) { throw; }
            catch (Exception ex)
            {
                nodes.Add(TraceTimelineNode.MissingBom(lot, part, t.SiteCode, "Không đọc được công đoạn sản xuất",
                    "Lỗi truy vấn MES.FVN_ProductionOperationExecution: " + ex.Message, sortTime));
            }
        }

        private async Task AddBomTreeAsync(
            List<TraceTimelineNode> nodes, ComponentBomTraceResult t, string finishedLot, string finishedPart,
            DateTime prodTime, string qr, string customer, string document, CancellationToken ct)
        {
            List<ComponentBomTraceRow> rows = t.Rows.OrderBy(x => x.BomSeq).ToList();
            var members = new List<TraceTimelineNode>();

            foreach (ComponentBomTraceRow c in rows)
                members.Add(TraceTimelineNode.ForComponent(finishedLot, finishedPart, t.SiteCode, c,
                    TraceTimelineOrdering.ComponentSortTime(c.ConsumedAt, prodTime), qr, customer, document));

            int seq = rows.Count == 0 ? 0 : rows.Max(x => x.BomSeq);
            foreach (ComponentBomGapRow gap in t.MissingLines)
                members.Add(TraceTimelineNode.MissingComponentLine(finishedLot, t.SiteCode, gap, prodTime, ++seq));

            int eventCount = 0;
            if (_lifecycleQuery != null && rows.Count > 0)
            {
                IReadOnlyList<ComponentLotEventRow> events = null;
                try
                {
                    // MỘT truy vấn cho cả cây (không truy vấn từng LOT).
                    events = await _lifecycleQuery.GetAsync(t.SiteCode, rows.Select(x => x.ComponentLotId).Distinct().ToList(), ct);
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception ex)
                {
                    nodes.Add(TraceTimelineNode.MissingBom(finishedLot, finishedPart, t.SiteCode, "Không đọc được vòng đời kho linh kiện",
                        "Lỗi truy vấn nhập / xuất kho của LOT linh kiện: " + ex.Message, prodTime));
                }

                if (events != null)
                {
                    ILookup<long, ComponentLotEventRow> byLot = events.ToLookup(e => e.MaterialLotId);
                    var emittedStockLots = new HashSet<long>();
                    var emittedNgLines = new HashSet<long>();
                    foreach (ComponentBomTraceRow lot in rows)
                    {
                        // Stock / HU events are LOT-level and appear once. Consumed NG is production-event-level:
                        // attach it only to the exact parent MaterialLotId resolved from its ProductionLotId.
                        bool emitLotEvents = emittedStockLots.Add(lot.ComponentLotId);
                        foreach (ComponentLotEventRow e in byLot[lot.ComponentLotId])
                        {
                            DateTime eventSortTime = TraceTimelineOrdering.ComponentSortTime(e.EventTime, prodTime);
                            if (string.Equals(e.LifecycleEventType, "COMPONENT_NG_AFTER_CONSUME", StringComparison.OrdinalIgnoreCase))
                            {
                                if (!ComponentLotLineagePolicy.ShouldAttachConsumedNg(e.AffectedParentMaterialLotId, lot.ParentLotId))
                                    continue;
                                long ngKey = e.NgReturnLineId ?? e.ConsumeEventId ?? 0L;
                                if (ngKey > 0 && !emittedNgLines.Add(ngKey)) continue;
                                members.Add(TraceTimelineNode.ForComponentNgAfterConsume(finishedLot, t.SiteCode, lot, e, eventSortTime));
                                eventCount++;
                                continue;
                            }
                            if (!emitLotEvents) continue;
                            if (string.Equals(e.LifecycleEventType, "COMPONENT_SUPPLIER_REPLACEMENT", StringComparison.OrdinalIgnoreCase))
                            {
                                members.Add(TraceTimelineNode.ForComponentSupplierReplacement(finishedLot, t.SiteCode, lot, e, eventSortTime));
                                eventCount++;
                                continue;
                            }
                            if (string.Equals(e.LifecycleEventType, "COMPONENT_SPLIT", StringComparison.OrdinalIgnoreCase)
                                || string.Equals(e.LifecycleEventType, "COMPONENT_MERGE", StringComparison.OrdinalIgnoreCase))
                            {
                                members.Add(TraceTimelineNode.ForComponentHandlingUnitSplitMerge(finishedLot, t.SiteCode, lot, e, eventSortTime));
                                eventCount++;
                                continue;
                            }

                            string cls = TraceTimelineOrdering.ClassifyComponentMovement(e.MovementType, e.ReferenceType, e.FromStockState);
                            if (cls == TraceTimelineOrdering.MoveSkip) continue;
                            members.Add(TraceTimelineNode.ForComponentEvent(finishedLot, t.SiteCode, lot, e, cls,
                                eventSortTime, qr, customer, document));
                            eventCount++;
                        }
                    }
                }
            }

            if (_replacementQuery != null && rows.Count > 0)
            {
                try
                {
                    IReadOnlyList<ComponentLotReplacementLink> links = await _replacementQuery.GetAsync(
                        t.SiteCode, rows.Select(x => x.ComponentLotId).Distinct().ToList(), ct);
                    if (links == null)
                    {
                        nodes.Add(TraceTimelineNode.MissingBom(finishedLot, finishedPart, t.SiteCode,
                            "Chưa đối soát liên kết giao bù",
                            "Không đọc được MES.vw_FVN_LotReplacementTicketLot; không thể kết luận LOT này không có giao bù.", prodTime));
                    }
                    else
                    {
                        var emittedLinks = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
                        foreach (ComponentLotReplacementLink link in links)
                        {
                            foreach (ComponentBomTraceRow lot in rows)
                            {
                                bool isOriginal = link.OriginalMaterialLotIds.Contains(lot.ComponentLotId);
                                bool isReplacement = link.ReplacementMaterialLotIds.Contains(lot.ComponentLotId);
                                if (!isOriginal && !isReplacement) continue;
                                string key = link.ReturnTicketId + "|" + link.PartNo + "|" + (link.ReturnLineId.HasValue ? link.ReturnLineId.Value.ToString() : "TICKET") + "|" + link.LinkScope + "|" + lot.ComponentLotId;
                                if (!emittedLinks.Add(key)) continue;
                                members.Add(TraceTimelineNode.ForLotReplacement(
                                    finishedLot, t.SiteCode, lot, link, isOriginal));
                                eventCount++;
                            }
                        }
                    }
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception ex)
                {
                    nodes.Add(TraceTimelineNode.MissingBom(finishedLot, finishedPart, t.SiteCode,
                        "Không đọc được liên kết giao bù",
                        "Lỗi truy vấn MES.vw_FVN_LotReplacementTicketLot: " + ex.Message, prodTime));
                }
            }

            if (members.Count > 0)
            {
                // Header đứng trước mọi node của nhóm; node linh kiện / sự kiện kho chỉ hiện khi nhóm được mở.
                DateTime headTime = members.Min(x => x.SortTime);
                nodes.Add(TraceTimelineNode.ForBomGroup(finishedLot, finishedPart, t.SiteCode, rows.Count, eventCount,
                    t.MissingLines.Count, rows.Count == 0 ? 0 : rows.Max(x => x.LevelNo), t.BomTruncated, headTime));
                nodes.AddRange(members);
            }

            // Cảnh báo luôn hiện (không nằm trong nhóm thu gọn): cây bị cắt thì danh sách linh kiện không đầy đủ.
            if (t.BomTruncated)
                nodes.Add(TraceTimelineNode.BomTruncated(finishedLot, finishedPart, t.SiteCode,
                    ComponentBomTraceRepository.MaxLevels, t.TruncatedLotCount, prodTime));
        }

        private static void Finish(TraceTimelineResult result, string prefix)
        {
            result.Nodes = result.Nodes
                .OrderBy(x => x.SortTime)
                .ThenBy(x => x.SortOrder)
                .ThenBy(x => x.GroupLot ?? x.LotNo ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                .ThenBy(x => x.BomSeq)
                .ThenBy(x => x.LotNo ?? string.Empty, StringComparer.OrdinalIgnoreCase)
                .ToList();
            result.Summary = prefix + "; timeline " + result.Nodes.Count + " node.";
        }
    }
}
