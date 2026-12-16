using System.Linq;

namespace PCTP.AI
{
    /// <summary>Câu SQL viết sẵn theo schema thật, chạy không qua model. Thêm câu hỏi hay gặp vào đây.</summary>
    internal static class PctpAiQueries
    {
        internal sealed class Query
        {
            public string Title, Sql, Chart, Note, Permission;
        }

        public static Query Find(string question)
        {
            string q = " " + PctpAiGuides.Normalize(question) + " ";
            bool Has(params string[] words) => words.Any(w => q.Contains(" " + w + " "));
            if (Has("quy trinh", "cach", "lam sao", "huong dan")) return null;
            if (!Has("thong ke", "bieu do", "bao nhieu", "so po")) return null;
            string chart = Has("tron") ? "pie" : Has("duong") ? "line" : "bar";

            if (Has("po") && Has("nha cung cap", "ncc"))
                return new Query
                {
                    Title = "Số PO linh kiện theo nhà cung cấp", Chart = chart,
                    Permission = "WAREHOUSE.COMPONENT_RECEIPT",
                    Note = "Tính mọi PO đã phát hành (không gồm DRAFT, CANCELLED).",
                    Sql = @"SELECT SupplierNameSnapshot AS [Nhà cung cấp], COUNT(*) AS [Số PO]
FROM MES.FVN_ComponentPurchaseOrder
WHERE SiteCode = @site AND Status NOT IN ('DRAFT','CANCELLED')
GROUP BY SupplierNameSnapshot ORDER BY COUNT(*) DESC"
                };

            if (Has("san xuat") && Has("firm"))
                return new Query
                {
                    Title = "Dòng kế hoạch FIRM chưa có sản lượng", Chart = chart,
                    Permission = "MES.PRODUCTION_EXECUTION",
                    Note = "Đếm theo dòng kế hoạch. \"Lý do\" là tình trạng lệnh sản xuất, chưa phải nguyên nhân gốc (thiếu linh kiện, máy, người).",
                    Sql = @"SELECT x.TinhTrang AS [Tình trạng], COUNT(*) AS [Số dòng], SUM(x.PlannedQty) AS [SL kế hoạch]
FROM (
    SELECT l.PlannedQty,
        CASE WHEN o.Total = 0 THEN N'Chưa tạo lệnh sản xuất'
             WHEN o.Running > 0 THEN N'Đang chạy, chưa ghi sản lượng'
             WHEN o.Paused > 0 THEN N'Lệnh đang tạm dừng'
             WHEN o.Released > 0 THEN N'Đã phát hành lệnh, chưa chạy'
             WHEN o.Created > 0 THEN N'Đã tạo lệnh, chưa phát hành'
             ELSE N'Trạng thái lệnh khác' END AS TinhTrang
    FROM MES.FVN_ProductionPlanLine l
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = l.ProductionPlanId
    OUTER APPLY (
        SELECT COUNT(*) AS Total, SUM(CompletedQty) AS Done,
            SUM(CASE WHEN Status = 'RUNNING' THEN 1 ELSE 0 END) AS Running,
            SUM(CASE WHEN Status = 'PAUSED' THEN 1 ELSE 0 END) AS Paused,
            SUM(CASE WHEN Status = 'RELEASED' THEN 1 ELSE 0 END) AS Released,
            SUM(CASE WHEN Status = 'CREATED' THEN 1 ELSE 0 END) AS Created
        FROM MES.FVN_ProductionOrder
        WHERE ProductionPlanLineId = l.ProductionPlanLineId AND Status <> 'CANCELLED') o
    WHERE p.SiteCode = @site AND (p.Status = 'FIRM' OR p.WorkflowStatusCode = 20) AND ISNULL(o.Done, 0) = 0
) x
GROUP BY x.TinhTrang ORDER BY COUNT(*) DESC"
                };
            return null;
        }
    }
}
