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
