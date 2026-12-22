using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.IO;
using System.Linq;
using OfficeOpenXml;
using PCTP.Infrastructure.Security;
using PCTP.Shared.UiMd;

namespace PCTP.Modules.KhoLinhKien
{
    public sealed class ComponentPoImportRow
    {
        public string SiteCode { get; set; }
        public string PurchaseOrderNo { get; set; }
        public string SupplierCode { get; set; }
        public DateTime OrderDate { get; set; }
        public int LineNo { get; set; }
        public string PartNo { get; set; }
        public string PartDescription { get; set; }
        public decimal OrderQty { get; set; }
        public string UnitCode { get; set; }
        public DateTime? NeedByDate { get; set; }
        public string Remarks { get; set; }
    }

    public interface IComponentPurchaseOrderRepository
    {
        DataTable ListOrders();
        DataTable ListLines(long purchaseOrderId);
        DataTable ListEvents(long purchaseOrderId);
        DataTable ListLotReceipts(long purchaseOrderId);
        /// <summary>Hai resultset chỉ đọc: sổ HU theo PO và toàn bộ sự kiện vòng đời/in/nhận/tách-ghép.</summary>
        DataSet ListHuLifecycle(long purchaseOrderId, string siteCode);
        string GetSiteCode(long purchaseOrderId);
        int ImportOrders(IReadOnlyList<ComponentPoImportRow> rows, string actor, string sourceFile, Guid correlationId);
        /// <summary>Các PartNo chưa có trong danh mục IFS của Site (thủ tục upload chỉ báo lỗi chung, không nêu mã nào).</summary>
        IReadOnlyList<string> FindMissingParts(string siteCode, IEnumerable<string> partNos);
        /// <summary>Các PartNo của PO chưa có quy cách đóng gói hoạt động (Site + nhà cung cấp của PO hoặc áp dụng mọi nhà cung cấp).</summary>
        IReadOnlyList<string> FindPartsWithoutPackSpec(long purchaseOrderId);
        DataTable Transition(long purchaseOrderId, int fromStatus, int toStatus, string actor, string reason, Guid correlationId);
    }

    public interface IComponentPurchaseOrderService
    {
        DataTable ListOrders();
        DataTable ListLines(long purchaseOrderId);
        DataTable ListEvents(long purchaseOrderId);
        DataTable ListLotReceipts(long purchaseOrderId);
        /// <summary>Tra cứu genealogy và lịch sử từng tem HU theo PO; không ghi dữ liệu.</summary>
        DataSet ListHuLifecycle(long purchaseOrderId);
        /// <summary>Các trạng thái đích thủ công hợp lệ từ trạng thái hiện tại theo bảng workflow chuẩn.</summary>
        IReadOnlyList<WorkflowTransition> GetAvailableActions(int fromStatus);
        /// <summary>Upload các dòng PO; mọi PO trong lô nằm trong một transaction. Trả về số PO.</summary>
        int Import(IReadOnlyList<ComponentPoImportRow> rows, string sourceFile);
        /// <summary>Kiểm tra trước khi upload: các PartNo chưa có trong danh mục IFS của Site. Cần quyền CREATE theo Site.</summary>
        IReadOnlyList<string> FindMissingParts(string siteCode, IEnumerable<string> partNos);
        DataTable Transition(long purchaseOrderId, int fromStatus, int toStatus, string reason);
    }

    /// <summary>Đọc bảng workflow chuẩn bằng kết nối FVN_PCTP (cùng nguồn với SQL kiểm tra transition).</summary>
    public sealed class ComponentPoWorkflowRepository : IWorkflowRepository
    {
        private readonly string _connectionString;

        public ComponentPoWorkflowRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public IReadOnlyList<WorkflowTransition> GetTransitions(string processCode)
        {
            var result = new List<WorkflowTransition>();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(
                "SELECT Id, FromStatus, ToStatus, ActionName, Description FROM dbo.FVN_sys_WorkflowTransitions " +
                "WHERE ProcessCode=@pc AND IsActive=1 ORDER BY Id", cn))
            {
                cmd.Parameters.Add("@pc", SqlDbType.NVarChar, 50).Value = processCode ?? (object)DBNull.Value;
                cn.Open();
                using (var rd = cmd.ExecuteReader())
                    while (rd.Read())
                        result.Add(new WorkflowTransition
                        {
                            Id = Convert.ToInt32(rd["Id"]),
                            ProcessCode = processCode,
                            FromStatus = Convert.ToInt32(rd["FromStatus"]),
                            ToStatus = Convert.ToInt32(rd["ToStatus"]),
                            ActionName = Convert.ToString(rd["ActionName"]),
                            Description = rd["Description"] == DBNull.Value ? null : Convert.ToString(rd["Description"]),
                            IsActive = true
                        });
            }
            return result;
        }

        public void InvalidateCache(string processCode = null) { }
    }

    public sealed class ComponentPurchaseOrderRepository : IComponentPurchaseOrderRepository
    {
        private const string OrderSql = @"
SELECT TOP (3000)
       h.PurchaseOrderId, h.SiteCode, h.PurchaseOrderNo, h.OrderDate,
       h.SupplierCode, h.SupplierNameSnapshot AS SupplierName, h.Status,
       MES.fn_FVN_ComponentPoStatusCode(h.Status) AS StatusCode,
       h.Remarks,
       h.CreatedBy, h.CreatedAtUtc,
       COALESCE(h.UpdatedAtUtc, h.ReleasedAtUtc, h.CreatedAtUtc) AS LastUpdateUtc,
       ISNULL(t.LineCount, 0) AS LineCount,
       ISNULL(t.OrderQty, 0) AS OrderQty,
       ISNULL(t.ReceivedQty, 0) AS ReceivedQty
FROM MES.FVN_ComponentPurchaseOrder h
OUTER APPLY (SELECT COUNT(*) AS LineCount, SUM(x.OrderQty) AS OrderQty, SUM(x.ReceivedQty) AS ReceivedQty
             FROM MES.FVN_ComponentPurchaseOrderLine x
             WHERE x.PurchaseOrderId = h.PurchaseOrderId) t
ORDER BY h.OrderDate DESC, h.PurchaseOrderId DESC;";

        private const string LineSql = @"
SELECT l.PurchaseOrderLineId, l.[LineNo], l.PartNo, l.PartDescription, l.UnitCode, l.NeedByDate,
       l.OrderQty, l.ReceivedQty, l.ShortClosedQty, l.OrderQty - l.ReceivedQty - l.ShortClosedQty AS RemainingQty,
       ISNULL(c.LotCount, 0) AS LotCount,ISNULL(c.PlannedHuQty,0) AS PlannedHuQty,
       ISNULL(c.UnprintedHuCount,0) AS UnprintedHuCount
FROM MES.FVN_ComponentPurchaseOrderLine l
OUTER APPLY
(
    SELECT COUNT(*) AS LotCount,SUM(x.IssuedQty) AS PlannedHuQty,
           SUM(CASE WHEN p.PrintStatus='PRINTED' THEN 0 ELSE 1 END) AS UnprintedHuCount
    FROM MES.FVN_ComponentLot x
    LEFT JOIN MES.FVN_HandlingUnit hu ON hu.QrPayload=x.QrPayload
    OUTER APPLY
    (
        SELECT TOP (1) hp.PrintStatus
        FROM MES.FVN_HandlingUnitLabelPrint hp
        WHERE hp.HandlingUnitId=hu.HandlingUnitId
        ORDER BY hp.LabelPrintId DESC
    ) p
    WHERE x.PurchaseOrderLineId=l.PurchaseOrderLineId AND x.Status<>'CANCELLED'
) c
WHERE l.PurchaseOrderId = @PurchaseOrderId
ORDER BY l.[LineNo];";

        private const string EventSql = @"
SELECT e.OccurredAtUtc,e.ActionName,e.FromStatus,e.ToStatus,e.ActorCode,e.Reason
FROM
(
    SELECT e.OccurredAtUtc,e.ActionName,e.FromStatus,e.ToStatus,e.ActorCode,e.Reason,
           e.WorkflowEventId AS SortId
    FROM MES.FVN_ComponentPoWorkflowEvent e
    WHERE e.PurchaseOrderId=@PurchaseOrderId

    UNION ALL

    SELECT COALESCE(p.PrintedAtUtc,p.RequestedAtUtc),
           CASE WHEN p.PrintPurpose='ORIGINAL' THEN N'IN TEM HU' ELSE N'IN LẠI TEM HU' END,
           CAST(NULL AS int),CAST(NULL AS int),p.RequestedBy,
           CONCAT(N'QR=',p.QrPayloadSnapshot,N'; trạng thái=',p.PrintStatus,
                  CASE WHEN p.FailureReason IS NULL THEN N'' ELSE N'; lỗi=' + p.FailureReason END),
           p.LabelPrintId
    FROM MES.FVN_HandlingUnitLabelPrint p
    OUTER APPLY
    (
        SELECT TOP (1) cl.PurchaseOrderLineId
        FROM MES.FVN_ComponentLot cl
        WHERE cl.QrPayload=p.QrPayloadSnapshot
           OR EXISTS
              (SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
               WHERE a.ReceivedHandlingUnitId=p.HandlingUnitId AND a.ComponentLotId=cl.ComponentLotId)
        ORDER BY CASE WHEN cl.QrPayload=p.QrPayloadSnapshot THEN 0 ELSE 1 END
    ) lot
    JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId=lot.PurchaseOrderLineId
    WHERE pl.PurchaseOrderId=@PurchaseOrderId

    UNION ALL

    SELECT rl.ReceivedAtUtc,N'NHẬN HÀNG',
           CAST(NULL AS int),CAST(NULL AS int),r.ReceivedBy,
           CONCAT(N'Phiếu=',r.ReceiptNo,N'; QR=',rl.QrPayload,N'; SL=',CONVERT(nvarchar(40),rl.ReceivedQty),
                  N'; Vị trí=',COALESCE(CONCAT(rw.Name,N' / ',rr.RackName,N' / Slot ',rs.SlotNumber),N'CHƯA MAP SLOT'),
                  N'; Location IFS=',COALESCE(rsm.LocationNo,N'CHƯA MAP LOCATION'),
                  N'; Đợt giao=',COALESCE(CONVERT(nvarchar(20),ds.ScheduleNo),N'NGOÀI LỊCH'),
                  N'; InventoryTransactionId=',COALESCE(CONVERT(nvarchar(30),rl.InventoryTransactionId),N'CHƯA GHI SỔ')),
           rl.ComponentReceiptLineId
    FROM MES.FVN_ComponentReceiptLine rl
    JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
    JOIN MES.FVN_ComponentLot cl ON cl.ComponentLotId=rl.ComponentLotId
    JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId=cl.PurchaseOrderLineId
    LEFT JOIN MES.FVN_ComponentPoDeliverySchedule ds ON ds.DeliveryScheduleId=rl.DeliveryScheduleId
    LEFT JOIN dbo.FVN_Slot rs ON rs.SiteCode=r.SiteCode AND rs.SlotId=rl.TargetSlotId
    LEFT JOIN dbo.FVN_Rack rr ON rr.SiteCode=rs.SiteCode AND rr.RackId=rs.RackId
    LEFT JOIN dbo.FVN_Warehouse rw ON rw.SiteCode=rr.SiteCode AND rw.WarehouseId=rr.WarehouseId
    LEFT JOIN dbo.FVN_SlotMesLocation rsm ON rsm.SiteCode=rs.SiteCode AND rsm.SlotId=rs.SlotId
         AND rsm.IsPrimary=1 AND rsm.IsActive=1
    WHERE pl.PurchaseOrderId=@PurchaseOrderId

    UNION ALL

    SELECT se.OccurredAtUtc,CONCAT(N'LỊCH GIAO ',se.EventType),
           CAST(NULL AS int),CAST(NULL AS int),se.ActorCode,
           CONCAT(N'Đợt ',s.ScheduleNo,N'; ngày=',COALESCE(CONVERT(nvarchar(10),se.ExpectedDateBefore,103),N'∅'),
                  N' → ',COALESCE(CONVERT(nvarchar(10),se.ExpectedDateAfter,103),N'∅'),
                  N'; SL=',COALESCE(CONVERT(nvarchar(40),se.PlannedQtyBefore),N'∅'),
                  N' → ',COALESCE(CONVERT(nvarchar(40),se.PlannedQtyAfter),N'∅'),
                  N'; trạng thái=',COALESCE(se.StatusBefore,N'∅'),N' → ',COALESCE(se.StatusAfter,N'∅'),
                  CASE WHEN se.Reason IS NULL THEN N'' ELSE N'; lý do='+se.Reason END),
           se.ScheduleEventId
    FROM MES.FVN_ComponentPoDeliveryScheduleEvent se
    JOIN MES.FVN_ComponentPoDeliverySchedule s ON s.DeliveryScheduleId=se.DeliveryScheduleId
    JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId=s.PurchaseOrderLineId
    WHERE pl.PurchaseOrderId=@PurchaseOrderId

    UNION ALL

    SELECT ev.OccurredAtUtc,
           CONCAT(N'HU ',ev.EventType),
           CAST(NULL AS int),CAST(NULL AS int),ev.ActorCode,
           CONCAT(N'QR=',hu.QrPayload,N'; vòng đời=',COALESCE(ev.FromState,N'∅'),N' → ',ev.ToState,
                  N'; SL=',COALESCE(CONVERT(nvarchar(40),ev.QuantityBefore),N'?'),N' → ',
                  COALESCE(CONVERT(nvarchar(40),ev.QuantityAfter),N'?'),
                  CASE WHEN ev.SourceDocumentType IS NULL THEN N'' ELSE N'; nguồn='+ev.SourceDocumentType END),
           ev.LifecycleEventId
    FROM MES.FVN_HandlingUnitLifecycleEvent ev
    JOIN MES.FVN_HandlingUnit hu ON hu.HandlingUnitId=ev.HandlingUnitId
    OUTER APPLY
    (
        SELECT TOP (1) cl.PurchaseOrderLineId
        FROM MES.FVN_ComponentLot cl
        WHERE cl.QrPayload=hu.QrPayload
           OR EXISTS
              (SELECT 1 FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
               WHERE a.ReceivedHandlingUnitId=ev.HandlingUnitId AND a.ComponentLotId=cl.ComponentLotId)
        ORDER BY CASE WHEN cl.QrPayload=hu.QrPayload THEN 0 ELSE 1 END
    ) lot
    JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId=lot.PurchaseOrderLineId
    WHERE pl.PurchaseOrderId=@PurchaseOrderId
) e
ORDER BY e.OccurredAtUtc DESC,e.SortId DESC;";

        private const string LotReceiptSql = @"
SELECT c.ComponentLotId,c.LotNo AS InternalLotNo,c.QrPayload AS ReceiptQr,
       l.PartNo,l.PartDescription,l.UnitCode,po.SupplierCode,
       c.IssuedQty,c.IssuedQty AS PlannedQty,ps.PackQty,
       CASE WHEN ps.PackQty IS NULL THEN N'CHƯA CÓ QUY CÁCH'
            WHEN c.IssuedQty<ps.PackQty THEN N'THÙNG CUỐI / LẺ'
            ELSE N'ĐỦ QUY CÁCH' END AS PackFillStatus,
       c.ReceivedQty,c.Status AS LotStatus,
       planned.ContainerCode AS PlannedContainerCode,planned.QrPayload AS PlannedHuQr,
       planned.HandlingUnitStatus AS PlannedHuStatus,plannedLife.LifecycleState AS PlannedLifecycleState,
       COALESCE(plannedPrint.PrintStatus,'NOT_PRINTED') AS PlannedPrintStatus,plannedPrint.PrintedAtUtc AS PlannedPrintedAtUtc,
       r.ReceiptNo,rl.ReceivedQty AS ReceiptQty,rl.ReceivedAtUtc,
       ds.ScheduleNo AS DeliveryScheduleNo,ds.ExpectedDeliveryDate AS ScheduledDeliveryDate,
       rl.TargetSlotId,rl.InventoryTransactionId,
       CASE WHEN rs.SlotId IS NULL THEN NULL ELSE CONCAT(rw.Name,N' / ',rr.RackName,N' / Slot ',rs.SlotNumber,
            CASE WHEN rsm.LocationNo IS NULL THEN N'' ELSE N' / '+rsm.LocationNo END) END AS TargetSlotDisplay,
       rsm.LocationNo AS TargetLocationNo,
       h.ContainerCode,h.QrPayload AS ReceivedHuQr,h.HandlingUnitStatus,
       life.LifecycleState,COALESCE(lp.PrintStatus,plannedPrint.PrintStatus) AS PrintStatus,COALESCE(lp.PrintedAtUtc,plannedPrint.PrintedAtUtc) AS PrintedAtUtc
FROM MES.FVN_ComponentLot c
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=c.PurchaseOrderLineId
JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId
LEFT JOIN MES.FVN_HandlingUnit planned ON planned.QrPayload=c.QrPayload
LEFT JOIN MES.FVN_HandlingUnitLifecycle plannedLife ON plannedLife.HandlingUnitId=planned.HandlingUnitId
OUTER APPLY
(
    SELECT TOP (1) p.PrintStatus,p.PrintedAtUtc
    FROM MES.FVN_HandlingUnitLabelPrint p
    WHERE p.HandlingUnitId=planned.HandlingUnitId
    ORDER BY p.LabelPrintId DESC
) plannedPrint
LEFT JOIN MES.FVN_ComponentReceiptLine rl ON rl.ComponentLotId=c.ComponentLotId
LEFT JOIN MES.FVN_ComponentReceipt r ON r.ComponentReceiptId=rl.ComponentReceiptId
LEFT JOIN MES.FVN_ComponentPoDeliverySchedule ds ON ds.DeliveryScheduleId=rl.DeliveryScheduleId
LEFT JOIN dbo.FVN_Slot rs ON rs.SiteCode=c.SiteCode AND rs.SlotId=rl.TargetSlotId
LEFT JOIN dbo.FVN_Rack rr ON rr.SiteCode=rs.SiteCode AND rr.RackId=rs.RackId
LEFT JOIN dbo.FVN_Warehouse rw ON rw.SiteCode=rr.SiteCode AND rw.WarehouseId=rr.WarehouseId
LEFT JOIN dbo.FVN_SlotMesLocation rsm ON rsm.SiteCode=rs.SiteCode AND rsm.SlotId=rs.SlotId
 AND rsm.IsPrimary=1 AND rsm.IsActive=1
LEFT JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=rl.ReceivedHandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLifecycle life ON life.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLabelPrint lp ON lp.LabelPrintId=rl.ReceivedLabelPrintId
OUTER APPLY
(
    SELECT TOP (1) CONVERT(decimal(18,3), s.UnitsPerCarton) AS PackQty
    FROM MES.FVN_PackagingSpec s
    WHERE s.SiteCode=l.SiteCode AND s.PartNo=l.PartNo
      AND s.LabelCategory='COMPONENT' AND s.IsActive=1
      AND s.SupplierCode IN (ISNULL(po.SupplierCode,N''),N'')
      AND s.EffectiveFromUtc<=SYSUTCDATETIME()
      AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>SYSUTCDATETIME())
    ORDER BY CASE WHEN s.SupplierCode=ISNULL(po.SupplierCode,N'') AND s.SupplierCode<>N'' THEN 2 ELSE 0 END DESC,
             s.EffectiveFromUtc DESC,s.PackagingSpecId DESC
) ps
WHERE l.PurchaseOrderId=@PurchaseOrderId
ORDER BY c.LotNo,rl.ReceivedAtUtc,rl.ComponentReceiptLineId;";

        private readonly string _connectionString;

        public ComponentPurchaseOrderRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        public DataTable ListOrders() { return Fill(OrderSql, null); }

        public DataTable ListLines(long purchaseOrderId)
        {
            return Fill(LineSql, c => c.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId);
        }

        public DataTable ListEvents(long purchaseOrderId)
        {
            return Fill(EventSql, c => c.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId);
        }

        public DataTable ListLotReceipts(long purchaseOrderId)
        {
            return Fill(LotReceiptSql, c => c.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId);
        }

        public DataSet ListHuLifecycle(long purchaseOrderId, string siteCode)
        {
            var result = new DataSet();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_HuLifecycle", cn)
            {
                CommandType = CommandType.StoredProcedure,
                CommandTimeout = 120
            })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
            }
            if (result.Tables.Count != 3)
                throw new InvalidOperationException("Read model vòng đời HU phải trả về đúng 3 bảng: sổ HU, timeline và ánh xạ lineage nhiều-nhiều.");
            result.Tables[0].TableName = "HandlingUnits";
            result.Tables[1].TableName = "LifecycleEvents";
            result.Tables[2].TableName = "HuOrigins";
            return result;
        }

        public string GetSiteCode(long purchaseOrderId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(
                "SELECT SiteCode FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId=@Id", cn))
            {
                cmd.Parameters.Add("@Id", SqlDbType.BigInt).Value = purchaseOrderId;
                cn.Open();
                var value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? null : Convert.ToString(value);
            }
        }

        public int ImportOrders(IReadOnlyList<ComponentPoImportRow> rows, string actor, string sourceFile, Guid correlationId)
        {
            var groups = rows
                .GroupBy(r => new { Site = r.SiteCode, No = r.PurchaseOrderNo })
                .ToList();

            using (var cn = new SqlConnection(_connectionString))
            {
                cn.Open();
                using (var tx = cn.BeginTransaction())
                {
                    foreach (var group in groups)
                    {
                        var first = group.First();
                        var lines = new DataTable();
                        lines.Columns.Add("LineNo", typeof(int));
                        lines.Columns.Add("PartNo", typeof(string));
                        lines.Columns.Add("PartDescription", typeof(string));
                        lines.Columns.Add("OrderQty", typeof(decimal));
                        lines.Columns.Add("UnitCode", typeof(string));
                        lines.Columns.Add("NeedByDate", typeof(DateTime));
                        lines.Columns.Add("OrderDate", typeof(DateTime));
                        foreach (var r in group.OrderBy(x => x.LineNo))
                            lines.Rows.Add(r.LineNo, r.PartNo,
                                string.IsNullOrWhiteSpace(r.PartDescription) ? (object)DBNull.Value : r.PartDescription,
                                r.OrderQty,
                                string.IsNullOrWhiteSpace(r.UnitCode) ? (object)DBNull.Value : r.UnitCode,
                                r.NeedByDate.HasValue ? (object)r.NeedByDate.Value.Date : DBNull.Value,
                                (object)r.OrderDate.Date);
                        DateTime headerOrderDate = group.Min(x => x.OrderDate).Date;   // header = ngày đặt sớm nhất của PO

                        string remarks = group.Select(x => x.Remarks).FirstOrDefault(x => !string.IsNullOrWhiteSpace(x));
                        string note = string.IsNullOrWhiteSpace(sourceFile) ? null : "Upload: " + sourceFile;
                        remarks = string.Join(" | ", new[] { remarks, note }.Where(x => !string.IsNullOrWhiteSpace(x)));
                        if (remarks.Length > 500) remarks = remarks.Substring(0, 500);

                        using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_ImportV2", cn, tx))
                        {
                            cmd.CommandType = CommandType.StoredProcedure;
                            cmd.CommandTimeout = 120;
                            cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = first.SiteCode;
                            cmd.Parameters.Add("@PurchaseOrderNo", SqlDbType.NVarChar, 60).Value = first.PurchaseOrderNo;
                            cmd.Parameters.Add("@SupplierCode", SqlDbType.NVarChar, 60).Value = first.SupplierCode;
                            cmd.Parameters.Add("@OrderDate", SqlDbType.Date).Value = headerOrderDate;
                            cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                            var tvp = cmd.Parameters.Add("@Lines", SqlDbType.Structured);
                            tvp.TypeName = "MES.FVN_ComponentPoImportLineV2";
                            tvp.Value = lines;
                            cmd.Parameters.Add("@Remarks", SqlDbType.NVarChar, 500).Value =
                                remarks.Length == 0 ? (object)DBNull.Value : remarks;
                            cmd.Parameters.Add("@CorrelationId", SqlDbType.UniqueIdentifier).Value = correlationId;
                            cmd.ExecuteNonQuery();
                        }
                    }
                    tx.Commit();
                }
            }
            return groups.Count;
        }

        public IReadOnlyList<string> FindMissingParts(string siteCode, IEnumerable<string> partNos)
        {
            var wanted = (partNos ?? Enumerable.Empty<string>())
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Select(x => x.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
            var found = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            using (var cn = new SqlConnection(_connectionString))
            {
                cn.Open();
                const int chunkSize = 500;
                for (int offset = 0; offset < wanted.Count; offset += chunkSize)
                {
                    List<string> chunk = wanted.Skip(offset).Take(chunkSize).ToList();
                    using (var cmd = new SqlCommand { Connection = cn, CommandTimeout = 60 })
                    {
                        var names = new List<string>();
                        for (int i = 0; i < chunk.Count; i++)
                        {
                            string name = "@p" + i.ToString(CultureInfo.InvariantCulture);
                            names.Add(name);
                            cmd.Parameters.Add(name, SqlDbType.NVarChar, 100).Value = chunk[i];
                        }
                        cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode;
                        cmd.CommandText = "SELECT PartNo FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo IN (" +
                                          string.Join(",", names) + ")";
                        using (var rd = cmd.ExecuteReader())
                            while (rd.Read()) found.Add(Convert.ToString(rd[0]).Trim());
                    }
                }
            }
            return wanted.Where(x => !found.Contains(x)).ToList();
        }

        public IReadOnlyList<string> FindPartsWithoutPackSpec(long purchaseOrderId)
        {
            const string sql = @"
SELECT DISTINCT l.PartNo
FROM MES.FVN_ComponentPurchaseOrderLine l
JOIN MES.FVN_ComponentPurchaseOrder h ON h.PurchaseOrderId = l.PurchaseOrderId
WHERE l.PurchaseOrderId = @PurchaseOrderId
  AND NOT EXISTS (SELECT 1 FROM MES.FVN_PackagingSpec s
                  WHERE s.SiteCode = l.SiteCode AND s.PartNo = l.PartNo
                    AND s.LabelCategory='COMPONENT' AND s.IsActive = 1
                    AND s.SupplierCode IN (ISNULL(h.SupplierCode,N''), N'')
                    AND s.UnitsPerCarton>0
                    AND s.EffectiveFromUtc<=SYSUTCDATETIME()
                    AND (s.EffectiveToUtc IS NULL OR s.EffectiveToUtc>SYSUTCDATETIME()))
ORDER BY l.PartNo;";
            var result = new List<string>();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cn.Open();
                using (var rd = cmd.ExecuteReader())
                    while (rd.Read()) result.Add(Convert.ToString(rd[0]).Trim());
            }
            return result;
        }

        public DataTable Transition(long purchaseOrderId, int fromStatus, int toStatus, string actor, string reason, Guid correlationId)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPO_Transition", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.CommandTimeout = 120;
                cmd.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                cmd.Parameters.Add("@FromStatus", SqlDbType.Int).Value = fromStatus;
                cmd.Parameters.Add("@ToStatus", SqlDbType.Int).Value = toStatus;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = actor;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 500).Value =
                    string.IsNullOrWhiteSpace(reason) ? (object)DBNull.Value : reason;
                cmd.Parameters.Add("@CorrelationId", SqlDbType.UniqueIdentifier).Value = correlationId;
                var set = new DataSet();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(set);
                // Phát hành trả thêm danh sách LOT trước; bảng cuối luôn là tóm tắt transition.
                return set.Tables.Count == 0 ? new DataTable() : set.Tables[set.Tables.Count - 1];
            }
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

    public sealed class ComponentPurchaseOrderService : IComponentPurchaseOrderService
    {
        private const string Function = ComponentPoStatus.Function;
        private readonly IComponentPurchaseOrderRepository _repository;
        private readonly IWorkflowTransitionService _transitions;

        public ComponentPurchaseOrderService(IComponentPurchaseOrderRepository repository,
            IWorkflowTransitionService transitions)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
            _transitions = transitions ?? throw new ArgumentNullException(nameof(transitions));
        }

        public DataTable ListOrders()
        {
            var session = AuthorizationGuard.Demand(Function, "VIEW");
            DataTable table = _repository.ListOrders();
            for (int i = table.Rows.Count - 1; i >= 0; i--)
            {
                string site = Convert.ToString(table.Rows[i]["SiteCode"]);
                if (!session.HasDataScope(Function, "SITE", site, site))
                    table.Rows.RemoveAt(i);
            }
            table.AcceptChanges();
            return table;
        }

        public DataTable ListLines(long purchaseOrderId)
        {
            DemandOrderScope(purchaseOrderId, "VIEW");
            return _repository.ListLines(purchaseOrderId);
        }

        public DataTable ListEvents(long purchaseOrderId)
        {
            DemandOrderScope(purchaseOrderId, "VIEW");
            return _repository.ListEvents(purchaseOrderId);
        }

        public DataTable ListLotReceipts(long purchaseOrderId)
        {
            DemandOrderScope(purchaseOrderId, "VIEW");
            return _repository.ListLotReceipts(purchaseOrderId);
        }

        public DataSet ListHuLifecycle(long purchaseOrderId)
        {
            DemandOrderScope(purchaseOrderId, "VIEW");
            string site = _repository.GetSiteCode(purchaseOrderId);
            if (string.IsNullOrWhiteSpace(site))
                throw new InvalidOperationException("Không xác định được Site của PO khi tra cứu vòng đời HU.");
            return _repository.ListHuLifecycle(purchaseOrderId, site);
        }

        public IReadOnlyList<WorkflowTransition> GetAvailableActions(int fromStatus)
        {
            return _transitions.GetAvailableTransitions(ComponentPoStatus.ProcessCode, fromStatus)
                .Where(t => !ComponentPoStatus.IsReceiptDriven(t.ToStatus))
                .ToList();
        }

        public int Import(IReadOnlyList<ComponentPoImportRow> rows, string sourceFile)
        {
            string actor = AuthorizationGuard.ActorCode;
            if (rows == null || rows.Count == 0)
                throw new ArgumentException("File không có dòng PO nào để upload.");

            foreach (var r in rows)
            {
                r.SiteCode = (r.SiteCode ?? string.Empty).Trim().ToUpperInvariant();
                r.PurchaseOrderNo = (r.PurchaseOrderNo ?? string.Empty).Trim();
                r.SupplierCode = (r.SupplierCode ?? string.Empty).Trim();
                r.PartNo = (r.PartNo ?? string.Empty).Trim();
                if (r.SiteCode.Length == 0 || r.PurchaseOrderNo.Length == 0 || r.SupplierCode.Length == 0 || r.PartNo.Length == 0)
                    throw new ArgumentException("Thiếu SiteCode / PurchaseOrderNo / SupplierCode / PartNo ở dòng LineNo " + r.LineNo + ".");
                if (r.SiteCode.Length > 30 || r.PurchaseOrderNo.Length > 60 || r.SupplierCode.Length > 60 || r.PartNo.Length > 100)
                    throw new ArgumentException("Độ dài mã vượt giới hạn ở PO " + r.PurchaseOrderNo + ", LineNo " + r.LineNo + ".");
                if (r.LineNo <= 0)
                    throw new ArgumentException("LineNo phải lớn hơn 0 (PO " + r.PurchaseOrderNo + ").");
                if (r.OrderQty <= 0)
                    throw new ArgumentException("OrderQty phải lớn hơn 0 (PO " + r.PurchaseOrderNo + ", LineNo " + r.LineNo + ").");
            }

            foreach (var site in rows.Select(r => r.SiteCode).Distinct())
                AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", site, site);

            foreach (var po in rows.GroupBy(r => new { r.SiteCode, r.PurchaseOrderNo }))
            {
                if (po.Select(r => r.SupplierCode).Distinct(StringComparer.OrdinalIgnoreCase).Count() > 1)
                    throw new ArgumentException("PO " + po.Key.PurchaseOrderNo + " có nhiều SupplierCode khác nhau.");
                // Một PO có thể có nhiều ngày đặt (OrderDate theo từng dòng, migration 211); ngày của header = ngày sớm nhất.
                var poRows = po.ToList();
                bool renumbered;
                int[] lineNos;
                try
                {
                    lineNos = ComponentPoLineNormalizer.Normalize(
                        poRows.Select(r => new KeyValuePair<int, DateTime>(r.LineNo, r.OrderDate)).ToList(), out renumbered);
                }
                catch (ArgumentException ex)
                {
                    throw new ArgumentException("PO " + po.Key.PurchaseOrderNo + ": " + ex.Message);
                }
                if (renumbered)
                {
                    for (int i = 0; i < poRows.Count; i++) poRows[i].LineNo = lineNos[i];
                    const string note = "LineNo đánh lại theo ngày đặt (file lặp LineNo theo từng ngày)";
                    ComponentPoImportRow head = poRows[0];
                    head.Remarks = string.IsNullOrWhiteSpace(head.Remarks) ? note : head.Remarks.Trim() + " | " + note;
                }
            }

            return _repository.ImportOrders(rows, actor, sourceFile, Guid.NewGuid());
        }

        public IReadOnlyList<string> FindMissingParts(string siteCode, IEnumerable<string> partNos)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            if (site.Length == 0) throw new ArgumentException("Thiếu SiteCode.");
            AuthorizationGuard.DemandActionAndScope(Function, "CREATE", "SITE", site, site);
            return _repository.FindMissingParts(site, partNos);
        }

        public DataTable Transition(long purchaseOrderId, int fromStatus, int toStatus, string reason)
        {
            string actor = AuthorizationGuard.ActorCode;
            if (purchaseOrderId <= 0) throw new ArgumentException("Yêu cầu mua hàng không hợp lệ.");
            if (fromStatus == toStatus) throw new ArgumentException("Trạng thái không thay đổi.");
            if (ComponentPoStatus.IsReceiptDriven(toStatus))
                throw new InvalidOperationException("Trạng thái nhận hàng do thủ tục nhận QR ghi nhận, không đổi thủ công.");

            string action = ComponentPoStatus.RequiredAction(toStatus);
            if (action == null) throw new InvalidOperationException("Trạng thái đích không hỗ trợ.");
            DemandOrderScope(purchaseOrderId, action);

            _transitions.EnsureCanTransition(ComponentPoStatus.ProcessCode, fromStatus, toStatus);
            if (ComponentPoStatus.NeedsReason(fromStatus, toStatus) && string.IsNullOrWhiteSpace(reason))
                throw new ArgumentException("Bắt buộc nhập lý do.");

            // Validation bắt buộc có PackSpec; khi release, migration 325 cấp HU/QR trước khi transaction phát hành hoàn tất.
            if (toStatus == ComponentPoStatus.Validated)
            {
                IReadOnlyList<string> noSpec = _repository.FindPartsWithoutPackSpec(purchaseOrderId);
                if (noSpec.Count > 0)
                    throw new InvalidOperationException("Chưa có quy cách đóng gói cho " + noSpec.Count + " mã: " +
                        string.Join(", ", noSpec.Take(20)) + (noSpec.Count > 20 ? ", ..." : string.Empty) +
                        ".\r\nKhai báo quy cách (màn hình Quy cách đóng gói) rồi Kiểm tra lại.");
            }

            return _repository.Transition(purchaseOrderId, fromStatus, toStatus, actor,
                string.IsNullOrWhiteSpace(reason) ? null : reason.Trim(), Guid.NewGuid());
        }

        private void DemandOrderScope(long purchaseOrderId, string actionCode)
        {
            if (purchaseOrderId <= 0) throw new ArgumentException("Yêu cầu mua hàng không hợp lệ.");
            string site = _repository.GetSiteCode(purchaseOrderId);
            if (string.IsNullOrWhiteSpace(site))
                throw new UnauthorizedAccessException("Không xác định được Site của yêu cầu mua hàng.");
            AuthorizationGuard.DemandActionAndScope(Function, actionCode, "SITE", site, site);
        }
    }

    /// <summary>
    /// Đọc file Excel PO: mỗi dòng một dòng hàng. Cột bắt buộc: SiteCode, PurchaseOrderNo, SupplierCode,
    /// OrderDate, LineNo, PartNo, OrderQty. Cột tùy chọn: PartDescription, UnitCode, NeedByDate, Remarks.
    /// </summary>
    public static class ComponentPoExcelReader
    {
        private static readonly string[] Required =
            { "SiteCode", "PurchaseOrderNo", "SupplierCode", "OrderDate", "LineNo", "PartNo", "OrderQty" };

        public static IList<string> GetSheetNames(string path)
        {
            using (var package = new ExcelPackage(new FileInfo(path)))
                return package.Workbook.Worksheets.Select(w => w.Name).ToList();
        }

        public static List<ComponentPoImportRow> Read(string path, string sheetName)
        {
            using (var package = new ExcelPackage(new FileInfo(path)))
            {
                var ws = package.Workbook.Worksheets[sheetName];
                if (ws == null || ws.Dimension == null)
                    throw new InvalidOperationException("Sheet không có dữ liệu.");

                var headers = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                for (int c = 1; c <= ws.Dimension.End.Column; c++)
                {
                    string h = (ws.Cells[1, c].Text ?? string.Empty).Trim();
                    if (h.Length > 0) headers[h] = c;
                }
                foreach (var h in Required)
                    if (!headers.ContainsKey(h))
                        throw new InvalidOperationException("Thiếu cột bắt buộc: " + h);

                Func<int, string, string> text = (row, key) =>
                    headers.ContainsKey(key) ? (ws.Cells[row, headers[key]].Text ?? string.Empty).Trim() : null;

                var result = new List<ComponentPoImportRow>();
                for (int r = 2; r <= ws.Dimension.End.Row; r++)
                {
                    bool empty = true;
                    for (int c = 1; c <= ws.Dimension.End.Column && empty; c++)
                        if (!string.IsNullOrWhiteSpace(ws.Cells[r, c].Text)) empty = false;
                    if (empty) continue;

                    DateTime orderDate;
                    if (!TryDate(ws.Cells[r, headers["OrderDate"]].Value, text(r, "OrderDate"), out orderDate))
                        throw new InvalidOperationException("OrderDate không hợp lệ tại dòng " + r + ".");

                    int lineNo;
                    if (!int.TryParse(text(r, "LineNo"), NumberStyles.Integer, CultureInfo.InvariantCulture, out lineNo))
                        throw new InvalidOperationException("LineNo không hợp lệ tại dòng " + r + ".");

                    decimal qty;
                    if (!TryDecimal(ws.Cells[r, headers["OrderQty"]].Value, text(r, "OrderQty"), out qty))
                        throw new InvalidOperationException("OrderQty không hợp lệ tại dòng " + r + ".");

                    DateTime? needBy = null;
                    if (headers.ContainsKey("NeedByDate") && !string.IsNullOrWhiteSpace(text(r, "NeedByDate")))
                    {
                        DateTime nb;
                        if (!TryDate(ws.Cells[r, headers["NeedByDate"]].Value, text(r, "NeedByDate"), out nb))
                            throw new InvalidOperationException("NeedByDate không hợp lệ tại dòng " + r + ".");
                        needBy = nb;
                    }

                    result.Add(new ComponentPoImportRow
                    {
                        SiteCode = text(r, "SiteCode"),
                        PurchaseOrderNo = text(r, "PurchaseOrderNo"),
                        SupplierCode = text(r, "SupplierCode"),
                        OrderDate = orderDate,
                        LineNo = lineNo,
                        PartNo = text(r, "PartNo"),
                        PartDescription = text(r, "PartDescription"),
                        OrderQty = qty,
                        UnitCode = text(r, "UnitCode"),
                        NeedByDate = needBy,
                        Remarks = text(r, "Remarks")
                    });
                }
                return result;
            }
        }

        private static bool TryDate(object value, string text, out DateTime date)
        {
            if (value is DateTime) { date = (DateTime)value; return true; }
            if (value is double) { date = DateTime.FromOADate((double)value); return true; }
            // Ngày dạng chuỗi dd/MM/yyyy phải ra đúng ngày: TryParse theo InvariantCulture đọc 01/10/2026 thành 10/01.
            if (BravoPoMapper.TryParseDateText(text, out date)) return true;
            return DateTime.TryParse(text, CultureInfo.InvariantCulture, DateTimeStyles.AssumeLocal, out date)
                || DateTime.TryParse(text, out date);
        }

        private static bool TryDecimal(object value, string text, out decimal number)
        {
            return ExcelNumberParser.TryParseCell(value, text, out number);
        }
    }
    /// <summary>Repository for planned component-PO delivery waves and their receipt allocations.</summary>
    public sealed class ComponentPoDeliveryScheduleRepository
    {
        private readonly string _connectionString;

        public ComponentPoDeliveryScheduleRepository(string connectionString = null)
        {
            _connectionString = connectionString
                ?? ConfigurationManager.ConnectionStrings["FVN_PCTP"]?.ConnectionString;
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
        }

        private const string ListSql = @"
SELECT s.DeliveryScheduleId,s.PurchaseOrderLineId,l.[LineNo],l.PartNo,l.PartDescription,l.UnitCode,
       s.ScheduleNo,s.ExpectedDeliveryDate,s.PlannedQty,
       ISNULL(a.ActualQty,0) AS ActualQty,
       s.PlannedQty-ISNULL(a.ActualQty,0) AS RemainingQty,
       s.Status,s.Remarks,
       CASE WHEN s.Status='CANCELLED' THEN N'ĐÃ HỦY'
            WHEN ISNULL(a.ActualQty,0)>s.PlannedQty THEN N'GIAO DƯ'
            WHEN ISNULL(a.ActualQty,0)>=s.PlannedQty THEN N'ĐÃ GIAO ĐỦ'
            WHEN s.ExpectedDeliveryDate<CONVERT(date,GETDATE()) AND ISNULL(a.ActualQty,0)>0 THEN N'GIAO THIẾU / QUÁ HẠN'
            WHEN s.ExpectedDeliveryDate<CONVERT(date,GETDATE()) THEN N'QUÁ HẠN'
            WHEN ISNULL(a.ActualQty,0)>0 THEN N'ĐANG GIAO'
            ELSE N'CHỜ GIAO' END AS DeliveryStatus,
       CONCAT(N'Đợt ',s.ScheduleNo,N' | ',CONVERT(nvarchar(10),s.ExpectedDeliveryDate,103),
              N' | ',l.PartNo,N' | ',CONVERT(nvarchar(40),s.PlannedQty)) AS ScheduleDisplay
FROM MES.FVN_ComponentPoDeliverySchedule s
JOIN MES.FVN_ComponentPurchaseOrderLine l ON l.PurchaseOrderLineId=s.PurchaseOrderLineId
OUTER APPLY
(
    SELECT SUM(x.AllocatedQty) AS ActualQty
    FROM MES.FVN_ComponentPoDeliveryScheduleReceiptAllocation x
    WHERE x.DeliveryScheduleId=s.DeliveryScheduleId
) a
WHERE l.PurchaseOrderId=@PurchaseOrderId
  AND (@PurchaseOrderLineId IS NULL OR s.PurchaseOrderLineId=@PurchaseOrderLineId)
ORDER BY l.[LineNo],s.ExpectedDeliveryDate,s.ScheduleNo;";

        public DataTable ListForPurchaseOrder(long purchaseOrderId)
        {
            return Fill(ListSql, c =>
            {
                c.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = purchaseOrderId;
                c.Parameters.Add("@PurchaseOrderLineId", SqlDbType.BigInt).Value = DBNull.Value;
            });
        }

        public DataTable ListForLine(long purchaseOrderLineId)
        {
            return Fill(ListSql, c =>
            {
                c.Parameters.Add("@PurchaseOrderId", SqlDbType.BigInt).Value = DBNull.Value;
                c.Parameters.Add("@PurchaseOrderLineId", SqlDbType.BigInt).Value = purchaseOrderLineId;
            }, true);
        }

        private DataTable Fill(string sql, Action<SqlCommand> bind, bool lineOnly = false)
        {
            if (lineOnly)
                sql = sql.Replace("WHERE l.PurchaseOrderId=@PurchaseOrderId",
                                  "WHERE s.PurchaseOrderLineId=@PurchaseOrderLineId");
            var table = new DataTable();
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                bind(cmd);
                cn.Open();
                using (var da = new SqlDataAdapter(cmd)) da.Fill(table);
            }
            return table;
        }

        public long Save(string siteCode, long? scheduleId, long purchaseOrderLineId, DateTime expectedDate,
            decimal plannedQty, string remarks, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPoDeliverySchedule_Save", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
                cmd.Parameters.Add("@DeliveryScheduleId", SqlDbType.BigInt).Value =
                    scheduleId.HasValue ? (object)scheduleId.Value : DBNull.Value;
                cmd.Parameters.Add("@PurchaseOrderLineId", SqlDbType.BigInt).Value = purchaseOrderLineId;
                cmd.Parameters.Add("@ExpectedDeliveryDate", SqlDbType.Date).Value = expectedDate.Date;
                var qty = cmd.Parameters.Add("@PlannedQty", SqlDbType.Decimal);
                qty.Precision = 19; qty.Scale = 6; qty.Value = plannedQty;
                cmd.Parameters.Add("@Remarks", SqlDbType.NVarChar, 500).Value =
                    string.IsNullOrWhiteSpace(remarks) ? (object)DBNull.Value : remarks.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = actor;
                cn.Open();
                return Convert.ToInt64(cmd.ExecuteScalar());
            }
        }

        public void Cancel(string siteCode, long scheduleId, string reason, string actor)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ComponentPoDeliverySchedule_Cancel", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
                cmd.Parameters.Add("@DeliveryScheduleId", SqlDbType.BigInt).Value = scheduleId;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 500).Value = reason.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = actor;
                cn.Open();
                cmd.ExecuteNonQuery();
            }
        }
    }

}
