using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Truy vấn phụ trợ cho màn Điều hành sản xuất: chính sách FG/WIP, tiêu hao theo LOT, quy cách đóng gói thành phẩm.</summary>
    public static class ProductionConsoleRepository
    {
        /// <summary>Đọc tem thùng từ DB (không tin số lượng in trong chuỗi QR). Chỉ đọc.</summary>
        public static DataTable ResolveCartonForConsume(string qr, long productionLotId)
        {
            return LotQuery(@"
SELECT b.HandlingUnitId, b.ContainerCode, b.PartNo, b.LotNo, b.WipRemainingQty,
       ISNULL((SELECT TOP(1) r.RemainingQty FROM MES.FVN_HandlingUnitRelabel r
               WHERE r.HandlingUnitId=h.HandlingUnitId AND r.NewLabelId=h.LabelId
               ORDER BY r.RelabelId DESC), b.PackedQty) AS LabelQty,
       (SELECT TOP(1) e.ToSlotId FROM MES.FVN_HandlingUnitMaterialEvent e
        WHERE e.HandlingUnitId=h.HandlingUnitId AND e.EventType IN ('ISSUE_TO_WIP','REPLACEMENT_ISSUE','OPENING_WIP')
        ORDER BY e.HandlingUnitMaterialEventId DESC) AS SlotId
FROM MES.FVN_ProductionLot l
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
JOIN MES.FVN_HandlingUnit h ON h.SiteCode=o.SiteCode AND h.QrPayload=@Qr
JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId
WHERE l.ProductionLotId=@LotId;", productionLotId, qr);
        }

        /// <summary>Các lần tiêu hao thùng đã ghi sổ của LOT. Chỉ đọc.</summary>
        public static DataTable ListLotConsumedCartons(long productionLotId)
        {
            return LotQuery(@"
SELECT e.HandlingUnitId, h.ContainerCode, e.PartNo, ml.LotNo, e.Quantity, e.FromSlotId,
       b.PackedQty, b.WipRemainingQty
FROM MES.FVN_HandlingUnitMaterialEvent e
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=e.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=e.MaterialLotId
LEFT JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=e.HandlingUnitId AND b.MaterialLotId=e.MaterialLotId
WHERE e.ProductionLotId=@LotId AND e.EventType='CONSUME_FROM_WIP'
ORDER BY e.HandlingUnitMaterialEventId DESC;", productionLotId, null);
        }

        /// <summary>Tem công đoạn của LOT (chỉ đọc). Bảng của migration 035; lỗi thì màn hình tự lùi về danh sách đang hiện.</summary>
        public static DataTable ListProcessLabels(long productionLotId, string operationNo)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand(
                "SELECT * FROM MES.FVN_ProductionLabel WHERE ProductionLotId=@LotId AND OperationNo=@Op ORDER BY LabelCode;", cn))
            {
                cmd.Parameters.Add("@LotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@Op", SqlDbType.NVarChar, 40).Value = operationNo;
                var table = new DataTable();
                using (var reader = cmd.ExecuteReader()) table.Load(reader);
                return table;
            }
        }

        private static DataTable LotQuery(string sql, long productionLotId, string qr)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@LotId", SqlDbType.BigInt).Value = productionLotId;
                if (qr != null) cmd.Parameters.Add("@Qr", SqlDbType.NVarChar, 850).Value = qr;
                var table = new DataTable();
                using (var reader = cmd.ExecuteReader()) table.Load(reader);
                return table;
            }
        }

        /// <summary>Trả về dòng thông tin khi thùng thuộc dòng kế hoạch khác lệnh của LOT; null nếu không.</summary>
        public static DataRow CheckCrossOrderConsume(string qr, long productionLotId)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand("MES.usp_FVN_CrossOrderConsume_Check", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@HandlingUnitQrPayload", SqlDbType.NVarChar, 850).Value = qr;
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                var table = new DataTable();
                using (var reader = cmd.ExecuteReader()) table.Load(reader);
                return table.Rows.Count > 0 && Convert.ToBoolean(table.Rows[0]["IsCrossOrder"]) ? table.Rows[0] : null;
            }
        }

        public static void ConfirmCrossOrderConsume(string qr, long productionLotId)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand("MES.usp_FVN_CrossOrderConsume_Confirm", cn) { CommandType = CommandType.StoredProcedure })
            {
                cmd.Parameters.Add("@HandlingUnitQrPayload", SqlDbType.NVarChar, 850).Value = qr;
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = AuthorizationGuard.ActorCode;
                cmd.ExecuteNonQuery();
            }
        }

        /// <summary>"FG", "WIP" hoặc null nếu mã hàng của lệnh chưa có chính sách đang hiệu lực.</summary>
        public static string GetOutputLotType(long productionOrderId)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand(@"
SELECT p.OutputLotType
FROM MES.FVN_ProductionOrder o
JOIN MES.FVN_ProductionPartPolicy p ON p.SiteCode=o.SiteCode AND p.PartNo=o.ProductPartNo AND p.IsActive=1
WHERE o.ProductionOrderId=@OrderId;", cn))
            {
                cmd.Parameters.Add("@OrderId", SqlDbType.BigInt).Value = productionOrderId;
                object value = cmd.ExecuteScalar();
                return value == null || value == DBNull.Value ? null : Convert.ToString(value).Trim().ToUpperInvariant();
            }
        }

        /// <summary>
        /// Linh kiện theo BOM của lệnh chứa LOT, kèm lượng đã tiêu hao (cả lệnh và riêng LOT này).
        /// Lượng theo LOT lấy từ vết thùng (FVN_HandlingUnitMaterialEvent), tức là đường quét QR.
        /// </summary>
        public static DataTable ListLotMaterials(long productionLotId)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand(@"
SELECT m.ProductionOrderMaterialId, m.ComponentPartNo, m.OperationNo, m.RequiredQty, m.UomCode,
       m.IsBackflush, o.PlannedQty AS OrderPlannedQty,
       ISNULL(c.OrderConsumedQty,0) AS OrderConsumedQty, ISNULL(c.LotConsumedQty,0) AS LotConsumedQty
FROM MES.FVN_ProductionLot l
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
JOIN MES.FVN_ProductionOrderMaterial m ON m.ProductionOrderId=o.ProductionOrderId
OUTER APPLY
(
    SELECT SUM(x.Qty) AS OrderConsumedQty,
           SUM(CASE WHEN x.ForLot=1 THEN x.Qty ELSE 0 END) AS LotConsumedQty
    FROM
    (
        SELECT t.Quantity AS Qty,
               CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMaterialEvent h
                                WHERE h.MaterialExecutionEventId=e.MaterialExecutionEventId
                                  AND h.ProductionLotId=l.ProductionLotId) THEN 1 ELSE 0 END AS ForLot
        FROM MES.FVN_MaterialExecutionEvent e
        JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=e.InventoryTransactionId
        WHERE e.ProductionOrderMaterialId=m.ProductionOrderMaterialId AND e.EventType='CONSUME'
    ) x
) c
WHERE l.ProductionLotId=@LotId
ORDER BY m.OperationNo, m.ComponentPartNo;", cn))
            {
                cmd.Parameters.Add("@LotId", SqlDbType.BigInt).Value = productionLotId;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table;
            }
        }

        public static DataRow GetPackSpec(string siteCode, string partNo)
        {
            using (var cn = Open())
            using (var cmd = new SqlCommand(@"
SELECT QtyPerCarton, QtyPerPallet, IsActive
FROM MES.FVN_ProductionPackSpec
WHERE SiteCode=@Site AND PartNo=@Part;", cn))
            {
                cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@Part", SqlDbType.NVarChar, 100).Value = partNo;
                var table = new DataTable();
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
                return table.Rows.Count == 0 ? null : table.Rows[0];
            }
        }

        public static void SavePackSpec(string siteCode, string partNo, int qtyPerCarton, int? qtyPerPallet)
        {
            var session = AuthorizationGuard.DemandActionAndScope("MES.PRODUCTION_EXECUTION", "APPROVE",
                "SITE", siteCode, siteCode);
            using (var cn = Open())
            using (var cmd = new SqlCommand(@"
SET XACT_ABORT ON;
BEGIN TRAN;
UPDATE MES.FVN_ProductionPackSpec WITH (UPDLOCK, HOLDLOCK)
   SET QtyPerCarton=@Carton, QtyPerPallet=@Pallet, IsActive=1, UpdatedAtUtc=SYSUTCDATETIME(), UpdatedBy=@Actor
 WHERE SiteCode=@Site AND PartNo=@Part;
IF @@ROWCOUNT=0
    INSERT MES.FVN_ProductionPackSpec(SiteCode,PartNo,QtyPerCarton,QtyPerPallet,IsActive,UpdatedBy)
    VALUES(@Site,@Part,@Carton,@Pallet,1,@Actor);
COMMIT;", cn))
            {
                cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = siteCode;
                cmd.Parameters.Add("@Part", SqlDbType.NVarChar, 100).Value = partNo;
                cmd.Parameters.Add("@Carton", SqlDbType.Int).Value = qtyPerCarton;
                cmd.Parameters.Add("@Pallet", SqlDbType.Int).Value = (object)qtyPerPallet ?? DBNull.Value;
                cmd.Parameters.Add("@Actor", SqlDbType.NVarChar, 100).Value = session.ActorCode;
                cmd.ExecuteNonQuery();
            }
        }

        private static SqlConnection Open()
        {
            var setting = ConfigurationManager.ConnectionStrings["FVN_PCTP"];
            if (setting == null || string.IsNullOrWhiteSpace(setting.ConnectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            var cn = new SqlConnection(setting.ConnectionString);
            cn.Open();
            return cn;
        }
    }
}
