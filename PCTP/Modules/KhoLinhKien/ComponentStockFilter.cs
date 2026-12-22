using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;
using PCTP.Modules.NhapKho.ComponentReceiving;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>Bộ lọc tra cứu tồn kho linh kiện PART. Trường để trống = không lọc.</summary>
    public sealed class ComponentStockFilter
    {
        public string SiteCode { get; set; }
        public string PartNo { get; set; }
        public string LotNo { get; set; }
        /// <summary>Tìm theo kho / giá đỡ / số slot / vị trí MES.</summary>
        public string SlotText { get; set; }
        public bool IncludeZero { get; set; }
    }

    public interface IComponentStockRepository
    {
        DataTable Search(ComponentStockFilter filter);
        DataTable ListParts(string siteCode);
        DataTable ListSites();
        DataTable ListTransfers(string siteCode);
        DataTable ListTems(long materialLotId);
        DataTable Transfer(string siteCode, string transferNo, long materialLotId, int fromSlotId, int toSlotId,
            decimal quantity, string actor, string idempotencyKey, string reason);
    }

    public interface IComponentStockService
    {
        /// <summary>Tồn kho linh kiện PART theo PartNo / LOT / Site / Slot (WAREHOUSE.COMPONENT_STOCK).</summary>
        DataTable Search(ComponentStockFilter filter);
        DataTable ListParts(string siteCode);
        DataTable ListSites();
        /// <summary>Slot PART đang hoạt động của Site (đích điều chuyển).</summary>
        DataTable ListSlots(string siteCode);
        DataTable ListTransfers(string siteCode);
        /// <summary>Các tem (nhãn) của một LOT: số tem, PO/dòng, SL phát hành / đã nhận, trạng thái.</summary>
        DataTable ListTems(long materialLotId);
        DataTable Transfer(string siteCode, string transferNo, long materialLotId, int fromSlotId, int toSlotId,
            decimal quantity, string reason, string idempotencyKey);
    }

    public sealed class ComponentStockRepository : IComponentStockRepository
    {
        // 221: một LOT (MaterialLot) gom nhiều tem (ComponentLot), nên thông tin tem được gộp bằng OUTER APPLY (một dòng cho mỗi LOT) —
        // nối thẳng ComponentLot sẽ nhân số tồn lên bằng số tem.
        // Chỉ tính các Location thuộc khu PART; số dư lấy từ sổ tồn MES chuẩn. Tồn theo Location (= Kho) nên mỗi dòng tồn chỉ xuất hiện một lần
        // (Slot/Rack hiển thị là Slot đại diện của Location) — không nối tồn với từng Slot để tránh nhân số lượng (migration 096).
        private const string StockSql = @"
SELECT TOP (5000)
       b.SiteCode, b.PartNo, ip.Description AS PartDescription, CONVERT(varchar(10),'PART') AS PartArea, ip.UnitMeas,
       ml.MaterialLotId, ml.LotNo, ml.LotStatus,
       cl.SupplierCode, po.PurchaseOrderNo, ISNULL(tc.TemCount, 0) AS TemCount,
       s.SlotId, w.Name AS WarehouseName, r.RackName, s.SlotNumber, b.LocationNo,
       b.StockState, b.OnHandQty, b.ReservedQty, b.OnHandQty - b.ReservedQty AS AvailableQty,
       COALESCE(receipt.ArrivalDateUtc,cl.LotIssueDate) AS FifoDate, b.UpdatedAtUtc,
       huInfo.ContainerCode, huInfo.LabelId, huInfo.QrPayload AS HuQrPayload, huInfo.HandlingUnitStatus
FROM MES.FVN_InventoryBalance b
JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=b.SiteCode AND ip.PartNo=b.PartNo
LEFT JOIN MES.FVN_MaterialLot ml ON ml.SiteCode = b.SiteCode AND ml.PartNo = b.PartNo AND ml.MaterialLotId = b.MaterialLotId
JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
 AND la.AreaCount = 1 AND la.AreaCode = 'PART'
LEFT JOIN dbo.FVN_Slot s ON s.SiteCode = la.SiteCode AND s.SlotId = la.RepresentativeSlotId
LEFT JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
OUTER APPLY (SELECT MIN(c.SupplierCode) AS SupplierCode, MIN(c.LotIssueDate) AS LotIssueDate
               FROM MES.FVN_ComponentLot c
              WHERE c.SiteCode=b.SiteCode AND c.PartNo=b.PartNo AND c.LotNo=ml.LotNo
                AND c.Status <> 'CANCELLED') cl
OUTER APPLY (SELECT MAX(cr.ReceivedAtUtc) AS ArrivalDateUtc
               FROM MES.FVN_ComponentLot c
               JOIN MES.FVN_ComponentReceiptLine cr ON cr.ComponentLotId=c.ComponentLotId
              WHERE c.SiteCode=b.SiteCode AND c.PartNo=b.PartNo AND c.LotNo=ml.LotNo) receipt
-- Count HU rows directly: migration 380 may remove vw_FVN_ComponentTemStatus.
-- ComponentLot is the compatibility bridge for databases where HU/ComponentLot MaterialLotId backfill is incomplete.
OUTER APPLY (SELECT COUNT(DISTINCT hu.HandlingUnitId) AS TemCount
               FROM MES.FVN_ComponentLot c
               JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=c.HandlingUnitId
              WHERE c.SiteCode=b.SiteCode AND c.PartNo=b.PartNo AND c.LotNo=ml.LotNo
                AND hu.HandlingUnitStatus <> 'VOID') tc
OUTER APPLY (SELECT TOP (1) hu.ContainerCode,hu.LabelId,hu.QrPayload,hu.HandlingUnitStatus
               FROM MES.FVN_ComponentLot c
               JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=c.HandlingUnitId
              WHERE c.SiteCode=b.SiteCode AND c.PartNo=b.PartNo AND c.LotNo=ml.LotNo
                AND hu.HandlingUnitStatus<>'VOID'
              ORDER BY hu.HandlingUnitId DESC) huInfo
OUTER APPLY (SELECT STUFF((SELECT DISTINCT N', ' + h2.PurchaseOrderNo
                             FROM MES.FVN_ComponentLot c2
                             JOIN MES.FVN_ComponentPurchaseOrderLine l2 ON l2.PurchaseOrderLineId = c2.PurchaseOrderLineId
                             JOIN MES.FVN_ComponentPurchaseOrder h2 ON h2.PurchaseOrderId = l2.PurchaseOrderId
                            WHERE c2.SiteCode=b.SiteCode AND c2.PartNo=b.PartNo AND c2.LotNo=ml.LotNo
                              AND c2.Status <> 'CANCELLED'
                              FOR XML PATH(N''), TYPE).value('.', 'nvarchar(400)'), 1, 2, N'') AS PurchaseOrderNo) po
WHERE (@SiteCode IS NULL OR b.SiteCode = @SiteCode)
  AND (@PartNo IS NULL OR b.PartNo LIKE @PartNo ESCAPE N'\')
  AND (@LotNo IS NULL OR ml.LotNo LIKE @LotNo ESCAPE N'\')
  AND (@Slot IS NULL OR CONCAT(w.Name, N' ', r.RackName, N' ', CONVERT(nvarchar(30), s.SlotNumber), N' ', b.LocationNo)
        LIKE @Slot ESCAPE N'\')
  AND (@IncludeZero = 1 OR b.OnHandQty > 0)
ORDER BY b.SiteCode, b.PartNo, ml.LotNo, w.Name, r.RackName, s.SlotNumber;";

        private const string SiteSql =
            "SELECT SiteCode, SiteName FROM dbo.vFVN_Site WHERE SiteStatus = N'OK' ORDER BY SiteCode;";

        private const string PartSql = @"
SELECT DISTINCT ip.PartNo, ip.Description AS PartDescription, ip.UnitMeas
FROM IFS.FVN_InventoryPart ip
WHERE ip.SiteCode=@SiteCode
  AND EXISTS
  (
      SELECT 1
      FROM MES.FVN_InventoryBalance b
      JOIN MES.vw_FVN_LocationArea la ON la.SiteCode=b.SiteCode AND la.LocationNo=b.LocationNo
          AND la.AreaCount=1 AND la.AreaCode='PART'
      WHERE b.SiteCode=ip.SiteCode AND b.PartNo=ip.PartNo
  )
ORDER BY ip.PartNo;";

        private const string TransferSql = @"
SELECT TOP (200)
       t.ComponentLotTransferId, t.InventoryTransactionId, t.TransferredAtUtc, t.TransferNo, t.SiteCode,
       t.PartNo, ip.Description AS PartDescription, ip.UnitMeas, ml.LotNo, t.Quantity,
       fw.Name + N' / ' + fr.RackName + N' / ' + CONVERT(nvarchar(30), fs.SlotNumber) AS FromSlot,
       tw.Name + N' / ' + tr.RackName + N' / ' + CONVERT(nvarchar(30), ts.SlotNumber) AS ToSlot,
       t.Reason, t.TransferredBy
FROM MES.FVN_ComponentLotTransfer t
JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=t.SiteCode AND ml.PartNo=t.PartNo AND ml.MaterialLotId=t.MaterialLotId
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=t.SiteCode AND ip.PartNo=t.PartNo
JOIN dbo.FVN_Slot fs ON fs.SiteCode = t.SiteCode AND fs.SlotId = t.FromSlotId
JOIN dbo.FVN_Rack fr ON fr.SiteCode = fs.SiteCode AND fr.RackId = fs.RackId
JOIN dbo.FVN_Warehouse fw ON fw.SiteCode = fr.SiteCode AND fw.WarehouseId = fr.WarehouseId
JOIN dbo.FVN_Slot ts ON ts.SiteCode = t.SiteCode AND ts.SlotId = t.ToSlotId
JOIN dbo.FVN_Rack tr ON tr.SiteCode = ts.SiteCode AND tr.RackId = ts.RackId
JOIN dbo.FVN_Warehouse tw ON tw.SiteCode = tr.SiteCode AND tw.WarehouseId = tr.WarehouseId
WHERE t.SiteCode = @SiteCode
ORDER BY t.TransferredAtUtc DESC, t.ComponentLotTransferId DESC;";

        private const string TransferHistoryWithoutLotKeySql = @"
SELECT TOP (200)
       t.ComponentLotTransferId, t.InventoryTransactionId, t.TransferredAtUtc, t.TransferNo, t.SiteCode,
       t.PartNo, ip.Description AS PartDescription, ip.UnitMeas, CAST(NULL AS nvarchar(120)) AS LotNo, t.Quantity,
       fw.Name + N' / ' + fr.RackName + N' / ' + CONVERT(nvarchar(30), fs.SlotNumber) AS FromSlot,
       tw.Name + N' / ' + tr.RackName + N' / ' + CONVERT(nvarchar(30), ts.SlotNumber) AS ToSlot,
       t.Reason, t.TransferredBy
FROM MES.FVN_ComponentLotTransfer t
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=t.SiteCode AND ip.PartNo=t.PartNo
JOIN dbo.FVN_Slot fs ON fs.SiteCode=t.SiteCode AND fs.SlotId=t.FromSlotId
JOIN dbo.FVN_Rack fr ON fr.SiteCode=fs.SiteCode AND fr.RackId=fs.RackId
JOIN dbo.FVN_Warehouse fw ON fw.SiteCode=fr.SiteCode AND fw.WarehouseId=fr.WarehouseId
JOIN dbo.FVN_Slot ts ON ts.SiteCode=t.SiteCode AND ts.SlotId=t.ToSlotId
JOIN dbo.FVN_Rack tr ON tr.SiteCode=ts.SiteCode AND tr.RackId=ts.RackId
JOIN dbo.FVN_Warehouse tw ON tw.SiteCode=tr.SiteCode AND tw.WarehouseId=tr.WarehouseId
WHERE t.SiteCode=@SiteCode
ORDER BY t.TransferredAtUtc DESC,t.ComponentLotTransferId DESC;";

        private const string TemSql = @"
-- 234: danh sách tem đọc theo THÙNG (tem nhận hàng, tem con sau tách, tem đích sau ghép) để thấy SL còn lại và quan hệ tem gốc → tem con.
-- Tem đã phát hành nhưng chưa có thùng (chưa nhận / đã hủy) vẫn hiện ở nhánh UNION ALL phía dưới.
SELECT t.HandlingUnitId, t.ComponentLotId, t.SiteCode, t.PartNo, t.LotNo, t.TemNo,
       CASE t.TemKind WHEN 'SPLIT_CHILD' THEN N'Tem con (tách)' WHEN 'MERGE_TARGET' THEN N'Tem đích (ghép)' ELSE N'Tem nhận hàng' END AS TemKind,
       t.TemStateText AS TemStatus, t.LabelQty AS IssuedQty, t.ReceivedQty,
       t.EffectivePackedQty, t.PartNotIssuedQty, t.WipRemainingQty,
       t.SourceTemQr, t.DerivedTemQr, t.OpenCombineNo, t.HeldByOpenCombineQty,
       po.PurchaseOrderNo, pl.[LineNo], c.SupplierCode, c.LotIssueDate, t.QrPayload
FROM MES.vw_FVN_ComponentTemStatus t
LEFT JOIN MES.FVN_ComponentLot c ON c.ComponentLotId = t.ComponentLotId
LEFT JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId = c.PurchaseOrderLineId
LEFT JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId = pl.PurchaseOrderId
WHERE t.MaterialLotId = @MaterialLotId
UNION ALL
SELECT CAST(NULL AS bigint), c.ComponentLotId, c.SiteCode, c.PartNo, c.LotNo, c.TemNo,
       N'Tem nhận hàng', c.Status, c.IssuedQty, c.ReceivedQty,
       CAST(0 AS decimal(19,6)), CAST(0 AS decimal(19,6)), CAST(0 AS decimal(19,6)),
       CAST(NULL AS nvarchar(1000)), CAST(NULL AS nvarchar(1000)), CAST(NULL AS nvarchar(400)), CAST(0 AS decimal(19,6)),
       po.PurchaseOrderNo, pl.[LineNo], c.SupplierCode, c.LotIssueDate, c.QrPayload
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId = c.PurchaseOrderLineId
JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId = pl.PurchaseOrderId
WHERE c.MaterialLotId = @MaterialLotId
  AND NOT EXISTS (SELECT 1 FROM MES.FVN_HandlingUnit h WHERE h.QrPayload = c.QrPayload)
ORDER BY TemNo, QrPayload;";

        private const string TemFallbackSql = @"
SELECT hu.HandlingUnitId, c.ComponentLotId, hu.SiteCode, hu.PartNo, ml.LotNo, c.TemNo,
       N'Tem nhận hàng' AS TemKind, hu.HandlingUnitStatus AS TemStatus,
       ISNULL(c.IssuedQty, CAST(0 AS decimal(19,6))) AS IssuedQty,
       ISNULL(c.ReceivedQty, CAST(0 AS decimal(19,6))) AS ReceivedQty,
       CAST(0 AS decimal(19,6)) AS EffectivePackedQty,
       CAST(0 AS decimal(19,6)) AS PartNotIssuedQty,
       CAST(0 AS decimal(19,6)) AS WipRemainingQty,
       CAST(NULL AS nvarchar(1000)) AS SourceTemQr, CAST(NULL AS nvarchar(1000)) AS DerivedTemQr,
       CAST(NULL AS nvarchar(400)) AS OpenCombineNo, CAST(0 AS decimal(19,6)) AS HeldByOpenCombineQty,
       po.PurchaseOrderNo, pl.[LineNo], c.SupplierCode, c.LotIssueDate, hu.QrPayload
FROM MES.FVN_HandlingUnit hu
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=hu.MaterialLotId
LEFT JOIN MES.FVN_ComponentLot c ON c.QrPayload=hu.QrPayload
LEFT JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId=c.PurchaseOrderLineId
LEFT JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=pl.PurchaseOrderId
WHERE hu.MaterialLotId=@MaterialLotId AND hu.HandlingUnitStatus<>'VOID'
UNION ALL
SELECT CAST(NULL AS bigint), c.ComponentLotId, c.SiteCode, c.PartNo, c.LotNo, c.TemNo,
       N'Tem PO chưa có HU', c.Status, c.IssuedQty, c.ReceivedQty,
       CAST(0 AS decimal(19,6)), CAST(0 AS decimal(19,6)), CAST(0 AS decimal(19,6)),
       CAST(NULL AS nvarchar(1000)), CAST(NULL AS nvarchar(1000)), CAST(NULL AS nvarchar(400)), CAST(0 AS decimal(19,6)),
       po.PurchaseOrderNo, pl.[LineNo], c.SupplierCode, c.LotIssueDate, c.QrPayload
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId=c.PurchaseOrderLineId
JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=pl.PurchaseOrderId
WHERE c.MaterialLotId=@MaterialLotId AND NOT EXISTS (SELECT 1 FROM MES.FVN_HandlingUnit hu WHERE hu.QrPayload=c.QrPayload)
ORDER BY TemNo, QrPayload;";

        private readonly string _connectionString;

        public ComponentStockRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable Search(ComponentStockFilter filter)
        {
            return Fill(StockSql, c =>
            {
                c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = NullIfBlank(filter.SiteCode);
                c.Parameters.Add("@PartNo", SqlDbType.NVarChar, 210).Value = Like(filter.PartNo);
                c.Parameters.Add("@LotNo", SqlDbType.NVarChar, 250).Value = Like(filter.LotNo);
                c.Parameters.Add("@Slot", SqlDbType.NVarChar, 400).Value = Like(filter.SlotText);
                c.Parameters.Add("@IncludeZero", SqlDbType.Bit).Value = filter.IncludeZero;
            });
        }

        public DataTable ListSites() { return Fill(SiteSql, null); }

        public DataTable ListParts(string siteCode)
        {
            return Fill(PartSql, c => c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode);
        }

        public DataTable ListTems(long materialLotId)
        {
            try
            {
                return Fill(TemSql, c => c.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId);
            }
            catch (SqlException ex) when (ex.Number == 208)
            {
                // Migration 380 may remove the convenience view. Persisted HU/ComponentLot rows remain the source of truth.
                return Fill(TemFallbackSql, c => c.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId);
            }
        }

        public DataTable ListTransfers(string siteCode)
        {
            try
            {
                return Fill(TransferSql, c => c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode);
            }
            catch (SqlException ex) when (ex.Number == 207)
            {
                // Legacy/partially upgraded transfer tables may not expose the canonical LOT key yet.
                // Keep the read-only history visible; transfer writes still require the canonical key and SP validation.
                return Fill(TransferHistoryWithoutLotKeySql,
                    c => c.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode);
            }
        }

        public DataTable Transfer(string siteCode, string transferNo, long materialLotId, int fromSlotId, int toSlotId,
            decimal quantity, string actor, string idempotencyKey, string reason)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentLot_Transfer", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 90;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@TransferNo", SqlDbType.NVarChar, 80).Value = transferNo;
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = materialLotId;
                cmd.Parameters.Add("@FromSlotId", SqlDbType.Int).Value = fromSlotId;
                cmd.Parameters.Add("@ToSlotId", SqlDbType.Int).Value = toSlotId;
                var qty = cmd.Parameters.Add("@Quantity", SqlDbType.Decimal);
                qty.Precision = 19;
                qty.Scale = 6;
                qty.Value = quantity;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 170).Value = idempotencyKey;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 300).Value =
                    string.IsNullOrWhiteSpace(reason) ? (object)DBNull.Value : reason;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        private static object NullIfBlank(string value)
        {
            return string.IsNullOrWhiteSpace(value) ? (object)DBNull.Value : value.Trim().ToUpperInvariant();
        }

        /// <summary>Chuyển ô tìm kiếm thành mẫu LIKE '%x%' và vô hiệu hóa ký tự đại diện do người dùng gõ.</summary>
        private static object Like(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return DBNull.Value;
            string escaped = value.Trim()
                .Replace("\\", "\\\\").Replace("%", "\\%").Replace("_", "\\_").Replace("[", "\\[");
            return "%" + escaped + "%";
        }

        private DataTable Fill(string sql, Action<SqlCommand> bind)
        {
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                if (bind != null) bind(cmd);
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }
    }

    public sealed class ComponentStockService : IComponentStockService
    {
        public const string StockFunction = "WAREHOUSE.COMPONENT_STOCK";
        public const string TransferFunction = "WAREHOUSE.COMPONENT_TRANSFER";

        private readonly IComponentStockRepository _repository;
        private readonly IComponentSlotLookupRepository _slots;

        public ComponentStockService(IComponentStockRepository repository, IComponentSlotLookupRepository slots)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
            _slots = slots ?? throw new ArgumentNullException(nameof(slots));
        }

        public DataTable Search(ComponentStockFilter filter)
        {
            if (filter == null) filter = new ComponentStockFilter();
            var session = AuthorizationGuard.Demand(StockFunction, "VIEW");
            string site = string.IsNullOrWhiteSpace(filter.SiteCode) ? null : filter.SiteCode.Trim().ToUpperInvariant();
            if (site != null) AuthorizationGuard.DemandScope(StockFunction, "SITE", site, site);

            filter.SiteCode = site;
            DataTable table = _repository.Search(filter);

            // Không chọn Site: chỉ giữ dòng thuộc Site mà tài khoản có phạm vi dữ liệu.
            for (int i = table.Rows.Count - 1; i >= 0; i--)
            {
                string rowSite = Convert.ToString(table.Rows[i]["SiteCode"]);
                if (!session.HasDataScope(StockFunction, "SITE", rowSite, rowSite))
                    table.Rows.RemoveAt(i);
            }
            table.AcceptChanges();
            return table;
        }

        public DataTable ListSites()
        {
            var session = AuthorizationGuard.Demand(StockFunction, "VIEW");
            DataTable table = _repository.ListSites();
            for (int i = table.Rows.Count - 1; i >= 0; i--)
            {
                string site = Convert.ToString(table.Rows[i]["SiteCode"]);
                if (!session.HasDataScope(StockFunction, "SITE", site, site))
                    table.Rows.RemoveAt(i);
            }
            table.AcceptChanges();
            return table;
        }

        public DataTable ListParts(string siteCode)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            if (site.Length == 0) return new DataTable();
            AuthorizationGuard.DemandScope(StockFunction, "SITE", site, site);
            return _repository.ListParts(site);
        }

        public DataTable ListSlots(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) return new DataTable();
            string site = siteCode.Trim().ToUpperInvariant();
            // Danh sách slot đích chỉ phục vụ việc ghi điều chuyển → cần quyền CONFIRM chứ không chỉ VIEW.
            AuthorizationGuard.DemandActionAndScope(TransferFunction, "CONFIRM", "SITE", site, site);
            return _slots.GetActiveSlots(site);
        }

        public DataTable ListTransfers(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) return new DataTable();
            string site = siteCode.Trim().ToUpperInvariant();
            AuthorizationGuard.DemandScope(TransferFunction, "SITE", site, site);
            return _repository.ListTransfers(site);
        }

        public DataTable ListTems(long materialLotId)
        {
            if (materialLotId <= 0) return new DataTable();
            var session = AuthorizationGuard.Demand(StockFunction, "VIEW");
            DataTable table = _repository.ListTems(materialLotId);
            for (int i = table.Rows.Count - 1; i >= 0; i--)
            {
                string rowSite = Convert.ToString(table.Rows[i]["SiteCode"]);
                if (!session.HasDataScope(StockFunction, "SITE", rowSite, rowSite))
                    table.Rows.RemoveAt(i);
            }
            table.AcceptChanges();
            return table;
        }

        public DataTable Transfer(string siteCode, string transferNo, long materialLotId, int fromSlotId, int toSlotId,
            decimal quantity, string reason, string idempotencyKey)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            AuthorizationGuard.DemandActionAndScope(TransferFunction, "CONFIRM", "SITE", site, site);
            string actor = AuthorizationGuard.ActorCode;

            transferNo = (transferNo ?? string.Empty).Trim();
            idempotencyKey = (idempotencyKey ?? string.Empty).Trim();
            if (site.Length == 0) throw new ArgumentException("Chưa chọn Site.");
            if (transferNo.Length == 0) throw new ArgumentException("Chưa có số phiếu điều chuyển.");
            if (materialLotId <= 0) throw new ArgumentException("LOT không hợp lệ.");
            if (fromSlotId <= 0 || toSlotId <= 0) throw new ArgumentException("Slot nguồn / đích không hợp lệ.");
            if (fromSlotId == toSlotId) throw new ArgumentException("Slot đích phải khác slot nguồn.");
            if (quantity <= 0) throw new ArgumentException("Số lượng điều chuyển phải lớn hơn 0.");
            if (idempotencyKey.Length == 0 || idempotencyKey.Length > 170)
                throw new ArgumentException("Khóa chống ghi nhận trùng không hợp lệ.");

            return _repository.Transfer(site, transferNo, materialLotId, fromSlotId, toSlotId, quantity,
                actor, idempotencyKey, reason);
        }
    }
}
