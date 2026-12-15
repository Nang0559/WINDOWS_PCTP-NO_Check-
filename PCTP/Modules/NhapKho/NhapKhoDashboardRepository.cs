using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using PCTP.Shared.Models;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using System;
using System.Collections.Generic;
using System.Linq;
using System.Data;
using System.Data.SqlClient;


namespace PCTP.Modules.NhapKho
{
    public sealed class NhapKhoDashboardRepository
         : SqlRepositoryBase,
           INhapKhoDashboardRepository
    {
        private readonly ISiteContext _site;

        // Chỉ được đọc khi câu SQL có @site (xem SqlRepositoryBase.WithAmbientSite) nên các truy vấn khác không bị hỏi Site.
        protected override string AmbientSiteCode => _site.SiteCode;

        public NhapKhoDashboardRepository(
            PhieuSqlExecutor db,
            IUnitOfWork uow,
            ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        // ── Chuẩn hoá khoá LOT ngay trong SQL — tương đương LotCodeHelper.TrimTo:
        // nếu LOT đủ 20 ký tự (LEN_HEAD_FIXED) thì lấy 20, ngắn hơn thì lấy tối đa 13
        // (LEN_LEGACY_KEY) — tự chuẩn hoá từng phía độc lập rồi so bằng nhau.
        // Đây là bản rút gọn phù hợp cho JOIN tập hợp (aggregate), không hoàn toàn
        // giống AreLotKeysEquivalent (vốn so theo CẶP cụ thể), nhưng đủ dùng cho
        // dashboard cảnh báo — không dùng kết quả này để ghi/trừ kho.
        private const string NORMALIZE_LOT_EXPR =
            "CASE WHEN LEN({0}) >= 20 THEN LEFT({0},20) ELSE LEFT({0},13) END";

        private string LotKeyStockTp => string.Format(NORMALIZE_LOT_EXPR, "s.LOT");
        private string LotKeySlotLot => string.Format(NORMALIZE_LOT_EXPR, "sl.LotNo");

        private string LotKeyStockTpT => string.Format(NORMALIZE_LOT_EXPR, "t.LOT");

        private string LotKeyPending => string.Format(NORMALIZE_LOT_EXPR, "h.LotGoc");

        private string BuildSqlLech(string selectClause)
        {
            return $@"
            WITH Stock AS
            (
                SELECT {LotKeyStockTp} AS LotKey,
                       MAX(s.LOT) AS LotNo,
                       MAX(s.PART) AS ItemCode,
                       MAX(s.NAME) AS ItemName,
                       SUM(ISNULL(s.SLCONLAI,0)) AS Qty
                FROM MES.vw_FVN_FgLotRegister s
                WHERE s.SiteCode = @site
                GROUP BY {LotKeyStockTp}
            ),
            ActiveSlot AS
            (
                SELECT {LotKeySlotLot} AS LotKey,
                       MAX(sl.LotNo) AS LotNo,
                       MAX(sl.ItemCode) AS ItemCode,
                       SUM(ISNULL(sl.Quantity,0)) AS Qty
                FROM dbo.FVN_SlotLot sl
                JOIN dbo.FVN_Slot sls ON sls.SiteCode = sl.SiteCode AND sls.SlotId = sl.SlotId
                JOIN dbo.FVN_Rack slr ON slr.SiteCode = sls.SiteCode AND slr.RackId = sls.RackId
                JOIN dbo.FVN_Warehouse slw ON slw.SiteCode = slr.SiteCode AND slw.WarehouseId = slr.WarehouseId
                WHERE sl.PhieuStatus = 0
                  AND sl.SiteCode = @site AND slw.AreaCode = @FgArea   -- đối chiếu thành phẩm: chỉ Kho FG của Site hiện tại
                GROUP BY {LotKeySlotLot}
            ),
            Pending AS
            (
                -- Hàng đã pick nhưng chưa xác nhận giao vẫn thuộc tồn STOCKTP theo quy tắc nghiệp vụ.
                SELECT {LotKeyPending} AS LotKey,
                       MAX(h.LotGoc) AS LotNo,
                       MAX(h.MaHang) AS ItemCode,
                       SUM(ISNULL(h.SoLuong,0)) AS Qty
                FROM dbo.FVN_HangChoGiao h
                WHERE h.SiteCode = @site
                  AND h.TrangThai = 'ChoGiao'
                  AND ISNULL(h.SoLuong,0) > 0
                  AND NULLIF(LTRIM(RTRIM(h.LotGoc)), '') IS NOT NULL
                GROUP BY {LotKeyPending}
            ),
            AllLotKeys AS
            (
                SELECT LotKey FROM Stock
                UNION
                SELECT LotKey FROM ActiveSlot
                UNION
                SELECT LotKey FROM Pending
            )
            {selectClause}
            FROM AllLotKeys k
            LEFT JOIN Stock s ON s.LotKey = k.LotKey
            LEFT JOIN ActiveSlot a ON a.LotKey = k.LotKey
            LEFT JOIN Pending p ON p.LotKey = k.LotKey
            WHERE ISNULL(s.Qty,0) <> ISNULL(a.Qty,0) + ISNULL(p.Qty,0)";
        }

        private string BuildSqlLech() => BuildSqlLech(@"
            SELECT
                COALESCE(s.LotNo, a.LotNo, p.LotNo) AS LOT,
                COALESCE(s.ItemCode, a.ItemCode, p.ItemCode) AS PART,
                s.ItemName AS NAME,
                ISNULL(s.Qty,0) AS SL_STOCKTP,
                ISNULL(a.Qty,0) + ISNULL(p.Qty,0) AS SL_SLOT,
                ISNULL(s.Qty,0) - (ISNULL(a.Qty,0) + ISNULL(p.Qty,0)) AS ChenhLech");

        public int DemLechDoiChieu()
        {
            // BuildSqlLech() bắt đầu bằng WITH (CTE). Không được nhúng CTE vào
            // derived table "FROM ( ... )" vì SQL Server yêu cầu WITH ở cấp statement.
            // Dùng cùng CTE nhưng đổi projection thành COUNT(*) để giữ đúng semantics.
            object kq = ExecuteScalar(BuildSqlLech("SELECT COUNT(*)"), FgAreaParameter());
            return int.TryParse(kq?.ToString(), out int v) ? v : 0;
        }

        public DataTable GetGridLechDoiChieu()
            => LoadData(BuildSqlLech(), FgAreaParameter());

        // ── các method khác giữ nguyên như bản trước ──

        public int DemPhieuChoNhap()
        {
            object kq = ExecuteScalar(
                "SELECT COUNT(*) FROM dbo.vFVN_NhapTP" + ReceivingWorklistFilter.WhereClause + ReceivingWorklistFilter.SiteScope);
            return int.TryParse(kq?.ToString(), out int v) ? v : 0;
        }

        public DataTable GetGridChoNhap() => LoadData(@"
            SELECT FIND, LOT_NO, MODEL, TEN_SAN_PHAM, MA_SAN_PHAM, CA_SAN_XUAT,
                   NGAY_SAN_XUAT, SL_DA_SAN_XUAT, SL_DA_NHAP,
                   (SL_DA_SAN_XUAT - SL_DA_NHAP) AS SL_CON_THIEU
            FROM dbo.vFVN_NhapTP" + ReceivingWorklistFilter.WhereClause + ReceivingWorklistFilter.SiteScope + @"
            ORDER BY NGAY_SAN_XUAT DESC");

        public int DemDaNhapHomNay()
        {
            object kq = ExecuteScalar(
                @"SELECT COUNT(*) FROM dbo.FVN_SlotLot sl
JOIN dbo.FVN_Slot s ON s.SiteCode = sl.SiteCode AND s.SlotId = sl.SlotId
JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
WHERE sl.PhieuStatus = 0 AND CAST(sl.CreatedDate AS DATE) = CAST(GETDATE() AS DATE)
  AND sl.SiteCode = @site AND w.AreaCode = @FgArea",
                FgAreaParameter());
            return int.TryParse(kq?.ToString(), out int v) ? v : 0;
        }

        /// <summary>
        /// Dashboard receipt rows for the current user's FG warehouse grants.
        /// LocationNo is retained in the result and rechecked in memory so explicit DENY
        /// rules override broad Site/wildcard grants.
        /// </summary>
        public DataTable GetGridDaNhapHomNayTheoPhamViKho()
        {
            UserSession session = AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
            ScopeValueSet scope = session.ResolveScopeValues("WAREHOUSE.RECEIPT", "WAREHOUSE", _site.SiteCode);
            var parameters = new List<SqlParameter> { FgAreaParameter() };
            string locationFilter = BuildWarehouseLocationFilter(scope, "sm.LocationNo", parameters);
            DataTable rows = LoadData($@"
            SELECT sm.LocationNo AS LocationNo,
                   sl.LotNo,
                   COALESCE(NULLIF(RTRIM(it.Model), ''), NULLIF(RTRIM(st.MODEL), ''), '') AS Model,
                   sl.ItemCode,
                   COALESCE(NULLIF(RTRIM(it.Name), ''), RTRIM(st.NAME), '') AS TenSP,
                   st.CASX AS CaSX,
                   st.NGAYSX AS NgaySX,
                   sl.Quantity, sl.TemCode, sl.CreatedDate,
                   s.SlotNumber, r.RackName, w.Name AS WarehouseName
            FROM dbo.FVN_SlotLot sl
            JOIN dbo.FVN_Slot s ON s.SiteCode = sl.SiteCode AND s.SlotId = sl.SlotId
            JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
            JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
            JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode = s.SiteCode AND sm.SlotId = s.SlotId
                AND sm.IsPrimary = 1 AND sm.IsActive = 1
            JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode = s.SiteCode AND ar.SlotId = s.SlotId
                AND ar.IsActive = 1 AND ar.AreaCode = @FgArea
            OUTER APPLY (SELECT TOP (1) t.MODEL, t.NAME, t.CASX, t.NGAYSX
                         FROM MES.vw_FVN_FgLotRegister t
                         WHERE t.SiteCode = sl.SiteCode AND {LotKeyStockTpT} = {LotKeySlotLot}
                         ORDER BY CASE WHEN t.LOT = sl.LotNo THEN 0 ELSE 1 END) st
            OUTER APPLY (SELECT TOP (1) i.Model, i.Name
                         FROM dbo.vFVN_PCTP_ItemCatalog i
                         WHERE i.Code = sl.ItemCode
                         ORDER BY ISNULL(i.IsActive, 0) DESC, i.Id DESC) it
            WHERE sl.PhieuStatus = 0 AND CAST(sl.CreatedDate AS DATE) = CAST(GETDATE() AS DATE)
              AND sl.SiteCode = @site AND w.AreaCode = @FgArea
              AND sm.LocationNo IS NOT NULL
            UNION ALL
            -- Routed FG receipts are written to the canonical MES ledger, not dbo.FVN_SlotLot.
            -- Read the posted receipt document and immutable production destination for the same dashboard.
            SELECT sm.LocationNo AS LocationNo,
                   ml.LotNo,
                   COALESCE(NULLIF(RTRIM(st.MODEL), ''), NULLIF(RTRIM(it.Model), ''), '') AS Model,
                   v.PartNo AS ItemCode,
                   COALESCE(NULLIF(RTRIM(st.NAME), ''), NULLIF(RTRIM(it.Name), ''), v.PartNo) AS TenSP,
                   st.CASX AS CaSX,
                   st.NGAYSX AS NgaySX,
                   rr.Qty AS Quantity,
                   CONVERT(nvarchar(100), rr.ReceiptId) AS TemCode,
                   DATEADD(HOUR, 7, rr.PostedAtUtc) AS CreatedDate,
                   s.SlotNumber, r.RackName, w.Name AS WarehouseName
            FROM MES.FVN_ProductionOutputReceipt rr
            JOIN MES.FVN_ProductionOutputCarton ct ON ct.CartonId=rr.CartonId
            JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=ct.PalletId
            JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
            JOIN MES.FVN_InventoryTransaction tx ON tx.InventoryTransactionId=rr.InventoryTransactionId
            JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=v.SiteCode AND ml.PartNo=v.PartNo AND ml.MaterialLotId=v.MaterialLotId
            JOIN dbo.FVN_Slot s ON s.SiteCode=v.SiteCode AND s.SlotId=COALESCE(rr.DestinationSlotId,tx.ToSlotId,v.DestinationSlotId)
            JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
            JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
            JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId
                AND sm.IsPrimary=1 AND sm.IsActive=1
            JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode=s.SiteCode AND ar.SlotId=s.SlotId
                AND ar.IsActive=1 AND ar.AreaCode=@FgArea
            OUTER APPLY (SELECT TOP (1) x.MODEL, x.NAME, x.CASX, x.NGAYSX
                         FROM MES.vw_FVN_FgLotRegister x
                         WHERE x.SiteCode=v.SiteCode AND x.MaterialLotId=v.MaterialLotId) st
            OUTER APPLY (SELECT TOP (1) i.Model, i.Name
                         FROM dbo.vFVN_PCTP_ItemCatalog i
                         WHERE i.Code=v.PartNo
                         ORDER BY ISNULL(i.IsActive, 0) DESC, i.Id DESC) it
            WHERE rr.ReceiptStatus='POSTED'
              AND rr.InventoryTransactionId IS NOT NULL
              AND tx.MovementType='MOVE' AND tx.ReferenceType='PROD_OUT_RECEIPT'
              AND tx.ReferenceNo=CONVERT(nvarchar(100),rr.ReceiptId)
              AND tx.ToLocationNo=sm.LocationNo
              AND (rr.DestinationSlotId IS NULL OR tx.ToSlotId=rr.DestinationSlotId)
              AND CONVERT(date,DATEADD(HOUR,7,rr.PostedAtUtc))=
                  CONVERT(date,DATEADD(HOUR,7,SYSUTCDATETIME()))
              AND v.SiteCode=@site AND w.AreaCode=@FgArea
              AND sm.LocationNo IS NOT NULL" + locationFilter + @"
            ORDER BY CreatedDate DESC", parameters.ToArray());
            return FilterRowsByWarehouseScope(rows, session);
        }

        public int DemDaNhapHomNayTheoPhamViKho()
            => GetGridDaNhapHomNayTheoPhamViKho().Rows.Count;

        /// <summary>
        /// Reconcile canonical FG ledger quantity against A0 + physical Slot projections
        /// independently for each MES LocationNo. Reserved ledger quantity is shown as
        /// reserved quantity is displayed separately so operators can distinguish held stock from physical A0/Slot stock.
        /// </summary>
        public DataTable GetGridLechDoiChieuTheoPhamViKho()
        {
            UserSession session = AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
            ScopeValueSet scope = session.ResolveScopeValues("WAREHOUSE.RECEIPT", "WAREHOUSE", _site.SiteCode);
            var parameters = new List<SqlParameter>();
            string locationFilter = BuildWarehouseLocationFilter(scope, "k.LocationNo", parameters);
            string sql = @"
WITH Ledger AS
(
    SELECT b.LocationNo,b.SlotId,
           CASE WHEN LEN(ml.LotNo)>=20 THEN LEFT(ml.LotNo,20) ELSE LEFT(ml.LotNo,13) END AS LotKey,
           MAX(ml.LotNo) AS LotNo,
           b.PartNo AS ItemCode,
           SUM(ISNULL(b.OnHandQty,0)) AS LedgerQty,
           SUM(ISNULL(b.ReservedQty,0)) AS ReservedQty
    FROM MES.FVN_InventoryBalance b
    JOIN MES.FVN_MaterialLot ml
      ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
    WHERE b.SiteCode=@site AND ml.LotType='FG' AND b.StockState IN('AVAILABLE','FG')
      AND NULLIF(LTRIM(RTRIM(b.LocationNo)),N'') IS NOT NULL
    GROUP BY b.LocationNo,b.SlotId,b.PartNo,
             CASE WHEN LEN(ml.LotNo)>=20 THEN LEFT(ml.LotNo,20) ELSE LEFT(ml.LotNo,13) END
),
SlotBalance AS
(
    SELECT sm.LocationNo,sl.SlotId,
           CASE WHEN LEN(sl.LotNo)>=20 THEN LEFT(sl.LotNo,20) ELSE LEFT(sl.LotNo,13) END AS LotKey,
           MAX(sl.LotNo) AS LotNo,
           sl.ItemCode AS ItemCode,
           SUM(CASE WHEN r.RackName IN (N'A0',N'RACK_AO') THEN ISNULL(sl.Quantity,0) ELSE 0 END) AS A0Qty,
           SUM(CASE WHEN r.RackName NOT IN (N'A0',N'RACK_AO') THEN ISNULL(sl.Quantity,0) ELSE 0 END) AS SlotQty
    FROM dbo.FVN_SlotLot sl
    JOIN dbo.FVN_Slot s ON s.SiteCode=sl.SiteCode AND s.SlotId=sl.SlotId
    JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
    JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
    JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=s.SiteCode AND sm.SlotId=s.SlotId
      AND sm.IsPrimary=1 AND sm.IsActive=1
    JOIN dbo.FVN_InventoryAreaSlot ar ON ar.SiteCode=s.SiteCode AND ar.SlotId=s.SlotId
      AND ar.IsActive=1 AND ar.AreaCode='FG'
    WHERE sl.SiteCode=@site AND sl.PhieuStatus=0 AND w.AreaCode='FG'
      AND s.IsActive=1 AND r.IsActive=1 AND w.IsActive=1
      AND sm.LocationNo IS NOT NULL
    GROUP BY sm.LocationNo,sl.SlotId,sl.ItemCode,
             CASE WHEN LEN(sl.LotNo)>=20 THEN LEFT(sl.LotNo,20) ELSE LEFT(sl.LotNo,13) END
),
LotKeys AS
(
    SELECT LocationNo,SlotId,ItemCode,LotKey FROM Ledger
    UNION
    SELECT LocationNo,SlotId,ItemCode,LotKey FROM SlotBalance
)
SELECT k.LocationNo,
       k.SlotId,
       CASE WHEN k.SlotId=0 THEN N'CHƯA PHÂN SLOT'
            ELSE ISNULL(r.RackName,N'')+N' / '+CONVERT(nvarchar(12),s.SlotNumber) END AS SlotDisplay,
       w.Name AS WarehouseName,
       r.RackName,
       s.SlotNumber,
       COALESCE(l.LotNo,sb.LotNo) AS LOT,
       COALESCE(l.ItemCode,sb.ItemCode) AS PART,
       ISNULL(l.LedgerQty,0) AS SL_LEDGER,
       ISNULL(sb.A0Qty,0) AS SL_A0,
       ISNULL(sb.SlotQty,0) AS SL_SLOT,
       ISNULL(l.ReservedQty,0) AS SL_DA_GIU,
       ISNULL(l.LedgerQty,0) -
         (ISNULL(sb.A0Qty,0)+ISNULL(sb.SlotQty,0)+ISNULL(l.ReservedQty,0)) AS ChenhLech
FROM LotKeys k
LEFT JOIN Ledger l ON l.LocationNo=k.LocationNo AND l.SlotId=k.SlotId AND l.ItemCode=k.ItemCode AND l.LotKey=k.LotKey
LEFT JOIN SlotBalance sb ON sb.LocationNo=k.LocationNo AND sb.SlotId=k.SlotId AND sb.ItemCode=k.ItemCode AND sb.LotKey=k.LotKey
LEFT JOIN dbo.FVN_Slot s ON s.SiteCode=@site AND s.SlotId=k.SlotId
LEFT JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
WHERE ISNULL(l.LedgerQty,0) <>
      ISNULL(sb.A0Qty,0)+ISNULL(sb.SlotQty,0)+ISNULL(l.ReservedQty,0)" + locationFilter + @"
ORDER BY k.LocationNo,k.SlotId,COALESCE(l.LotNo,sb.LotNo);";
            DataTable rows = LoadData(sql, parameters.ToArray());
            return FilterRowsByWarehouseScope(rows, session);
        }

        public int DemLechDoiChieuTheoPhamViKho()
            => GetGridLechDoiChieuTheoPhamViKho().Rows.Count;

        private static string BuildWarehouseLocationFilter(ScopeValueSet scope, string column,
            IList<SqlParameter> parameters)
        {
            if (scope == null || scope.Unrestricted) return string.Empty;
            var values = (scope.Values ?? Array.Empty<string>())
                .Where(v => !string.IsNullOrWhiteSpace(v))
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            if (values.Count == 0) return " AND 1=0";
            var names = new List<string>();
            for (int i = 0; i < values.Count; i++)
            {
                string name = "@WarehouseLocation" + i.ToString(System.Globalization.CultureInfo.InvariantCulture);
                names.Add(name);
                parameters.Add(new SqlParameter(name, SqlDbType.NVarChar, 100) { Value = values[i] });
            }
            return " AND " + column + " IN (" + string.Join(",", names) + ")";
        }

        private DataTable FilterRowsByWarehouseScope(DataTable rows, UserSession session)
        {
            if (rows == null) throw new InvalidOperationException("Không có dữ liệu thống kê kho FG.");
            if (!rows.Columns.Contains("LocationNo"))
                throw new InvalidOperationException("Thiếu LocationNo trong kết quả; từ chối hiển thị dữ liệu không xác định phạm vi kho.");
            var filtered = rows.Clone();
            foreach (DataRow row in rows.Rows)
            {
                string location = Convert.ToString(row["LocationNo"]);
                if (!string.IsNullOrWhiteSpace(location) &&
                    session.HasDataScope("WAREHOUSE.RECEIPT", "WAREHOUSE", location.Trim(), _site.SiteCode))
                    filtered.ImportRow(row);
            }
            return filtered;
        }

        public DataTable GetGridDaNhapHomNay() => LoadData($@"
            SELECT sl.LotNo,
                   COALESCE(NULLIF(RTRIM(it.Model), ''), NULLIF(RTRIM(st.MODEL), ''), '') AS Model,
                   sl.ItemCode,
                   COALESCE(NULLIF(RTRIM(it.Name), ''), RTRIM(st.NAME), '') AS TenSP,
                   st.CASX AS CaSX,
                   st.NGAYSX AS NgaySX,
                   sl.Quantity, sl.TemCode, sl.CreatedDate,
                   s.SlotNumber, r.RackName, w.Name AS WarehouseName
            FROM dbo.FVN_SlotLot sl
            JOIN dbo.FVN_Slot s ON s.SiteCode = sl.SiteCode AND s.SlotId = sl.SlotId
            JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
            JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
            -- OUTER APPLY TOP 1: mỗi SlotLot đúng 1 dòng (không nhân dòng khi STOCKTP/dbo.vFVN_PCTP_ItemCatalog có bản ghi trùng khoá).
            OUTER APPLY (SELECT TOP (1) t.MODEL, t.NAME, t.CASX, t.NGAYSX
                         FROM MES.vw_FVN_FgLotRegister t
                         WHERE t.SiteCode = sl.SiteCode AND {LotKeyStockTpT} = {LotKeySlotLot}
                         ORDER BY CASE WHEN t.LOT = sl.LotNo THEN 0 ELSE 1 END) st
            OUTER APPLY (SELECT TOP (1) i.Model, i.Name
                         FROM dbo.vFVN_PCTP_ItemCatalog i
                         WHERE i.Code = sl.ItemCode
                         ORDER BY ISNULL(i.IsActive, 0) DESC, i.Id DESC) it
            WHERE sl.PhieuStatus = 0 AND CAST(sl.CreatedDate AS DATE) = CAST(GETDATE() AS DATE)
              AND sl.SiteCode = @site AND w.AreaCode = @FgArea
            ORDER BY sl.CreatedDate DESC", FgAreaParameter());

        /// <summary>
        /// FG available quantity from the canonical MES ledger. This is the only quantity source
        /// used by the MES home dashboard; legacy STOCKTP / SlotLot snapshots are not consulted.
        /// </summary>
        public decimal GetMesAvailableQuantity()
        {
            object value = ExecuteScalar(@"
SELECT ISNULL(SUM(b.OnHandQty - b.ReservedQty), 0)
FROM MES.FVN_InventoryBalance b
INNER JOIN MES.FVN_MaterialLot ml
    ON ml.SiteCode = b.SiteCode AND ml.PartNo = b.PartNo AND ml.MaterialLotId = b.MaterialLotId
WHERE b.SiteCode = @site AND ml.LotType = 'FG'
  AND b.StockState IN ('AVAILABLE','FG');");
            return value == null || value == System.DBNull.Value ? 0m : System.Convert.ToDecimal(value);
        }

        /// <summary>Reserved quantity for FG lots from the canonical MES ledger.</summary>
        public decimal GetMesReservedQuantity()
        {
            object value = ExecuteScalar(@"
SELECT ISNULL(SUM(b.ReservedQty), 0)
FROM MES.FVN_InventoryBalance b
INNER JOIN MES.FVN_MaterialLot ml
    ON ml.SiteCode = b.SiteCode AND ml.PartNo = b.PartNo AND ml.MaterialLotId = b.MaterialLotId
WHERE b.SiteCode = @site AND ml.LotType = 'FG';");
            return value == null || value == System.DBNull.Value ? 0m : System.Convert.ToDecimal(value);
        }

        /// <summary>FG balance by LOT / MES location / stock state, read-only from InventoryBalance.</summary>
        public DataTable GetGridMesInventory() => LoadData(@"
SELECT TOP (500)
       b.LocationNo AS [Vị trí MES],
       b.SlotId AS [SlotId],
       b.StockState AS [Trạng thái],
       b.PartNo AS [Mã hàng],
       ml.LotNo AS [LOT],
       b.OnHandQty AS [Tồn],
       b.ReservedQty AS [Đã giữ],
       b.OnHandQty - b.ReservedQty AS [Khả dụng]
FROM MES.FVN_InventoryBalance b
INNER JOIN MES.FVN_MaterialLot ml
    ON ml.SiteCode = b.SiteCode AND ml.PartNo = b.PartNo AND ml.MaterialLotId = b.MaterialLotId
WHERE b.SiteCode = @site AND ml.LotType = 'FG' AND b.OnHandQty > 0
ORDER BY b.LocationNo, b.StockState, b.PartNo, ml.LotNo");

        /// <summary>FG available quantity grouped by MES location for the home chart.</summary>
        public DataTable GetMesInventoryByLocation() => LoadData(@"
SELECT TOP (30)
       b.LocationNo AS LocationNo,
       SUM(b.OnHandQty - b.ReservedQty) AS AvailableQty
FROM MES.FVN_InventoryBalance b
INNER JOIN MES.FVN_MaterialLot ml
    ON ml.SiteCode = b.SiteCode AND ml.PartNo = b.PartNo AND ml.MaterialLotId = b.MaterialLotId
WHERE b.SiteCode = @site AND ml.LotType = 'FG'
  AND b.StockState IN ('AVAILABLE','FG') AND b.OnHandQty > 0
GROUP BY b.LocationNo
ORDER BY SUM(b.OnHandQty - b.ReservedQty) DESC, b.LocationNo");

        private static SqlParameter FgAreaParameter()
            => new SqlParameter("@FgArea", SqlDbType.VarChar, 8) { Value = WarehouseAreaCodes.Fg };

        public int GetTongTonStockTp()
        {
            object kq = ExecuteScalar(
                "SELECT ISNULL(SUM(SLCONLAI),0) FROM MES.vw_FVN_FgLotRegister WHERE ISNULL(SLCONLAI,0) > 0 AND SiteCode = @site");
            return int.TryParse(kq?.ToString(), out int v) ? v : 0;
        }

        public int GetTongTonRackThat()
        {
            object kq = ExecuteScalar(@"
        SELECT ISNULL(SUM(sl.Quantity),0) FROM dbo.FVN_SlotLot sl
        JOIN dbo.FVN_Slot s ON s.SlotId = sl.SlotId
        JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
        JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
        WHERE sl.PhieuStatus = 0 AND w.Name <> @BulkWarehouseName
          AND s.SiteCode = @site AND w.SiteCode = @site
          AND w.AreaCode = @FgArea   -- dashboard thành phẩm: chỉ Kho FG của Site hiện tại; AreaCode NULL (chưa gán) không còn được tính",
                new SqlParameter("@BulkWarehouseName", BulkImportConfig.WarehouseName),
                new SqlParameter("@FgArea", SqlDbType.VarChar, 8) { Value = WarehouseAreaCodes.Fg });
            return int.TryParse(kq?.ToString(), out int v) ? v : 0;
        }

        /// <summary>Tồn Rack thật của khu vực: mọi Kho của khu vực trừ A0 của chính khu vực đó.</summary>
        public int GetTongTonRackThat(string areaCode)
        {
            string area = WarehouseAreaCodes.Normalize(areaCode);
            if (area == null) return 0;
            object kq = ExecuteScalar(@"
        SELECT ISNULL(SUM(sl.Quantity),0) FROM dbo.FVN_SlotLot sl
        JOIN dbo.FVN_Slot s ON s.SiteCode = sl.SiteCode AND s.SlotId = sl.SlotId
        JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
        JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
        WHERE sl.PhieuStatus = 0 AND w.Name <> @A0Name
          AND s.SiteCode = @site AND w.SiteCode = @site
          AND w.AreaCode = @Area",
                new SqlParameter("@A0Name", SqlDbType.NVarChar, 200) { Value = (object)BulkImportConfig.WarehouseNameForArea(area) ?? string.Empty },
                new SqlParameter("@Area", SqlDbType.VarChar, 8) { Value = area });
            return int.TryParse(kq?.ToString(), out int v) ? v : 0;
        }

        /// <summary>Tồn trong A0 (KHO_AO_NHAP_LOAT / KHO_AO_PART / KHO_AO_WIP) của khu vực tại Site hiện tại.</summary>
        public int GetTongTonKhoTam(string areaCode)
        {
            string area = WarehouseAreaCodes.Normalize(areaCode);
            string a0 = BulkImportConfig.WarehouseNameForArea(area);
            if (area == null || a0 == null) return 0;
            object kq = ExecuteScalar(@"
        SELECT ISNULL(SUM(sl.Quantity),0) FROM dbo.FVN_SlotLot sl
        JOIN dbo.FVN_Slot s ON s.SiteCode = sl.SiteCode AND s.SlotId = sl.SlotId
        JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
        JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
        WHERE sl.PhieuStatus = 0 AND w.Name = @A0Name
          AND s.SiteCode = @site AND w.SiteCode = @site
          AND w.AreaCode = @Area",
                new SqlParameter("@A0Name", SqlDbType.NVarChar, 200) { Value = a0 },
                new SqlParameter("@Area", SqlDbType.VarChar, 8) { Value = area });
            return int.TryParse(kq?.ToString(), out int v) ? v : 0;
        }

        public int GetTongTonKhoTam()
        {
            object kq = ExecuteScalar(@"
        SELECT ISNULL(SUM(sl.Quantity),0) FROM dbo.FVN_SlotLot sl
        JOIN dbo.FVN_Slot s ON s.SlotId = sl.SlotId
        JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
        JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
        WHERE sl.PhieuStatus = 0 AND w.Name = @BulkWarehouseName
          AND s.SiteCode = @site AND w.SiteCode = @site
          AND w.AreaCode = @FgArea   -- A0 của khu vực FG tại Site hiện tại",
                new SqlParameter("@BulkWarehouseName", BulkImportConfig.WarehouseName),
                new SqlParameter("@FgArea", SqlDbType.VarChar, 8) { Value = WarehouseAreaCodes.Fg });
            return int.TryParse(kq?.ToString(), out int v) ? v : 0;
        }
    }
}
