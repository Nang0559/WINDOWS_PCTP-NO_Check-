using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PCTP.Modules.BaoCao.Infrastructure.Repositories
{
    /// <summary>Một giao dịch kho của LOT linh kiện / bán thành phẩm (nhập, xuất ra SX, hoàn trả, hủy...).</summary>
    public sealed class ComponentLotEventRow
    {
        public long MaterialLotId { get; set; }
        public string LifecycleEventType { get; set; }
        public long? ProductionLotId { get; set; }
        public long? AffectedParentMaterialLotId { get; set; }
        public long? ConsumeEventId { get; set; }
        public long? NgReturnLineId { get; set; }
        public long? HandlingUnitId { get; set; }
        public long? SplitMergeId { get; set; }
        /// <summary>Chứng từ MES.FVN_HandlingUnitOperation (luồng tách/ghép thống nhất); SplitMergeId chỉ dành cho sổ cũ.</summary>
        public long? HuOperationId { get; set; }
        /// <summary>Chi tiết số lượng theo từng LOT của chính thùng này trong chứng từ ("LOTA=20; LOTB=30"); không gán cả thùng cho một LOT.</summary>
        public string HuLotBreakdown { get; set; }
        public string HandlingUnitQr { get; set; }
        public string HandlingUnitCode { get; set; }
        public string PeerHandlingUnits { get; set; }
        public string LineRole { get; set; }
        public string OperationType { get; set; }
        public string MovementType { get; set; }
        public string ReferenceType { get; set; }
        public string ReferenceNo { get; set; }
        public string FromStockState { get; set; }
        public string ToStockState { get; set; }
        public string FromLocation { get; set; }
        public string ToLocation { get; set; }
        public decimal Quantity { get; set; }
        public string UomCode { get; set; }
        public DateTime EventTime { get; set; }
        public string ActorCode { get; set; }
        /// <summary>Số phiếu nhập kho (MES.FVN_MaterialReceipt) nếu giao dịch đi qua phiếu nhập.</summary>
        public string ReceiptNo { get; set; }
        public string PurchaseOrderNo { get; set; }
        public string SupplierName { get; set; }
        /// <summary>Số phiếu xuất/hoàn trả của kho linh kiện (MES.FVN_WhComponentVoucher).</summary>
        public string VoucherNo { get; set; }
        /// <summary>COMPONENT_SUPPLIER_REPLACEMENT: ORIGINAL (lot gốc đã trả NCC), REPLACEMENT (lot NCC giao bù), PENDING (đã nhập, chưa phân bổ), DUE (còn nợ NCC).</summary>
        public string SupplierReplacementRole { get; set; }
        /// <summary>EXACT khi kho đã xác nhận phân bổ; PENDING_ALLOCATION / OUTSTANDING_DEBT khi chưa có cạnh về lot đối ứng.</summary>
        public string LinkConfidence { get; set; }
        public long? AllocationId { get; set; }
        public long? PeerMaterialLotId { get; set; }
        public string PeerLotNo { get; set; }
        public string SupplierCode { get; set; }
        public string DeliveryNoteNo { get; set; }
    }

    public interface IComponentLotLifecycleQuery
    {
        /// <summary>
        /// Vòng đời kho của TẤT CẢ LOT trong cây BOM, chạy một lần (không truy vấn từng LOT).
        /// Kết quả sắp theo MaterialLotId rồi thời gian.
        /// </summary>
        Task<IReadOnlyList<ComponentLotEventRow>> GetAsync(
            string siteCode, IReadOnlyCollection<long> materialLotIds, CancellationToken cancellationToken);
    }

    /// <summary>
    /// Read-only. Đọc MES.FVN_InventoryTransaction của LOT linh kiện kèm số phiếu nhập / PO / nhà cung cấp / phiếu xuất kho.
    /// Lưu ý: xuất linh kiện ra sản xuất KHÔNG phải MovementType ISSUE mà là MOVE (kho → WIP) với ReferenceType
    /// WH_VOUCHER_ISSUE hoặc COMPONENT_TO_WIP; ISSUE từ trạng thái WIP là tiêu hao (đã có ở node BOM).
    /// </summary>
    public sealed class ComponentLotLifecycleRepository : SqlRepositoryBase, IComponentLotLifecycleQuery
    {
        private const int ChunkSize = 500;

        private bool? _hasReceipt;
        private bool? _hasVoucher;
        private bool? _hasConsumedNg;
        private bool? _hasSplitMerge;
        private bool? _hasHuOperation;
        private bool? _hasSupplierReplacement;

        public ComponentLotLifecycleRepository() : this(new SQLPROVIDER()) { }

        public ComponentLotLifecycleRepository(SQLPROVIDER sql)
            : base(
                new PhieuSqlExecutor(sql ?? throw new ArgumentNullException("sql")),
                new UnitOfWork(sql ?? throw new ArgumentNullException("sql")))
        {
        }

        public Task<IReadOnlyList<ComponentLotEventRow>> GetAsync(
            string siteCode, IReadOnlyCollection<long> materialLotIds, CancellationToken cancellationToken)
        {
            var result = new List<ComponentLotEventRow>();
            if (string.IsNullOrWhiteSpace(siteCode) || materialLotIds == null || materialLotIds.Count == 0)
                return Task.FromResult<IReadOnlyList<ComponentLotEventRow>>(result);

            EnsureProbes();
            List<long> ids = materialLotIds.Distinct().ToList();
            for (int offset = 0; offset < ids.Count; offset += ChunkSize)
            {
                cancellationToken.ThrowIfCancellationRequested();
                List<long> chunk = ids.Skip(offset).Take(ChunkSize).ToList();
                LoadChunk(result, siteCode.Trim(), chunk);
            }

            result = result.OrderBy(x => x.MaterialLotId).ThenBy(x => x.EventTime).ToList();
            return Task.FromResult<IReadOnlyList<ComponentLotEventRow>>(result);
        }

        private void EnsureProbes()
        {
            if (_hasReceipt.HasValue && _hasVoucher.HasValue && _hasConsumedNg.HasValue && _hasSplitMerge.HasValue && _hasHuOperation.HasValue && _hasSupplierReplacement.HasValue) return;
            DataTable probe = LoadData(@"
SELECT CASE WHEN OBJECT_ID(N'MES.FVN_MaterialReceiptLine', N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_MaterialReceipt', N'U') IS NOT NULL THEN 1 ELSE 0 END AS HasReceipt,
       CASE WHEN OBJECT_ID(N'MES.FVN_WhComponentVoucherPosting', N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_WhComponentVoucher', N'U') IS NOT NULL THEN 1 ELSE 0 END AS HasVoucher,
       CASE WHEN OBJECT_ID(N'MES.FVN_ComponentNgReturnLine', N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_ComponentNgReturn', N'U') IS NOT NULL THEN 1 ELSE 0 END AS HasConsumedNg,
       CASE WHEN OBJECT_ID(N'MES.FVN_HandlingUnitOperation', N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine', N'U') IS NOT NULL THEN 1 ELSE 0 END AS HasHuOperation,
       CASE WHEN OBJECT_ID(N'MES.FVN_HandlingUnitSplitMergeLine', N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_HandlingUnitSplitMerge', N'U') IS NOT NULL
             AND COL_LENGTH(N'MES.FVN_HandlingUnitMaterialEvent', N'SplitMergeLineId') IS NOT NULL THEN 1 ELSE 0 END AS HasSplitMerge,
       CASE WHEN OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementAllocation', N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementReceipt', N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.FVN_ComponentSupplierReplacementBatch', N'U') IS NOT NULL
             AND OBJECT_ID(N'MES.vw_FVN_ComponentSupplierReplacementDebt', N'V') IS NOT NULL THEN 1 ELSE 0 END AS HasSupplierReplacement");
            _hasReceipt = probe.Rows.Count > 0 && Convert.ToInt32(probe.Rows[0]["HasReceipt"]) == 1;
            _hasVoucher = probe.Rows.Count > 0 && Convert.ToInt32(probe.Rows[0]["HasVoucher"]) == 1;
            _hasConsumedNg = probe.Rows.Count > 0 && Convert.ToInt32(probe.Rows[0]["HasConsumedNg"]) == 1;
            _hasSplitMerge = probe.Rows.Count > 0 && Convert.ToInt32(probe.Rows[0]["HasSplitMerge"]) == 1;
            _hasHuOperation = probe.Rows.Count > 0 && Convert.ToInt32(probe.Rows[0]["HasHuOperation"]) == 1;
            _hasSupplierReplacement = probe.Rows.Count > 0 && Convert.ToInt32(probe.Rows[0]["HasSupplierReplacement"]) == 1;
        }

        private void LoadChunk(List<ComponentLotEventRow> into, string site, List<long> ids)
        {
            var parameters = new List<SqlParameter> { new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = site } };
            var names = new StringBuilder();
            for (int i = 0; i < ids.Count; i++)
            {
                if (i > 0) names.Append(',');
                names.Append("@L").Append(i);
                parameters.Add(new SqlParameter("@L" + i, SqlDbType.BigInt) { Value = ids[i] });
            }

            string receiptCols = _hasReceipt == true
                ? "r.ReceiptNo, po.PurchaseOrderNo, po.SupplierName"
                : "CAST(NULL AS nvarchar(80)) AS ReceiptNo, CAST(NULL AS nvarchar(80)) AS PurchaseOrderNo, CAST(NULL AS nvarchar(250)) AS SupplierName";
            string receiptJoin = _hasReceipt == true ? @"
LEFT JOIN MES.FVN_MaterialReceiptLine rl ON rl.InventoryTransactionId = t.InventoryTransactionId
LEFT JOIN MES.FVN_MaterialReceipt r ON r.MaterialReceiptId = rl.MaterialReceiptId
LEFT JOIN MES.FVN_PurchaseOrder po ON po.PurchaseOrderId = r.PurchaseOrderId" : string.Empty;
            string voucherCols = _hasVoucher == true ? "v.VoucherNo" : "CAST(NULL AS nvarchar(80)) AS VoucherNo";
            string voucherJoin = _hasVoucher == true ? @"
LEFT JOIN MES.FVN_WhComponentVoucherPosting vp ON vp.InventoryTransactionId = t.InventoryTransactionId
LEFT JOIN MES.FVN_WhComponentVoucher v ON v.VoucherId = vp.VoucherId" : string.Empty;

            string sql = @"
SELECT t.MaterialLotId, t.MovementType, t.Quantity, t.UomCode, t.FromLocationNo, t.ToLocationNo,
       t.FromStockState, t.ToStockState, t.ReferenceType, t.ReferenceNo, t.TransactionAtUtc, t.ActorCode,
       " + receiptCols + ", " + voucherCols + @"
FROM MES.FVN_InventoryTransaction t" + receiptJoin + voucherJoin + @"
WHERE t.SiteCode = @Site
  AND t.MaterialLotId IN (" + names + @")
  AND (t.MovementType IN ('RECEIPT','RETURN','ISSUE','SCRAP','ADJUST_IN','ADJUST_OUT','PROD_RECEIPT')
       OR (t.MovementType = 'MOVE' AND t.ReferenceType IN
           ('WH_VOUCHER_ISSUE','WH_VOUCHER_RETURN','COMPONENT_TO_WIP','COMPONENT_REPLACEMENT','COMPONENT_NG_RETURN')))
ORDER BY t.MaterialLotId, t.TransactionAtUtc, t.InventoryTransactionId;";

            DataTable table = LoadData(sql, parameters.ToArray());
            foreach (DataRow r in table.Rows)
            {
                into.Add(new ComponentLotEventRow
                {
                    MaterialLotId = Convert.ToInt64(r["MaterialLotId"]),
                    MovementType = Str(r, "MovementType"),
                    ReferenceType = Str(r, "ReferenceType"),
                    ReferenceNo = Str(r, "ReferenceNo"),
                    FromStockState = Str(r, "FromStockState"),
                    ToStockState = Str(r, "ToStockState"),
                    FromLocation = Str(r, "FromLocationNo"),
                    ToLocation = Str(r, "ToLocationNo"),
                    Quantity = Convert.ToDecimal(r["Quantity"]),
                    UomCode = Str(r, "UomCode"),
                    EventTime = DateTime.SpecifyKind(Convert.ToDateTime(r["TransactionAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                    ActorCode = Str(r, "ActorCode"),
                    ReceiptNo = Str(r, "ReceiptNo"),
                    PurchaseOrderNo = Str(r, "PurchaseOrderNo"),
                    SupplierName = Str(r, "SupplierName"),
                    VoucherNo = Str(r, "VoucherNo")
                });
            }

            // CONSUMED_TRACED là bằng chứng NG sau tiêu hao, không phát sinh InventoryTransaction.
            // Đọc theo cả batch MaterialLotId để không tạo truy vấn riêng cho từng LOT.
            if (_hasConsumedNg == true)
            {
                string ngSql = @"
SELECT l.MaterialLotId,l.ProductionLotId,p.MaterialLotId AS AffectedParentMaterialLotId,
       l.ConsumeEventId,l.NgReturnLineId,l.Quantity,l.CreatedAtUtc,l.CreatedBy,h.NgReturnNo
FROM MES.FVN_ComponentNgReturnLine l
JOIN MES.FVN_ComponentNgReturn h ON h.NgReturnId = l.NgReturnId
JOIN MES.FVN_ProductionLot p ON p.ProductionLotId=l.ProductionLotId AND p.SiteCode=h.SiteCode
WHERE h.SiteCode = @Site AND h.Status<>'CANCELLED'
  AND l.SourceType = 'CONSUMED_TRACED'
  AND l.MaterialLotId IN (" + names + @")
ORDER BY l.MaterialLotId, l.CreatedAtUtc, l.NgReturnLineId;";
                DataTable ng = LoadData(ngSql, parameters.ToArray());
                foreach (DataRow r in ng.Rows)
                {
                    into.Add(new ComponentLotEventRow
                    {
                        MaterialLotId = Convert.ToInt64(r["MaterialLotId"]),
                        LifecycleEventType = "COMPONENT_NG_AFTER_CONSUME",
                        ProductionLotId = r.IsNull("ProductionLotId") ? (long?)null : Convert.ToInt64(r["ProductionLotId"]),
                        AffectedParentMaterialLotId = r.IsNull("AffectedParentMaterialLotId") ? (long?)null : Convert.ToInt64(r["AffectedParentMaterialLotId"]),
                        ConsumeEventId = r.IsNull("ConsumeEventId") ? (long?)null : Convert.ToInt64(r["ConsumeEventId"]),
                        NgReturnLineId = r.IsNull("NgReturnLineId") ? (long?)null : Convert.ToInt64(r["NgReturnLineId"]),
                        MovementType = "NG_AFTER_CONSUME",
                        ReferenceType = "CONSUMED_TRACED",
                        ReferenceNo = Str(r, "NgReturnNo"),
                        Quantity = Convert.ToDecimal(r["Quantity"]),
                        EventTime = DateTime.SpecifyKind(Convert.ToDateTime(r["CreatedAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                        ActorCode = Str(r, "CreatedBy")
                    });
                }
            }

            // Giao bù từ NCC không có movement riêng: hàng lỗi đã ISSUE trả NCC (192), hàng bù là RECEIPT mới.
            // Cạnh lot gốc <-> lot bù chỉ lấy từ bảng phân bổ đã xác nhận (EXACT); hàng đã nhập chưa phân bổ
            // và dòng còn nợ NCC chỉ hiện ở chính lot đó, không suy đoán cạnh. Một query cho mỗi nhóm, theo batch MaterialLotId.
            if (_hasSupplierReplacement == true)
            {
                var idSet = new HashSet<long>(ids);
                string allocSql = @"
SELECT a.AllocationId,a.Quantity,a.CreatedBy,t.TransactionAtUtc AS ReceiptAtUtc,h.NgReturnNo,
       l.MaterialLotId AS OriginalLotId,mlo.LotNo AS OriginalLotNo,
       r.MaterialLotId AS ReplacementLotId,mlr.LotNo AS ReplacementLotNo,
       b.SupplierCode,b.DeliveryNoteNo
FROM MES.FVN_ComponentSupplierReplacementAllocation a
JOIN MES.FVN_ComponentSupplierReplacementReceipt r ON r.BatchReceiptId=a.BatchReceiptId
JOIN MES.FVN_ComponentSupplierReplacementBatch b ON b.BatchId=r.BatchId
JOIN MES.FVN_ComponentNgReturnLine l ON l.NgReturnLineId=a.NgReturnLineId
JOIN MES.FVN_ComponentNgReturn h ON h.NgReturnId=l.NgReturnId
JOIN MES.FVN_MaterialLot mlo ON mlo.MaterialLotId=l.MaterialLotId
JOIN MES.FVN_MaterialLot mlr ON mlr.MaterialLotId=r.MaterialLotId
JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=r.ReceiptTransactionId
WHERE a.SiteCode=@Site AND a.VoidedAtUtc IS NULL
  AND (l.MaterialLotId IN (" + names + @") OR r.MaterialLotId IN (" + names + @"))
ORDER BY a.AllocationId;";
                foreach (DataRow r in LoadData(allocSql, parameters.ToArray()).Rows)
                {
                    long originalId = Convert.ToInt64(r["OriginalLotId"]);
                    long replacementId = Convert.ToInt64(r["ReplacementLotId"]);
                    DateTime at = DateTime.SpecifyKind(Convert.ToDateTime(r["ReceiptAtUtc"]), DateTimeKind.Utc).ToLocalTime();
                    long allocationId = Convert.ToInt64(r["AllocationId"]);
                    if (idSet.Contains(originalId))
                        into.Add(NewSupplierReplacementRow(originalId, "ORIGINAL", "EXACT", allocationId, replacementId, Str(r, "ReplacementLotNo"),
                            Convert.ToDecimal(r["Quantity"]), at, Str(r, "CreatedBy"), Str(r, "NgReturnNo"), Str(r, "SupplierCode"), Str(r, "DeliveryNoteNo")));
                    if (idSet.Contains(replacementId))
                        into.Add(NewSupplierReplacementRow(replacementId, "REPLACEMENT", "EXACT", allocationId, originalId, Str(r, "OriginalLotNo"),
                            Convert.ToDecimal(r["Quantity"]), at, Str(r, "CreatedBy"), Str(r, "NgReturnNo"), Str(r, "SupplierCode"), Str(r, "DeliveryNoteNo")));
                }

                string pendingSql = @"
SELECT r.MaterialLotId,r.Quantity-ISNULL(x.Allocated,0) AS PendingQty,t.TransactionAtUtc AS ReceiptAtUtc,
       r.RegisteredBy,b.SupplierCode,b.DeliveryNoteNo
FROM MES.FVN_ComponentSupplierReplacementReceipt r
JOIN MES.FVN_ComponentSupplierReplacementBatch b ON b.BatchId=r.BatchId
JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=r.ReceiptTransactionId
OUTER APPLY (SELECT SUM(a.Quantity) AS Allocated FROM MES.FVN_ComponentSupplierReplacementAllocation a
             WHERE a.BatchReceiptId=r.BatchReceiptId AND a.VoidedAtUtc IS NULL) x
WHERE r.SiteCode=@Site AND r.MaterialLotId IN (" + names + @")
  AND r.Quantity-ISNULL(x.Allocated,0)>0
ORDER BY r.BatchReceiptId;";
                foreach (DataRow r in LoadData(pendingSql, parameters.ToArray()).Rows)
                {
                    into.Add(NewSupplierReplacementRow(Convert.ToInt64(r["MaterialLotId"]), "PENDING", "PENDING_ALLOCATION", null, null, null,
                        Convert.ToDecimal(r["PendingQty"]),
                        DateTime.SpecifyKind(Convert.ToDateTime(r["ReceiptAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                        Str(r, "RegisteredBy"), null, Str(r, "SupplierCode"), Str(r, "DeliveryNoteNo")));
                }

                string dueSql = @"
SELECT d.MaterialLotId,d.OutstandingQty,d.NgReturnNo,d.SupplierCode,d.DispositionAtUtc
FROM MES.vw_FVN_ComponentSupplierReplacementDebt d
WHERE d.SiteCode=@Site AND d.OutstandingQty>0 AND d.MaterialLotId IN (" + names + @")
ORDER BY d.MaterialLotId,d.DispositionAtUtc,d.NgReturnLineId;";
                foreach (DataRow r in LoadData(dueSql, parameters.ToArray()).Rows)
                {
                    into.Add(NewSupplierReplacementRow(Convert.ToInt64(r["MaterialLotId"]), "DUE", "OUTSTANDING_DEBT", null, null, null,
                        Convert.ToDecimal(r["OutstandingQty"]),
                        r.IsNull("DispositionAtUtc") ? DateTime.MaxValue : DateTime.SpecifyKind(Convert.ToDateTime(r["DispositionAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                        null, Str(r, "NgReturnNo"), Str(r, "SupplierCode"), null));
                }
            }

            // Split/merge chỉ đổi cấp HandlingUnit, không có InventoryTransaction.
            // Đọc sự kiện hai phía và gom các thùng đối ứng ở cấp thao tác để không tạo cạnh LOT chéo.
            if (_hasSplitMerge == true)
            {
                string splitSql = @"
SELECT e.MaterialLotId,e.EventType,e.Quantity,e.EventAtUtc,e.ActorCode,e.ReferenceNo,
       h.SplitMergeId,h.OperationType,l.LineRole,hu.HandlingUnitId,hu.ContainerCode,hu.QrPayload,
       STUFF((
           SELECT N', ' + peerHu.ContainerCode + N' [' + peerHu.QrPayload + N']'
           FROM MES.FVN_HandlingUnitSplitMergeLine peer
           JOIN MES.FVN_HandlingUnit peerHu ON peerHu.HandlingUnitId=peer.HandlingUnitId
           WHERE peer.SplitMergeId=h.SplitMergeId AND peer.LineRole<>l.LineRole
           ORDER BY peer.LineSeq
           FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,2,N'') AS PeerHandlingUnits
FROM MES.FVN_HandlingUnitMaterialEvent e
JOIN MES.FVN_HandlingUnitSplitMergeLine l ON l.SplitMergeLineId=e.SplitMergeLineId
JOIN MES.FVN_HandlingUnitSplitMerge h ON h.SplitMergeId=l.SplitMergeId AND h.Status='POSTED'
JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=e.HandlingUnitId
WHERE e.SiteCode=@Site AND e.MaterialLotId IN (" + names + @")
  AND e.EventType IN ('SPLIT_OUT','SPLIT_IN','MERGE_OUT','MERGE_IN')
ORDER BY e.MaterialLotId,e.EventAtUtc,e.HandlingUnitMaterialEventId;";
                DataTable split = LoadData(splitSql, parameters.ToArray());
                foreach (DataRow r in split.Rows)
                {
                    string operation = Str(r, "OperationType");
                    into.Add(new ComponentLotEventRow
                    {
                        MaterialLotId = Convert.ToInt64(r["MaterialLotId"]),
                        LifecycleEventType = string.Equals(operation, "SPLIT", StringComparison.OrdinalIgnoreCase)
                            ? "COMPONENT_SPLIT" : "COMPONENT_MERGE",
                        MovementType = Str(r, "EventType"),
                        ReferenceType = operation,
                        ReferenceNo = Str(r, "ReferenceNo"),
                        Quantity = Convert.ToDecimal(r["Quantity"]),
                        EventTime = DateTime.SpecifyKind(Convert.ToDateTime(r["EventAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                        ActorCode = Str(r, "ActorCode"),
                        HandlingUnitId = Convert.ToInt64(r["HandlingUnitId"]),
                        SplitMergeId = Convert.ToInt64(r["SplitMergeId"]),
                        HandlingUnitQr = Str(r, "QrPayload"),
                        HandlingUnitCode = Str(r, "ContainerCode"),
                        PeerHandlingUnits = Str(r, "PeerHandlingUnits"),
                        LineRole = Str(r, "LineRole"),
                        OperationType = operation
                    });
                }
            }

            // Luồng thống nhất (migration 297+): tách/ghép ghi MES.FVN_HandlingUnitOperation/Line, KHÔNG ghi sổ cũ ở trên.
            // Mỗi dòng LOT của chứng từ là một sự kiện của đúng LOT đó; thùng nhiều LOT hiện đủ số lượng từng LOT (HuLotBreakdown).
            if (_hasHuOperation == true)
            {
                string operationSql = @"
SELECT l.MaterialLotId,
       CASE WHEN o.OperationType='SPLIT' THEN CASE WHEN l.LineRole='SOURCE' THEN 'SPLIT_OUT' ELSE 'SPLIT_IN' END
            ELSE CASE WHEN l.LineRole='SOURCE' THEN 'MERGE_OUT' ELSE 'MERGE_IN' END END AS EventType,
       l.Quantity,ISNULL(o.PostedAtUtc,o.CreatedAtUtc) AS EventAtUtc,ISNULL(o.PostedBy,o.CreatedBy) AS ActorCode,
       CONVERT(nvarchar(80),o.OperationId) AS ReferenceNo,o.OperationId,o.OperationType,l.LineRole,
       hu.HandlingUnitId,hu.ContainerCode,hu.QrPayload,
       STUFF((SELECT N', ' + p.ContainerCode + N' [' + p.QrPayload + N']'
              FROM (SELECT DISTINCT peerHu.ContainerCode,peerHu.QrPayload
                    FROM MES.FVN_HandlingUnitOperationLine peer
                    JOIN MES.FVN_HandlingUnit peerHu ON peerHu.HandlingUnitId=peer.HandlingUnitId
                    WHERE peer.OperationId=o.OperationId AND peer.LineRole<>l.LineRole) p
              ORDER BY p.ContainerCode
              FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,2,N'') AS PeerHandlingUnits,
       STUFF((SELECT N'; ' + ml.LotNo + N'=' + CONVERT(nvarchar(40),CONVERT(decimal(19,3),own.Quantity))
              FROM MES.FVN_HandlingUnitOperationLine own
              JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=own.MaterialLotId
              WHERE own.OperationId=o.OperationId AND own.HandlingUnitId=l.HandlingUnitId AND own.LineRole=l.LineRole
              ORDER BY ml.LotNo
              FOR XML PATH(''),TYPE).value('.','nvarchar(max)'),1,2,N'') AS HuLotBreakdown
FROM MES.FVN_HandlingUnitOperationLine l
JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId AND o.OperationStatus='POSTED' AND o.OperationType IN ('SPLIT','MERGE')
JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=l.HandlingUnitId
WHERE o.SiteCode=@Site AND l.MaterialLotId IN (" + names + @")
ORDER BY l.MaterialLotId,ISNULL(o.PostedAtUtc,o.CreatedAtUtc),l.OperationLineId;";
                DataTable operations = LoadData(operationSql, parameters.ToArray());
                foreach (DataRow r in operations.Rows)
                {
                    string operation = Str(r, "OperationType");
                    into.Add(new ComponentLotEventRow
                    {
                        MaterialLotId = Convert.ToInt64(r["MaterialLotId"]),
                        LifecycleEventType = string.Equals(operation, "SPLIT", StringComparison.OrdinalIgnoreCase)
                            ? "COMPONENT_SPLIT" : "COMPONENT_MERGE",
                        MovementType = Str(r, "EventType"),
                        ReferenceType = operation,
                        ReferenceNo = Str(r, "ReferenceNo"),
                        Quantity = Convert.ToDecimal(r["Quantity"]),
                        EventTime = DateTime.SpecifyKind(Convert.ToDateTime(r["EventAtUtc"]), DateTimeKind.Utc).ToLocalTime(),
                        ActorCode = Str(r, "ActorCode"),
                        HandlingUnitId = Convert.ToInt64(r["HandlingUnitId"]),
                        HuOperationId = Convert.ToInt64(r["OperationId"]),
                        HandlingUnitQr = Str(r, "QrPayload"),
                        HandlingUnitCode = Str(r, "ContainerCode"),
                        PeerHandlingUnits = Str(r, "PeerHandlingUnits"),
                        HuLotBreakdown = Str(r, "HuLotBreakdown"),
                        LineRole = Str(r, "LineRole"),
                        OperationType = operation
                    });
                }
            }
        }

        private static ComponentLotEventRow NewSupplierReplacementRow(long materialLotId, string role, string confidence, long? allocationId,
            long? peerLotId, string peerLotNo, decimal quantity, DateTime eventTime, string actor, string referenceNo, string supplierCode, string deliveryNoteNo)
        {
            return new ComponentLotEventRow
            {
                MaterialLotId = materialLotId,
                LifecycleEventType = "COMPONENT_SUPPLIER_REPLACEMENT",
                SupplierReplacementRole = role,
                LinkConfidence = confidence,
                AllocationId = allocationId,
                PeerMaterialLotId = peerLotId,
                PeerLotNo = peerLotNo,
                MovementType = "SUPPLIER_REPLACEMENT_" + role,
                ReferenceType = "SUPPLIER_REPLACEMENT",
                ReferenceNo = referenceNo,
                Quantity = quantity,
                EventTime = eventTime,
                ActorCode = actor,
                SupplierCode = supplierCode,
                DeliveryNoteNo = deliveryNoteNo
            };
        }

        private static string Str(DataRow r, string c) =>
            r.Table.Columns.Contains(c) && r[c] != DBNull.Value ? Convert.ToString(r[c]).Trim() : string.Empty;
    }
}
