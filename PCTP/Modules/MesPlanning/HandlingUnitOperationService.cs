using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Labels;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Một HU đầu ra của chứng từ tách/ghép: QR mới, SL và yêu cầu in ORIGINAL đang chờ.</summary>
    public sealed class HandlingUnitOperationOutput
    {
        public long HandlingUnitId;
        public string QrPayload = string.Empty;
        public decimal Quantity;
        public int LotCount = 1;
        public long? PendingPrintId;
        public bool AlreadyPrinted;
    }

    /// <summary>Chứng từ SPLIT/MERGE DRAFT đã lập, chưa ghi sổ (Giai đoạn 4, phần 1).</summary>
    public sealed class HandlingUnitOperationDraft
    {
        public long OperationId;
        public string OperationType = string.Empty;
        public readonly List<HandlingUnitOperationOutput> Outputs = new List<HandlingUnitOperationOutput>();
        public IList<string> OutputQrs { get { return Outputs.Select(o => o.QrPayload).ToList(); } }
    }

    /// <summary>
    /// Cổng C# duy nhất tới cơ chế tách/ghép HU chung (migration 293–303: usp_FVN_HandlingUnitOperation_*).
    /// Quy trình: DRAFT (chứng từ + dòng nguồn + HU đầu ra mới + yêu cầu in ORIGINAL) -> in tem mới -> POST.
    /// POST mới khóa (RETIRED) HU nguồn; QR nguồn không được dùng lại. Mọi HU đầu ra đều có QR FVN v3 mới.
    /// Theo UNIFIED_LABEL_STANDARD §2.2/§7: một HU có một Site + PartNo và một hoặc nhiều LOT; không còn cờ chế độ nhiều LOT.
    /// Chính sách trộn LOT do PackagingSpec/khách hàng quyết định và được SQL bảo vệ. MERGE ghép khác LOT vào một HU nhiều LOT
    /// (một dòng nội dung / một dòng chứng từ cho mỗi LOT) và SPLIT HU nhiều LOT chia theo từng LOT (DraftSplitByLot).
    /// Mọi HU đầu ra nhận LabelId từ FvnLabelIssuer và QR v3 dựng ở C# (contents[] liệt kê đủ từng LOT); SQL chỉ kiểm và lưu.
    /// Tách/ghép luôn chuyển TOÀN BỘ số lượng thùng nguồn sang HU mới; tem nguồn RETIRED, không dùng lại QR.
    /// Không ghi tồn kho; tách/ghép chỉ đổi định danh thùng.
    /// </summary>
    public static class HandlingUnitOperationService
    {
        public const int MinSplitParts = 2;
        public const int MaxSplitParts = 10;

        private sealed class LotLine
        {
            public long MaterialLotId;
            public string LotNo = string.Empty;
            public string Uom = string.Empty;
            public decimal Quantity;
        }

        /// <summary>Bối cảnh phát hành tem cho một chứng từ: Site, PartNo, loại LOT và thông tin LOT/Uom của mọi thùng nguồn.</summary>
        private sealed class LabelContext
        {
            public string Site, PartNo, LotType;
            public readonly Dictionary<long, LotLine> Lots = new Dictionary<long, LotLine>();

            public static LabelContext From(string site, IEnumerable<Source> sources)
            {
                var list = sources.ToList();
                var ctx = new LabelContext { Site = site.Trim(), PartNo = list[0].PartNo, LotType = list[0].LotType };
                foreach (Source src in list)
                    foreach (LotLine l in src.Lines)
                    {
                        LotLine known;
                        if (ctx.Lots.TryGetValue(l.MaterialLotId, out known) && !string.Equals(known.Uom, l.Uom, StringComparison.Ordinal))
                            throw new InvalidOperationException("LOT " + l.LotNo + " có hai đơn vị tính khác nhau (" + known.Uom + " / " + l.Uom + "); không ghép được.");
                        ctx.Lots[l.MaterialLotId] = l;
                    }
                return ctx;
            }
        }

        private sealed class Source
        {
            public long HandlingUnitId;
            public string Qr = string.Empty;
            public string PartNo = string.Empty;
            public string LotType = string.Empty;
            public readonly List<LotLine> Lines = new List<LotLine>();
            public decimal Quantity { get { return Lines.Sum(l => l.Quantity); } }
            public bool IsMultiLot { get { return Lines.Count > 1; } }
        }

        /// <summary>QR đang hiệu lực thay cho một tem đã RETIRED; rỗng nếu tem chưa bị thay.</summary>
        public static List<string> FindReplacements(string qrPayload, string site)
        {
            DataTable t = Query("MES.usp_FVN_HandlingUnit_ReplacementLookup", cmd =>
            {
                cmd.Parameters.AddWithValue("@QrPayload", qrPayload);
                cmd.Parameters.AddWithValue("@SiteCode", site);
            });
            var result = new List<string>();
            foreach (DataRow r in t.Rows) result.Add(Text(r, "ReplacementQr"));
            return result;
        }

        /// <summary>Đọc mã hàng duy nhất của HU theo QR MES; SQL vẫn xác minh lại ở lệnh scan.</summary>
        public static string ResolvePartNo(string site, string sourceQr)
        {
            RequireText(site, "Site");
            RequireText(sourceQr, "QR thùng nguồn");
            return ResolveSource(site, sourceQr).PartNo;
        }

        /// <summary>Trả LOT khi HU chỉ chứa đúng một LOT; HU nhiều LOT trả null để không gán nhầm một LOT cho cả thùng.</summary>
        public static string ResolveSingleLotNo(string site, string sourceQr)
        {
            RequireText(site, "Site");
            RequireText(sourceQr, "QR thùng nguồn");
            Source source = ResolveSource(site, sourceQr);
            if (source.Lines.Count != 1) return null;
            DataTable t = QueryText(
                "SELECT LotNo FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId",
                cmd => cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = source.Lines[0].MaterialLotId);
            if (t.Rows.Count != 1) throw new InvalidOperationException("Không xác định duy nhất LOT của HU " + sourceQr + ".");
            string lotNo = Text(t.Rows[0], "LotNo");
            if (lotNo.Length == 0) throw new InvalidOperationException("HU " + sourceQr + " có LOT nhưng thiếu LotNo.");
            return lotNo;
        }

        /// <summary>
        /// Đọc chi tiết LOT của HU để lập màn tách theo LOT. Không trả dữ liệu nếu HU chưa đủ điều kiện vận hành.
        /// Kết quả sắp theo khóa FIFO FG; thao tác chỉ đọc.
        /// </summary>
        public static DataTable LoadLotContents(string site, string sourceQr)
        {
            RequireText(site, "Site");
            RequireText(sourceQr, "QR thùng nguồn");
            Source source = ResolveSource(site, sourceQr);
            return QueryText(@"
SELECT c.MaterialLotId,ml.LotNo,c.PackedQty
FROM MES.FVN_HandlingUnitContent c
INNER JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
WHERE c.HandlingUnitId=@HandlingUnitId
ORDER BY MES.ufn_FVN_FgLotFifoKey(ml.LotNo),ml.LotNo,c.MaterialLotId;",
                cmd => cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = source.HandlingUnitId);
        }

        /// <summary>Lập chứng từ SPLIT DRAFT: nguồn 1 thùng nguyên số lượng -> N thùng mới (mọi phần đều có QR mới).</summary>
        public static HandlingUnitOperationDraft DraftSplit(string site, string sourceQr, IList<decimal> parts, string reason,
            string idempotencyKey, string labelTemplateCode, string labelTemplateVersion)
        {
            RequireText(site, "Site"); RequireText(sourceQr, "QR thùng nguồn"); RequireText(reason, "Lý do");
            RequireText(idempotencyKey, "Khóa chống gửi lặp"); RequireText(labelTemplateCode, "Mã mẫu tem"); RequireText(labelTemplateVersion, "Phiên bản mẫu tem");
            if (parts == null || parts.Count < MinSplitParts || parts.Count > MaxSplitParts)
                throw new InvalidOperationException("Tách cần từ " + MinSplitParts + " đến " + MaxSplitParts + " phần.");
            if (parts.Any(p => p <= 0m)) throw new InvalidOperationException("Mọi phần tách phải lớn hơn 0.");

            Source src = ResolveSource(site, sourceQr);
            DemandHuPermission(site, src.LotType, "CREATE", "SPLIT");
            DemandHuPermission(site, src.LotType, "PRINT");
            if (src.IsMultiLot)
                throw new InvalidOperationException("Thùng nguồn có nhiều LOT: dùng DraftSplitByLot để chia số lượng theo từng LOT.");
            if (parts.Sum() != src.Quantity)
                throw new InvalidOperationException("Tổng các phần (" + parts.Sum().ToString("#,##0.######", CultureInfo.CurrentCulture) +
                    ") phải bằng đúng số lượng thùng (" + src.Quantity.ToString("#,##0.######", CultureInfo.CurrentCulture) + ").");

            var draft = new HandlingUnitOperationDraft { OperationType = "SPLIT" };
            draft.OperationId = CreateOperation(site, "SPLIT", reason, idempotencyKey);
            try
            {
                int line = 1;
                LabelContext ctx = LabelContext.From(site, new[] { src });
                AddSourceLines(draft.OperationId, src, ref line);
                for (int i = 0; i < parts.Count; i++)
                    draft.Outputs.Add(CreateOutput(ctx, draft.OperationId, line++, src.Lines[0].MaterialLotId, parts[i], labelTemplateCode, labelTemplateVersion));
                AttachPendingPrintIds(draft);
            }
            catch (Exception ex)
            {
                TryCancel(draft.OperationId, "Tự hủy khi lập chứng từ tách: " + ex.Message);
                throw;
            }
            return draft;
        }

        /// <summary>
        /// Lập chứng từ SPLIT DRAFT cho thùng NHIỀU LOT: mỗi phần là một từ điển {MaterialLotId -> SL}; tổng từng LOT của các phần phải bằng đúng
        /// SL của LOT đó trong thùng nguồn. Mỗi phần là một HU mới (QR mới). Một phần có thể chứa nhiều LOT.
        /// </summary>
        public static HandlingUnitOperationDraft DraftSplitByLot(string site, string sourceQr, IList<IDictionary<long, decimal>> parts, string reason,
            string idempotencyKey, string labelTemplateCode, string labelTemplateVersion)
        {
            RequireText(site, "Site"); RequireText(sourceQr, "QR thùng nguồn"); RequireText(reason, "Lý do");
            RequireText(idempotencyKey, "Khóa chống gửi lặp"); RequireText(labelTemplateCode, "Mã mẫu tem"); RequireText(labelTemplateVersion, "Phiên bản mẫu tem");
            if (parts == null || parts.Count < MinSplitParts || parts.Count > MaxSplitParts)
                throw new InvalidOperationException("Tách cần từ " + MinSplitParts + " đến " + MaxSplitParts + " phần.");
            if (parts.Any(p => p == null || p.Count == 0 || p.Values.Any(q => q <= 0m)))
                throw new InvalidOperationException("Mỗi phần phải có ít nhất một LOT và mọi số lượng phải lớn hơn 0.");

            Source src = ResolveSource(site, sourceQr);
            DemandHuPermission(site, src.LotType, "CREATE", "SPLIT");
            DemandHuPermission(site, src.LotType, "PRINT");
            foreach (LotLine l in src.Lines)
            {
                decimal total = parts.Sum(p => p.ContainsKey(l.MaterialLotId) ? p[l.MaterialLotId] : 0m);
                if (total != l.Quantity)
                    throw new InvalidOperationException("LOT " + l.MaterialLotId.ToString(CultureInfo.InvariantCulture) + ": tổng các phần (" +
                        total.ToString("#,##0.######", CultureInfo.CurrentCulture) + ") phải bằng SL trong thùng (" +
                        l.Quantity.ToString("#,##0.######", CultureInfo.CurrentCulture) + ").");
            }
            if (parts.SelectMany(p => p.Keys).Any(k => src.Lines.All(l => l.MaterialLotId != k)))
                throw new InvalidOperationException("Có LOT trong các phần không thuộc thùng nguồn.");

            var draft = new HandlingUnitOperationDraft { OperationType = "SPLIT" };
            draft.OperationId = CreateOperation(site, "SPLIT", reason, idempotencyKey);
            try
            {
                int line = 1;
                LabelContext ctx = LabelContext.From(site, new[] { src });
                AddSourceLines(draft.OperationId, src, ref line);
                foreach (IDictionary<long, decimal> part in parts)
                    draft.Outputs.Add(CreateMultiLotOutput(ctx, draft.OperationId, ref line, part, labelTemplateCode, labelTemplateVersion));
                AttachPendingPrintIds(draft);
            }
            catch (Exception ex)
            {
                TryCancel(draft.OperationId, "Tự hủy khi lập chứng từ tách theo LOT: " + ex.Message);
                throw;
            }
            return draft;
        }

        /// <summary>Lập chứng từ MERGE DRAFT: nhiều thùng nguồn cùng mã hàng -> 1 thùng mới (cùng hoặc khác LOT, theo PackagingSpec).</summary>
        public static HandlingUnitOperationDraft DraftMerge(string site, IList<string> sourceQrs, string reason,
            string idempotencyKey, string labelTemplateCode, string labelTemplateVersion)
        {
            RequireText(site, "Site"); RequireText(reason, "Lý do"); RequireText(idempotencyKey, "Khóa chống gửi lặp");
            RequireText(labelTemplateCode, "Mã mẫu tem"); RequireText(labelTemplateVersion, "Phiên bản mẫu tem");
            if (sourceQrs == null) throw new InvalidOperationException("Chưa có thùng nguồn.");
            List<string> qrs = sourceQrs.Select(q => (q ?? string.Empty).Trim()).ToList();
            if (qrs.Count < 2 || qrs.Count > 20) throw new InvalidOperationException("Ghép cần từ 2 đến 20 thùng.");
            if (qrs.Any(q => q.Length == 0) || qrs.Distinct(StringComparer.Ordinal).Count() != qrs.Count)
                throw new InvalidOperationException("Danh sách thùng nguồn rỗng hoặc trùng QR.");

            List<Source> sources = qrs.Select(q => ResolveSource(site, q)).ToList();
            DemandHuPermission(site, RequireSingleLotType(sources), "CREATE", "MERGE");
            DemandHuPermission(site, sources[0].LotType, "PRINT");
            if (sources.Select(s => s.PartNo).Distinct(StringComparer.OrdinalIgnoreCase).Count() != 1)
                throw new InvalidOperationException("Các thùng ghép phải cùng một mã hàng.");

            // Chặn ngay tại service dùng chung, không phụ thuộc màn hình gọi:
            // mỗi HU nguồn phải chứa đúng một LOT; nếu một LOT có nhiều HU nguồn thì tất cả phải là thùng lẻ sau tách.
            ValidateSourceLotMergeRules(sources);

            // Tổng số lượng theo từng LOT của mọi thùng nguồn: thùng đầu ra mang đúng các LOT này (cân bằng theo từng LOT ở SQL).
            var perLot = new SortedDictionary<long, decimal>();
            foreach (Source src in sources)
                foreach (LotLine l in src.Lines)
                    perLot[l.MaterialLotId] = (perLot.ContainsKey(l.MaterialLotId) ? perLot[l.MaterialLotId] : 0m) + l.Quantity;

            // Kiểm quy cách và tổng TRƯỚC khi lập chứng từ để không in tem rồi mới bị SQL Post từ chối.
            string overPack = CartonMergeRules.CheckTotal(ResolvePackQty(perLot.Keys.First()), perLot);
            if (overPack != null) throw new InvalidOperationException(overPack);

            var draft = new HandlingUnitOperationDraft { OperationType = "MERGE" };
            draft.OperationId = CreateOperation(site, "MERGE", reason, idempotencyKey);
            try
            {
                int line = 1;
                LabelContext ctx = LabelContext.From(site, sources);
                foreach (Source src in sources) AddSourceLines(draft.OperationId, src, ref line);
                draft.Outputs.Add(CreateMultiLotOutput(ctx, draft.OperationId, ref line, perLot, labelTemplateCode, labelTemplateVersion));
                AttachPendingPrintIds(draft);
            }
            catch (Exception ex)
            {
                TryCancel(draft.OperationId, "Tự hủy khi lập chứng từ ghép: " + ex.Message);
                throw;
            }
            return draft;
        }

        /// <summary>
        /// Xem trước ghép LOT thủ công bằng cùng bộ đọc HU, quyền và quy tắc nguồn như DraftMerge.
        /// Phân bổ TakeQty theo thứ tự quét; kiểm tra điều kiện cùng LOT trên số lượng HU nguồn gốc,
        /// trước khi màn hình tạo bất kỳ chứng từ tách nào.
        /// </summary>
        public static DataSet PreviewMerge(string site, IEnumerable<KeyValuePair<string, decimal>> cartons, decimal? targetQty)
        {
            var result = new DataSet("FgManualMergePreview");
            var planTable = new DataTable("Plan");
            planTable.Columns.Add("Problem", typeof(string));
            planTable.Columns.Add("PartNo", typeof(string));
            planTable.Columns.Add("LotChain", typeof(string));
            planTable.Columns.Add("PackQty", typeof(decimal));
            planTable.Columns.Add("ScannedQty", typeof(decimal));
            planTable.Columns.Add("TargetQty", typeof(decimal));
            planTable.Columns.Add("LotCount", typeof(int));
            planTable.Columns.Add("FifoWarning", typeof(string));
            var plan = planTable.NewRow();
            plan["Problem"] = DBNull.Value;
            plan["PartNo"] = DBNull.Value;
            plan["LotChain"] = DBNull.Value;
            plan["PackQty"] = DBNull.Value;
            plan["ScannedQty"] = DBNull.Value;
            plan["TargetQty"] = DBNull.Value;
            plan["LotCount"] = 0;
            plan["FifoWarning"] = string.Empty;
            planTable.Rows.Add(plan);

            var lines = new DataTable("Lines");
            lines.Columns.Add("QrPayload", typeof(string));
            lines.Columns.Add("TakeQty", typeof(decimal));
            result.Tables.Add(planTable);
            result.Tables.Add(lines);

            try
            {
                RequireText(site, "Site");
                List<KeyValuePair<string, decimal>> requested = cartons == null
                    ? new List<KeyValuePair<string, decimal>>()
                    : cartons.ToList();
                if (requested.Count < 2 || requested.Count > 20)
                    throw new InvalidOperationException("Ghép cần từ 2 đến 20 thùng.");
                List<string> qrs = requested.Select(x => (x.Key ?? string.Empty).Trim()).ToList();
                if (qrs.Any(q => q.Length == 0) || qrs.Distinct(StringComparer.Ordinal).Count() != qrs.Count)
                    throw new InvalidOperationException("Danh sách thùng nguồn rỗng hoặc trùng QR.");

                List<Source> sources = qrs.Select(q => ResolveSource(site, q)).ToList();
                string lotType = RequireSingleLotType(sources);
                DemandHuPermission(site, lotType, "CREATE", "MERGE");
                DemandHuPermission(site, lotType, "PRINT");
                if (sources.Select(x => x.PartNo).Distinct(StringComparer.OrdinalIgnoreCase).Count() != 1)
                    throw new InvalidOperationException("Các thùng ghép phải cùng một mã hàng.");
                if (sources.Any(x => x.Lines.Count != 1))
                    throw new InvalidOperationException("Mỗi HU nguồn phải chứa đúng một LOT; hãy xử lý HU nhiều LOT trước.");

                for (int i = 0; i < sources.Count; i++)
                    if (requested[i].Value != sources[i].Quantity)
                        throw new InvalidOperationException("Số lượng thùng " + sources[i].Qr + " đã thay đổi; hãy quét lại để lập phương án mới.");

                decimal? packValue = ResolvePackQty(sources[0].Lines[0].MaterialLotId);
                if (!packValue.HasValue || packValue.Value <= 0m)
                    throw new InvalidOperationException("Không xác định được quy cách đóng gói của LOT.");
                decimal pack = packValue.Value;
                foreach (long lotId in sources.SelectMany(x => x.Lines).Select(x => x.MaterialLotId).Distinct())
                {
                    decimal? lotPack = ResolvePackQty(lotId);
                    if (!lotPack.HasValue || lotPack.Value != pack)
                        throw new InvalidOperationException("Các LOT được chọn không có cùng quy cách đóng gói; không thể ghép chung.");
                }

                decimal requestedTarget = targetQty.HasValue ? targetQty.Value : pack;
                if (requestedTarget <= 0m)
                    throw new InvalidOperationException("Số lượng ghép phải lớn hơn 0.");
                if (requestedTarget > sources.Sum(x => x.Quantity))
                    throw new InvalidOperationException("Tổng số lượng các thùng đã quét không đủ để ghép theo SL yêu cầu.");

                decimal remaining = requestedTarget;
                var allocations = new List<Tuple<Source, decimal>>();
                foreach (Source source in sources)
                {
                    decimal take = remaining <= 0m ? 0m : Math.Min(source.Quantity, remaining);
                    allocations.Add(Tuple.Create(source, take));
                    lines.Rows.Add(source.Qr, take);
                    remaining -= take;
                }
                if (remaining > 0m)
                    throw new InvalidOperationException("Không phân bổ đủ số lượng ghép từ các thùng đã quét.");

                List<Source> selectedSources = allocations.Where(x => x.Item2 > 0m).Select(x => x.Item1).ToList();
                if (selectedSources.Count < 2)
                    throw new InvalidOperationException("Ghép cần ít nhất 2 thùng có số lượng lấy lớn hơn 0.");

                // Dùng đúng guard nguồn của DraftMerge: nếu một LOT xuất hiện nhiều lần,
                // mọi HU nguồn gốc của LOT đó phải là thùng lẻ; không cho tách thùng nguyên để lách điều kiện.
                ValidateSourceLotMergeRules(selectedSources);

                var perLot = new SortedDictionary<long, decimal>();
                foreach (var allocation in allocations.Where(x => x.Item2 > 0m))
                {
                    Source source = allocation.Item1;
                    decimal take = allocation.Item2;
                    foreach (LotLine line in source.Lines)
                        perLot[line.MaterialLotId] = (perLot.ContainsKey(line.MaterialLotId) ? perLot[line.MaterialLotId] : 0m) + take;
                }
                string overPack = CartonMergeRules.CheckTotal(pack, perLot);
                if (overPack != null) throw new InvalidOperationException(overPack);

                plan["PartNo"] = sources[0].PartNo;
                plan["LotChain"] = string.Join(", ", perLot.Select(x =>
                    ResolveLotNo(x.Key) + "-" + x.Value.ToString("0.######", CultureInfo.InvariantCulture)));
                plan["PackQty"] = pack;
                plan["ScannedQty"] = sources.Sum(x => x.Quantity);
                plan["TargetQty"] = allocations.Sum(x => x.Item2);
                plan["LotCount"] = perLot.Count;
                plan["FifoWarning"] = string.Empty;
            }
            catch (Exception ex)
            {
                plan["Problem"] = ex.Message;
            }

            return result;
        }

        /// <summary>Kiểm tra trước lựa chọn ghép HU linh kiện theo quy tắc cùng LOT chỉ nhận thùng lẻ.</summary>
        public static void ValidateComponentMergeSelection(string site, IList<string> sourceQrs)
        {
            RequireText(site, "Site");
            if (sourceQrs == null || sourceQrs.Count < 2 || sourceQrs.Count > 20)
                throw new InvalidOperationException("Chọn từ 2 đến 20 HU cần ghép.");

            List<Source> sources = sourceQrs.Select(q => ResolveSource(site, q)).ToList();
            DemandHuPermission(site, RequireSingleLotType(sources), "CREATE", "MERGE");
            if (sources.Select(s => s.PartNo).Distinct(StringComparer.OrdinalIgnoreCase).Count() != 1)
                throw new InvalidOperationException("Chỉ được ghép các HU cùng mã hàng.");

            ValidateSourceLotMergeRules(sources);
            var lotIds = sources.Select(s => s.Lines[0].MaterialLotId).Distinct().ToList();
            if (lotIds.Count == 1) return;

            decimal? multiLotPack = ResolvePackQty(lotIds[0]);
            if (!multiLotPack.HasValue || multiLotPack.Value <= 0m)
                throw new InvalidOperationException(CartonMergeRules.NoPackMessage);
            var perLot = new SortedDictionary<long, decimal>();
            foreach (Source source in sources)
                foreach (LotLine line in source.Lines)
                    perLot[line.MaterialLotId] = (perLot.ContainsKey(line.MaterialLotId) ? perLot[line.MaterialLotId] : 0m) + line.Quantity;
            string overPack = CartonMergeRules.CheckTotal(multiLotPack, perLot);
            if (overPack != null) throw new InvalidOperationException(overPack);
        }

        /// <summary>
        /// Chứng từ MERGE ghép bù thùng lẻ (migration 361): lấy hết thùng gốc + <paramref name="take"/> từ thùng LOT khác thành
        /// một thùng mới; phần còn lại của thùng thứ hai (nếu có) là thùng đầu ra thứ hai. Một chứng từ, ghi sổ một lần.
        /// </summary>
        public static HandlingUnitOperationDraft DraftMergeTopUp(string site, string baseQr, string donorQr, decimal take, string reason,
            string idempotencyKey, string labelTemplateCode, string labelTemplateVersion)
        {
            RequireText(site, "Site"); RequireText(baseQr, "QR thùng đang chọn"); RequireText(donorQr, "QR thùng ghép thêm");
            RequireText(reason, "Lý do"); RequireText(idempotencyKey, "Khóa chống gửi lặp");
            RequireText(labelTemplateCode, "Mã mẫu tem"); RequireText(labelTemplateVersion, "Phiên bản mẫu tem");
            Source main = ResolveSource(site, baseQr), donor = ResolveSource(site, donorQr);
            DemandHuPermission(site, RequireSingleLotType(new[] { main, donor }), "CREATE", "MERGE");
            DemandHuPermission(site, main.LotType, "PRINT");
            if (main.HandlingUnitId == donor.HandlingUnitId) throw new InvalidOperationException("Hai thùng ghép phải khác nhau.");
            if (!string.Equals(main.PartNo, donor.PartNo, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Hai thùng phải cùng mã hàng.");
            if (main.IsMultiLot || donor.IsMultiLot)
                throw new InvalidOperationException("Mỗi thùng nguồn phải chứa đúng một LOT; hãy tách thùng nhiều LOT theo LOT trước khi ghép bù.");
            long mainLot = main.Lines[0].MaterialLotId;
            decimal? pack = ResolvePackQty(mainLot);
            // Cùng LOT chỉ ghép thùng lẻ (không mở thùng nguyên để bù); khác LOT được lấy một phần từ thùng nguyên.
            SortedDictionary<long, decimal> merged;
            string problem = CartonMergeRules.CheckTopUp(ToLotMap(main), ToLotMap(donor), take, pack, ResolveLotNo, out merged);
            if (problem != null) throw new InvalidOperationException(problem);

            var draft = new HandlingUnitOperationDraft { OperationType = "MERGE" };
            draft.OperationId = CreateOperation(site, "MERGE", reason, idempotencyKey);
            try
            {
                int line = 1;
                LabelContext ctx = LabelContext.From(site, new[] { main, donor });
                AddSourceLines(draft.OperationId, main, ref line);
                AddSourceLines(draft.OperationId, donor, ref line);
                draft.Outputs.Add(merged.Count == 1
                    ? CreateOutput(ctx, draft.OperationId, line++, merged.Keys.First(), merged.Values.First(), labelTemplateCode, labelTemplateVersion)
                    : CreateMultiLotOutput(ctx, draft.OperationId, ref line, merged, labelTemplateCode, labelTemplateVersion));
                if (!donor.IsMultiLot && donor.Quantity > take)
                    draft.Outputs.Add(CreateOutput(ctx, draft.OperationId, line++, donor.Lines[0].MaterialLotId, donor.Quantity - take,
                        labelTemplateCode, labelTemplateVersion));
                AttachPendingPrintIds(draft);
            }
            catch (Exception ex)
            {
                TryCancel(draft.OperationId, "Tự hủy khi lập chứng từ ghép bù: " + ex.Message);
                throw;
            }
            return draft;
        }

        /// <summary>Ghi sổ chứng từ (HU nguồn -> RETIRED, HU đầu ra -> IN_STOCK). SQL từ chối nếu tem mới chưa PRINTED.</summary>
        public static DataTable Post(long operationId)
        {
            if (operationId <= 0) throw new ArgumentOutOfRangeException("operationId");
            DemandOperationPermission(operationId, "CONFIRM");
            return Query("MES.usp_FVN_HandlingUnitOperation_Post", cmd =>
            {
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
        }

        /// <summary>Hủy chứng từ còn DRAFT (HU đầu ra thành VOID, QR không bao giờ dùng lại).</summary>
        /// <summary>
        /// Cấp khóa idempotency cho một lần thao tác từ khóa gốc tất định (xem FgDeliveryKeys): chứng từ cùng khóa gốc đã GHI SỔ thì
        /// từ chối (bấm lặp / thử lại cùng nội dung sẽ nhân đôi); bản nháp dở thì hủy để nhả khóa thùng rồi cấp hậu tố lần thử mới.
        /// </summary>
        public static string ResolveAttemptKey(string site, string baseKey)
        {
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Thiếu Site.", nameof(site));
            if (string.IsNullOrWhiteSpace(baseKey)) throw new ArgumentException("Thiếu khóa gốc.", nameof(baseKey));
            string key = OperationKeyRules.Bound(baseKey, OperationKeyRules.MaxAttemptBaseLength);
            DataTable t = LoadAttempts(site, key);
            foreach (DataRow r in t.Rows)
            {
                string status = Convert.ToString(r["OperationStatus"], CultureInfo.InvariantCulture).Trim().ToUpperInvariant();
                long id = Convert.ToInt64(r["OperationId"], CultureInfo.InvariantCulture);
                if (status == "DRAFT") Cancel(id, "Thử lại: hủy bản nháp dở của cùng thao tác.");
                else if (status != "CANCELLED")
                    throw new InvalidOperationException("Thao tác giống hệt (cùng thùng nguồn, cùng phần) đã có chứng từ " + id.ToString(CultureInfo.InvariantCulture)
                        + " ở trạng thái " + status + ". Làm mới kế hoạch trước khi thử lại, không làm lần hai.");
            }
            return PCTP.Modules.GiaoHangKhach.Services.FgDeliveryKeys.WithAttempt(key, t.Rows.Count);
        }

        public static void Cancel(long operationId, string reason)
        {
            if (operationId <= 0) throw new ArgumentOutOfRangeException("operationId");
            RequireText(reason, "Lý do hủy");
            DemandOperationPermission(operationId, "CANCEL");
            Query("MES.usp_FVN_HandlingUnitOperation_Cancel", cmd =>
            {
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                cmd.Parameters.Add("@CancelReason", SqlDbType.NVarChar, 400).Value = Truncate(reason.Trim(), 400);
            });
        }

        // ------------------------------------------------------------------ nội bộ
        private static Source ResolveSource(string site, string qr)
        {
            DataTable resolved = Query("MES.usp_FVN_HandlingUnit_ResolveQr", cmd =>
            {
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qr.Trim();
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site.Trim();
            });
            DataRow hu = resolved.Rows.Cast<DataRow>().FirstOrDefault(r => string.Equals(Text(r, "MatchKind"), "HU", StringComparison.Ordinal));
            if (hu == null || hu["HandlingUnitId"] == DBNull.Value)
                throw new InvalidOperationException("QR " + qr.Trim() + " không phải thùng (HU) của Site " + site.Trim() + ".");
            string life = Text(hu, "LifecycleState");
            if (!string.Equals(life, "IN_STOCK", StringComparison.Ordinal))
                throw new InvalidOperationException("Thùng " + qr.Trim() + " đang ở trạng thái " + (life.Length == 0 ? "(không rõ)" : life) +
                    "; chỉ tách/ghép thùng IN_STOCK (đã nhập kho, chưa xuất, chưa giữ).");

            long huId = Convert.ToInt64(hu["HandlingUnitId"], CultureInfo.InvariantCulture);
            // Đọc trực tiếp nội dung HU: mỗi dòng nội dung = một LOT.
            DataTable content = QueryText(
                "SELECT c.MaterialLotId,c.PartNo,c.PackedQty,ml.LotType,ml.LotNo FROM MES.FVN_HandlingUnitContent c INNER JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId WHERE c.HandlingUnitId=@HandlingUnitId ORDER BY c.MaterialLotId",
                cmd => cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = huId);
            if (content.Rows.Count == 0 || !content.Columns.Contains("MaterialLotId") || !content.Columns.Contains("PartNo") || !content.Columns.Contains("PackedQty") || !content.Columns.Contains("LotType"))
                throw new InvalidOperationException("Không đọc được nội dung (LOT, mã hàng) của thùng " + qr.Trim() + ".");
            decimal effective = hu["EffectiveQty"] == DBNull.Value ? 0m : Convert.ToDecimal(hu["EffectiveQty"], CultureInfo.InvariantCulture);
            if (effective <= 0m) throw new InvalidOperationException("Thùng " + qr.Trim() + " không còn số lượng hiệu lực.");

            var source = new Source
            {
                HandlingUnitId = huId,
                Qr = qr.Trim(),
                PartNo = Text(hu, "PartNo").Length > 0 ? Text(hu, "PartNo") : Text(content.Rows[0], "PartNo"),
                LotType = Text(content.Rows[0], "LotType")
            };
            if (content.Rows.Cast<DataRow>().Any(r => !string.Equals(Text(r, "LotType"), source.LotType, StringComparison.OrdinalIgnoreCase)))
                throw new InvalidOperationException("HU đang chứa nhiều loại LOT khác nhau; từ chối thao tác tách/ghép.");
            if (content.Rows.Count == 1)
            {
                // Một LOT: giữ nguyên hành vi cũ (SL hiệu lực của HU).
                source.Lines.Add(new LotLine { MaterialLotId = Convert.ToInt64(content.Rows[0]["MaterialLotId"], CultureInfo.InvariantCulture), Quantity = effective });
            }
            else
            {
                foreach (DataRow r in content.Rows)
                    source.Lines.Add(new LotLine
                    {
                        MaterialLotId = Convert.ToInt64(r["MaterialLotId"], CultureInfo.InvariantCulture),
                        Quantity = Convert.ToDecimal(r["PackedQty"], CultureInfo.InvariantCulture)
                    });
                if (source.Quantity != effective)
                    throw new InvalidOperationException("Thùng " + qr.Trim() + ": tổng SL các LOT (" + source.Quantity.ToString("#,##0.######", CultureInfo.CurrentCulture) +
                        ") không khớp SL hiệu lực (" + effective.ToString("#,##0.######", CultureInfo.CurrentCulture) + "); cần đối soát trước khi tách/ghép.");
            }
            DemandHuPermission(site, source.LotType, "VIEW");
            PCTP.Shared.HuDomainProfile.RequireQrMatchesLotType(source.Qr, source.LotType);
            AttachLotIdentity(source);
            return source;
        }

        /// <summary>LotNo từ CSDL, Uom từ snapshot QR v3 của thùng nguồn (QR không đúng chuẩn FVN v3 bị từ chối, không đoán đơn vị).</summary>
        private static void AttachLotIdentity(Source source)
        {
            PCTP.Shared.Labels.FvnLabelSnapshot snapshot = null; string error = null;
            bool reference = PCTP.Shared.Labels.FvnLabelCodec.IsReference(source.Qr);
            if (!reference && !PCTP.Shared.Labels.FvnLabelCodec.TryDecode(source.Qr, out snapshot, out error))
                throw new InvalidOperationException("QR thùng nguồn không theo chuẩn FVN v3: " + error);
            DataTable lots = QueryText("SELECT MaterialLotId,LotNo FROM MES.FVN_MaterialLot WHERE MaterialLotId IN (" +
                string.Join(",", source.Lines.Select(l => l.MaterialLotId.ToString(CultureInfo.InvariantCulture))) + ")", cmd => { });
            foreach (LotLine l in source.Lines)
            {
                DataRow row = lots.Rows.Cast<DataRow>().FirstOrDefault(r => Convert.ToInt64(r["MaterialLotId"], CultureInfo.InvariantCulture) == l.MaterialLotId);
                l.LotNo = row == null ? string.Empty : Text(row, "LotNo");
                if (reference)
                {
                    DataTable uom = QueryText("SELECT TOP(1) ISNULL(c.Uom,ip.UnitMeas) AS Uom FROM MES.FVN_HandlingUnitContent c " +
                        "JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId " +
                        "LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=h.SiteCode AND ip.PartNo=c.PartNo " +
                        "WHERE c.HandlingUnitId=" + source.HandlingUnitId.ToString(CultureInfo.InvariantCulture) +
                        " AND c.MaterialLotId=" + l.MaterialLotId.ToString(CultureInfo.InvariantCulture), cmd => { });
                    l.Uom = uom.Rows.Count == 0 ? string.Empty : Text(uom.Rows[0], "Uom").Trim();
                    if (l.LotNo.Length == 0 || l.Uom.Length == 0)
                        throw new InvalidOperationException("Tem nguồn " + source.Qr + " thiếu LOT/Uom trong CSDL cho MaterialLotId " + l.MaterialLotId + ".");
                    continue;
                }
                PCTP.Shared.Labels.FvnLabelContent c = snapshot.Contents == null ? null
                    : snapshot.Contents.FirstOrDefault(x => string.Equals(x.LotNo, l.LotNo, StringComparison.Ordinal));
                if (l.LotNo.Length == 0 || c == null || string.IsNullOrWhiteSpace(c.Uom))
                    throw new InvalidOperationException("Tem nguồn " + source.Qr + " không có dòng LOT/Uom cho MaterialLotId " + l.MaterialLotId + ".");
                l.Uom = c.Uom.Trim();
            }
        }

        private static string RequireSingleLotType(IEnumerable<Source> sources)
        {
            var list = (sources ?? Enumerable.Empty<Source>()).ToList();
            if (list.Count == 0 || list.Any(s => string.IsNullOrWhiteSpace(s.LotType))) throw new InvalidOperationException("Không xác định được loại HU từ LOT trong CSDL.");
            if (list.Select(s => s.LotType).Distinct(StringComparer.OrdinalIgnoreCase).Count() != 1) throw new UnauthorizedAccessException("Không được ghép HU thành phẩm với HU linh kiện trong cùng một chứng từ.");
            return list[0].LotType;
        }
        private static void DemandHuPermission(string site, string lotType, string action, string operationType = null)
        {
            string function = string.Equals(lotType, "FG", StringComparison.OrdinalIgnoreCase) ? "HU.FG" : "HU.COMPONENT";
            if (!string.Equals(lotType, "FG", StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(lotType, "RAW", StringComparison.OrdinalIgnoreCase))
                throw new UnauthorizedAccessException("Loại LOT " + lotType + " không thuộc phạm vi HU FG hoặc linh kiện (RAW).");
            if (string.Equals(action, "CREATE", StringComparison.OrdinalIgnoreCase))
            {
                if (!string.Equals(operationType, "SPLIT", StringComparison.OrdinalIgnoreCase) &&
                    !string.Equals(operationType, "MERGE", StringComparison.OrdinalIgnoreCase))
                    throw new ArgumentException("Thiếu loại thao tác HU SPLIT/MERGE.", nameof(operationType));
                function += "." + operationType.ToUpperInvariant();
            }
            AuthorizationGuard.DemandActionAndScope(function, action, "SITE", site, site);
        }
        public static void DemandPrintPermission(long operationId)
        {
            DemandOperationPermission(operationId, "PRINT");
        }

        /// <summary>Quyền ghi sổ, cho chỗ ghi sổ bằng proc gộp (LotPlan PostSplit / Finalize) thay vì <see cref="Post"/>.</summary>
        public static void DemandConfirmPermission(long operationId)
        {
            DemandOperationPermission(operationId, "CONFIRM");
        }

        private static void DemandOperationPermission(long operationId, string action)
        {
            DataTable t = QueryText("SELECT o.SiteCode,o.OperationType,COUNT(DISTINCT ml.LotType) AS LotTypeCount,MIN(ml.LotType) AS LotType FROM MES.FVN_HandlingUnitOperation o INNER JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=o.OperationId AND l.LineRole='SOURCE' INNER JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=l.MaterialLotId WHERE o.OperationId=@OperationId GROUP BY o.SiteCode,o.OperationType", cmd => cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId);
            if (t.Rows.Count != 1) throw new InvalidOperationException("Không tìm thấy chứng từ HU hoặc chứng từ không có dòng nguồn.");
            if (!string.Equals(Text(t.Rows[0], "OperationType"), "SPLIT", StringComparison.OrdinalIgnoreCase) && !string.Equals(Text(t.Rows[0], "OperationType"), "MERGE", StringComparison.OrdinalIgnoreCase)) throw new UnauthorizedAccessException("Chỉ chứng từ tách/ghép HU được xử lý tại chức năng này.");
            if (Convert.ToInt32(t.Rows[0]["LotTypeCount"], CultureInfo.InvariantCulture) != 1) throw new UnauthorizedAccessException("Chứng từ chứa nhiều loại HU; từ chối thao tác.");
            DemandHuPermission(Text(t.Rows[0], "SiteCode"), Text(t.Rows[0], "LotType"), action);
        }
        /// <summary>
        /// Kiểm nguồn MERGE theo từng LOT (không chỉ khi toàn bộ chứng từ có một LOT).
        /// Một HU nguồn phải chứa đúng một LOT; khi cùng LOT xuất hiện ở nhiều HU thì từng HU phải là thùng lẻ.
        /// </summary>
        private static void ValidateSourceLotMergeRules(IList<Source> sources)
        {
            if (sources == null || sources.Count < 2)
                throw new InvalidOperationException("Ghép cần ít nhất hai HU nguồn.");
            if (sources.Any(s => s.Lines == null || s.Lines.Count != 1))
                throw new InvalidOperationException("Mỗi HU nguồn trong chứng từ MERGE phải chứa đúng một LOT; hãy tách HU nhiều LOT theo từng LOT trước.");

            foreach (var group in sources.GroupBy(s => s.Lines[0].MaterialLotId).Where(g => g.Count() > 1))
            {
                long lotId = group.Key;
                string problem = CartonMergeRules.CheckSameLot(
                    ResolveLotNo(lotId), ResolvePackQty(lotId), group.Select(s => s.Quantity));
                if (problem != null) throw new InvalidOperationException(problem);
            }
        }

        private static IDictionary<long, decimal> ToLotMap(Source src)
        {
            var map = new Dictionary<long, decimal>();
            foreach (LotLine l in src.Lines) map[l.MaterialLotId] = (map.ContainsKey(l.MaterialLotId) ? map[l.MaterialLotId] : 0m) + l.Quantity;
            return map;
        }

        private static string ResolveLotNo(long materialLotId)
        {
            DataTable t = QueryText("SELECT LotNo FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId",
                cmd => cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId);
            return t.Rows.Count == 1 ? Text(t.Rows[0], "LotNo") : materialLotId.ToString(CultureInfo.InvariantCulture);
        }

        /// <summary>Quy cách đóng gói của LOT (FG: MinCloseQty; linh kiện: PackQty đang hiệu lực) — cùng nguồn với kiểm tra của SQL Post (migration 362).</summary>
        private static decimal? ResolvePackQty(long materialLotId)
        {
            DataTable t = QueryText(@"
SELECT CASE WHEN ml.LotType='FG'
  THEN (SELECT TOP(1) NULLIF(ic.MinCloseQty,0) FROM dbo.vFVN_PCTP_ItemCatalog ic WHERE ic.SiteCode=ml.SiteCode AND ic.Code=ml.PartNo)
  ELSE (SELECT TOP(1) CONVERT(decimal(18,3),s.UnitsPerCarton)
        FROM MES.FVN_PackagingSpec s
        WHERE s.SiteCode=ml.SiteCode AND s.PartNo=ml.PartNo AND s.LabelCategory='COMPONENT' AND s.IsActive=1
          AND s.EffectiveFromUtc<=SYSUTCDATETIME() AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>SYSUTCDATETIME())
        ORDER BY s.EffectiveFromUtc DESC,s.PackagingSpecId DESC) END AS PackQty
FROM MES.FVN_MaterialLot ml WHERE ml.MaterialLotId=@MaterialLotId;",
                cmd => cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId);
            if (t.Rows.Count != 1 || t.Rows[0]["PackQty"] == DBNull.Value) return null;
            return Convert.ToDecimal(t.Rows[0]["PackQty"], CultureInfo.InvariantCulture);
        }

        /// <summary>Các chứng từ cùng khóa gốc (kể cả hậu tố -R). So bằng LEFT, không dùng LIKE vì khóa chứa QR có thể có [ % _.</summary>
        private static DataTable LoadAttempts(string site, string baseKey)
        {
            return QueryText(@"
SELECT OperationId,OperationStatus,IdempotencyKey
FROM MES.FVN_HandlingUnitOperation
WHERE SiteCode=@Site AND (IdempotencyKey=@Key OR LEFT(IdempotencyKey,LEN(@Key)+2)=@Key+N'-R')
ORDER BY OperationId;",
                cmd =>
                {
                    cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = site.Trim();
                    cmd.Parameters.Add("@Key", SqlDbType.NVarChar, 180).Value = baseKey;
                });
        }

        private static long CreateOperation(string site, string type, string reason, string key)
        {
            string baseKey = OperationKeyRules.Bound(key, OperationKeyRules.MaxDraftBaseLength);
            string attemptKey = OperationKeyRules.ForDraft(baseKey, LoadAttempts(site, baseKey).Rows.Cast<DataRow>()
                .Select(r => new KeyValuePair<string, string>(Text(r, "IdempotencyKey"), Text(r, "OperationStatus"))).ToList());
            DataTable t = Query("MES.usp_FVN_HandlingUnitOperation_Create", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site.Trim();
                cmd.Parameters.Add("@OperationType", SqlDbType.VarChar, 12).Value = type;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = Truncate(reason.Trim(), 400);
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = attemptKey;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                var op = cmd.Parameters.Add("@OperationId", SqlDbType.BigInt); op.Direction = ParameterDirection.Output;
            });
            if (t.Rows.Count != 1) throw new InvalidOperationException("Không lập được chứng từ " + type + ".");
            return Convert.ToInt64(t.Rows[0]["OperationId"], CultureInfo.InvariantCulture);
        }

        private static void AddSourceLines(long operationId, Source s, ref int lineNo)
        {
            foreach (LotLine l in s.Lines) AddLine(operationId, lineNo++, "SOURCE", s.HandlingUnitId, l.MaterialLotId, s.PartNo, l.Quantity);
        }

        private static void AddLine(long operationId, int lineNo, string role, long handlingUnitId, long materialLotId, string partNo, decimal quantity)
        {
            Query("MES.usp_FVN_HandlingUnitOperation_AddLine", cmd =>
            {
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                cmd.Parameters.Add("@LineNo", SqlDbType.Int).Value = lineNo;
                cmd.Parameters.Add("@LineRole", SqlDbType.VarChar, 8).Value = role;
                cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = handlingUnitId;
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = partNo;
                var q = cmd.Parameters.Add("@Quantity", SqlDbType.Decimal); q.Precision = 19; q.Scale = 6; q.Value = quantity;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
        }

        /// <summary>Một HU đầu ra mang các LOT trong {lot -> SL}: LOT đầu qua CreateOutput (tạo HU + QR + yêu cầu in), các LOT sau qua AddOutputLot.</summary>
        private static HandlingUnitOperationOutput CreateMultiLotOutput(LabelContext ctx, long operationId, ref int lineNo, IEnumerable<KeyValuePair<long, decimal>> lots,
            string template, string version)
        {
            List<KeyValuePair<long, decimal>> list = lots.OrderBy(k => k.Key).ToList();
            if (list.Count == 0) throw new InvalidOperationException("HU đầu ra phải có ít nhất một LOT.");
            // QR v3 liệt kê đủ mọi LOT của HU ngay từ đầu; HU được tạo với LOT đầu rồi AddOutputLot bổ sung các LOT còn lại.
            PCTP.Shared.Labels.FvnIssuedLabel label = IssueLabel(ctx, operationId, lineNo, list);
            HandlingUnitOperationOutput output = CreateOutput(operationId, lineNo++, list[0].Key, list[0].Value, template, version, label);
            for (int i = 1; i < list.Count; i++)
            {
                AddOutputLot(operationId, lineNo++, output.HandlingUnitId, list[i].Key, list[i].Value);
                output.Quantity += list[i].Value;
                output.LotCount++;
            }
            return output;
        }

        private static void AddOutputLot(long operationId, int lineNo, long handlingUnitId, long materialLotId, decimal quantity)
        {
            Query("MES.usp_FVN_HandlingUnitOperation_AddOutputLot", cmd =>
            {
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                cmd.Parameters.Add("@LineNo", SqlDbType.Int).Value = lineNo;
                cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = handlingUnitId;
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId;
                var q = cmd.Parameters.Add("@Quantity", SqlDbType.Decimal); q.Precision = 19; q.Scale = 6; q.Value = quantity;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
        }

        /// <summary>Xin LabelId và dựng QR v3 cho một HU đầu ra (contents[] = mọi LOT của HU). Cùng (chứng từ, dòng) luôn ra cùng LabelId.</summary>
        private static PCTP.Shared.Labels.FvnIssuedLabel IssueLabel(LabelContext ctx, long operationId, int lineNo, IEnumerable<KeyValuePair<long, decimal>> lots)
        {
            var contents = new List<PCTP.Shared.Labels.FvnLabelContent>();
            foreach (KeyValuePair<long, decimal> kv in lots.OrderBy(k => k.Key))
            {
                LotLine lot;
                if (!ctx.Lots.TryGetValue(kv.Key, out lot)) throw new InvalidOperationException("LOT " + kv.Key + " không thuộc các thùng nguồn.");
                contents.Add(new PCTP.Shared.Labels.FvnLabelContent(lot.LotNo, kv.Value, lot.Uom));
            }
            string category = string.Equals(ctx.LotType, "FG", StringComparison.OrdinalIgnoreCase) ? PCTP.Shared.Labels.FvnLabelCodec.CategoryFg
                : string.Equals(ctx.LotType, "WIP", StringComparison.OrdinalIgnoreCase) ? PCTP.Shared.Labels.FvnLabelCodec.CategoryWip
                : PCTP.Shared.Labels.FvnLabelCodec.CategoryComponent;
            return PCTP.Shared.Labels.FvnLabelIssuer.Issue(new PCTP.Shared.Labels.SqlLabelIdAllocator(), ctx.Site, category,
                PCTP.Shared.Labels.FvnLabelCodec.TypeCarton, ctx.PartNo, contents,
                "HUOP|" + operationId.ToString(CultureInfo.InvariantCulture) + "|" + lineNo.ToString(CultureInfo.InvariantCulture), Actor(),
                shortQr: true);
        }

        private static HandlingUnitOperationOutput CreateOutput(LabelContext ctx, long operationId, int lineNo, long materialLotId, decimal qty, string template, string version)
            => CreateOutput(operationId, lineNo, materialLotId, qty, template, version,
                IssueLabel(ctx, operationId, lineNo, new[] { new KeyValuePair<long, decimal>(materialLotId, qty) }));

        private static HandlingUnitOperationOutput CreateOutput(long operationId, int lineNo, long materialLotId, decimal qty, string template, string version,
            PCTP.Shared.Labels.FvnIssuedLabel label)
        {
            long huId = 0; string qr = null;
            var sets = new DataSet();
            try
            {
                using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
                using (var cmd = new SqlCommand("MES.usp_FVN_HandlingUnitOperation_CreateOutput", cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 90 })
                {
                    cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                    cmd.Parameters.Add("@LineNo", SqlDbType.Int).Value = lineNo;
                    cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId;
                    var q = cmd.Parameters.Add("@Quantity", SqlDbType.Decimal); q.Precision = 19; q.Scale = 6; q.Value = qty;
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                    cmd.Parameters.Add("@LabelTemplateCode", SqlDbType.NVarChar, 80).Value = template.Trim();
                    cmd.Parameters.Add("@LabelTemplateVersion", SqlDbType.NVarChar, 40).Value = version.Trim();
                    cmd.Parameters.Add("@LabelId", SqlDbType.VarChar, 36).Value = label.Snapshot.LabelId;
                    var h = cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt); h.Direction = ParameterDirection.Output;
                    var p = cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength);
                    p.Direction = ParameterDirection.InputOutput; p.Value = label.QrText;
                    using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(sets);

                    // Proc có thể trả nhiều result set (kể cả của usp_FVN_LabelPrint_Request) nên không được chỉ đọc bảng đầu tiên:
                    // lấy bảng có cột HandlingUnitId + QrPayload; nếu không có thì dùng tham số OUTPUT (sau khi Fill đã đọc hết).
                    foreach (DataTable table in sets.Tables)
                    {
                        if (table.Rows.Count < 1 || !table.Columns.Contains("HandlingUnitId") || !table.Columns.Contains("QrPayload")) continue;
                        huId = Convert.ToInt64(table.Rows[0]["HandlingUnitId"], CultureInfo.InvariantCulture);
                        qr = Text(table.Rows[0], "QrPayload");
                        break;
                    }
                    if (huId <= 0 && h.Value != null && h.Value != DBNull.Value)
                        huId = Convert.ToInt64(h.Value, CultureInfo.InvariantCulture);
                    if (string.IsNullOrEmpty(qr) && p.Value != null && p.Value != DBNull.Value)
                        qr = Convert.ToString(p.Value, CultureInfo.InvariantCulture);
                }
            }
            catch (SqlException ex)
            {
                // 8146: proc trong DB là bản rỗng (AS RETURN 0) do migration 300 chạy dở.
                if (ex.Number == 8146)
                    throw new InvalidOperationException(
                        "CSDL chưa có bản đầy đủ của proc MES.usp_FVN_HandlingUnitOperation_CreateOutput (còn là proc rỗng). " +
                        "Cần chạy migration 347_MES_HandlingUnitCreateOutputStubRepair.sql trên FVN_PCTP rồi thử tách tem lại.", ex);
                throw;
            }
            if (huId <= 0 || string.IsNullOrEmpty(qr))
            {
                string shape = string.Join("; ", sets.Tables.Cast<DataTable>().Select(t => t.Rows.Count + " dòng [" +
                    string.Join(",", t.Columns.Cast<DataColumn>().Select(c => c.ColumnName)) + "]"));
                throw new InvalidOperationException("Không tạo được HU đầu ra (dòng " + lineNo + "). Proc trả về: " +
                    (shape.Length == 0 ? "không có result set và OUTPUT rỗng" : shape));
            }
            return new HandlingUnitOperationOutput { HandlingUnitId = huId, QrPayload = qr, Quantity = qty };
        }

        private static void AttachPendingPrintIds(HandlingUnitOperationDraft draft)
        {
            foreach (HandlingUnitOperationOutput o in draft.Outputs)
            {
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(o.QrPayload);
                if (!history.Columns.Contains("LabelPrintId") || !history.Columns.Contains("PrintStatus")) continue;
                DataRow latest = history.Rows.Cast<DataRow>()
                    .OrderByDescending(r => Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture)).FirstOrDefault();
                o.AlreadyPrinted = latest != null && string.Equals(Text(latest, "PrintStatus"), "PRINTED", StringComparison.OrdinalIgnoreCase);
                if (o.AlreadyPrinted) continue;
                DataRow pending = history.Rows.Cast<DataRow>()
                    .Where(r => string.Equals(Text(r, "PrintStatus"), "REQUESTED", StringComparison.OrdinalIgnoreCase))
                    .OrderByDescending(r => Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture)).FirstOrDefault();
                if (pending != null) o.PendingPrintId = Convert.ToInt64(pending["LabelPrintId"], CultureInfo.InvariantCulture);
            }
            // Replay cùng IdempotencyKey: HU đầu ra có thể đã PRINTED ở lần trước (PendingPrintId = null) -> chỉ cần ghi sổ.
            if (draft.Outputs.Any(o => !o.PendingPrintId.HasValue && !o.AlreadyPrinted))
                throw new InvalidOperationException("HU đầu ra chưa có yêu cầu in ORIGINAL đang chờ và chưa PRINTED; không thể ghi sổ.");
        }

        private static void TryCancel(long operationId, string reason)
        {
            try { Cancel(operationId, reason); }
            catch { /* giữ nguyên lỗi gốc; chứng từ DRAFT còn lại sẽ được dọn bằng màn hình đối soát */ }
        }

        private static DataTable Query(string procedure, Action<SqlCommand> bind)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 90 })
            {
                bind(cmd);
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
            }
            return result;
        }

        private static DataTable QueryText(string sql, Action<SqlCommand> bind)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(sql, cn) { CommandType = CommandType.Text, CommandTimeout = 60 })
            {
                bind(cmd);
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
            }
            return result;
        }

        private static string Text(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]).Trim();
        }

        private static void RequireText(string value, string label)
        {
            if (string.IsNullOrWhiteSpace(value)) throw new ArgumentException("Thiếu " + label + ".");
        }

        private static string Truncate(string value, int max) { return value.Length <= max ? value : value.Substring(0, max); }

        private static string Actor()
        {
            try
            {
                string actor = AuthorizationGuard.ActorCode;
                return string.IsNullOrWhiteSpace(actor) ? Environment.UserName : actor;
            }
            catch { return Environment.UserName; }
        }
    }
}
