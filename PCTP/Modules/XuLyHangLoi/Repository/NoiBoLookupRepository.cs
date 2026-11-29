using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.XuLyHangLoi.Models;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Modules.XuLyHangLoi.Repository
{
    public sealed class NoiBoLookupRepository
        : SqlRepositoryBase, INoiBoLookupRepository
    {
        private readonly ISiteContext _site;

        public NoiBoLookupRepository(PhieuSqlExecutor sql, IUnitOfWork unitOfWork)
            : this(sql, unitOfWork, AppSettingsSiteContext.Default)
        {
        }

        public NoiBoLookupRepository(PhieuSqlExecutor sql, IUnitOfWork unitOfWork, ISiteContext site)
            : base(sql, unitOfWork)
        {
            _site = site ?? throw new ArgumentNullException(nameof(site));
        }

        public List<DeptLookupItem> GetActiveDepartments()
        {
            // Một database duy nhất (FVN_PCTP): bộ phận lấy từ danh mục bộ phận sản xuất của Site đang làm việc,
            // không còn đọc chéo sang Bravo (B7R2_FCC.dbo.B20Dept).
            const string sql = @"
SELECT DepartmentCode AS Code, DepartmentName AS Name
FROM dbo.FVN_ProductionDepartment
WHERE SiteCode = @site
  AND IsActive = 1
ORDER BY DepartmentCode;";

            DataTable dt = LoadData(sql, new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode });
            var list = new List<DeptLookupItem>(dt.Rows.Count);

            foreach (DataRow row in dt.Rows)
            {
                list.Add(new DeptLookupItem
                {
                    Code = Convert.ToString(row["Code"])?.Trim(),
                    Name = Convert.ToString(row["Name"])?.Trim()
                });
            }

            return list;
        }

        public string GetItemName(string itemCode)
        {
            if (string.IsNullOrWhiteSpace(itemCode))
                return null;

            const string sql = @"
SELECT TOP (1) Name
FROM dbo.vFVN_PCTP_ItemCatalog
WHERE Code = @ItemCode;";

            DataTable dt = LoadData(
                sql,
                new System.Data.SqlClient.SqlParameter("@ItemCode", SqlDbType.NVarChar, 100)
                {
                    Value = itemCode.Trim()
                });

            if (dt.Rows.Count == 0)
                return null;

            return dt.Rows[0]["Name"] == DBNull.Value
                ? string.Empty
                : Convert.ToString(dt.Rows[0]["Name"]);
        }

        public List<ItemLookupItem> GetItemCatalog()
        {
            const string sql = @"
SELECT LTRIM(RTRIM(Code)) AS ItemCode, Name AS ItemName
FROM dbo.vFVN_PCTP_ItemCatalog
WHERE Code IS NOT NULL
  AND LTRIM(RTRIM(Code)) <> N''
ORDER BY Code;";

            return MapItems(LoadData(sql));
        }

        public List<ItemLookupItem> FindItemsByLot(string lotNo)
        {
            if (string.IsNullOrWhiteSpace(lotNo))
                return new List<ItemLookupItem>();

            // Khóa LOT chuẩn (20 ký tự, hoặc 13 ký tự với LOT cũ) rồi so khớp tiền tố,
            // cùng quy ước với STOCKTP/SlotLot.
            string key = PCTP.Shared.Helpers.LotNoHelper.GetStockTpKey(lotNo.Trim());
            key = (key ?? string.Empty)
                .Replace("\\", "\\\\")
                .Replace("%", "\\%")
                .Replace("_", "\\_")
                .Replace("[", "\\[");

            const string sql = @"
SELECT x.ItemCode, MAX(i.Name) AS ItemName
FROM (
    SELECT LTRIM(RTRIM(sl.ItemCode)) AS ItemCode
    FROM dbo.FVN_SlotLot sl
    WHERE sl.LotNo LIKE @Lot + N'%' ESCAPE N'\'
      AND sl.ItemCode IS NOT NULL
    UNION
    SELECT LTRIM(RTRIM(sh.ItemCode))
    FROM dbo.FVN_StockHistory sh
    WHERE sh.LotNo LIKE @Lot + N'%' ESCAPE N'\'
      AND sh.ItemCode IS NOT NULL
) x
LEFT JOIN dbo.vFVN_PCTP_ItemCatalog i ON i.Code = x.ItemCode
WHERE x.ItemCode <> N''
GROUP BY x.ItemCode
ORDER BY x.ItemCode;";

            return MapItems(LoadData(
                sql,
                new System.Data.SqlClient.SqlParameter("@Lot", SqlDbType.NVarChar, 100)
                {
                    Value = key
                }));
        }

        public List<ItemLotRef> GetLotsDeliveredBetween(DateTime tuNgay, DateTime denNgay, string itemCode)
        {
            var ps = new List<System.Data.SqlClient.SqlParameter>
            {
                new System.Data.SqlClient.SqlParameter("@tu", SqlDbType.Date) { Value = tuNgay.Date },
                new System.Data.SqlClient.SqlParameter("@den", SqlDbType.Date) { Value = denNgay.Date }
            };

            string itemFilter = string.Empty;
            if (!string.IsNullOrWhiteSpace(itemCode))
            {
                itemFilter = "  AND MAHANG = @ma\n";
                ps.Add(new System.Data.SqlClient.SqlParameter("@ma", SqlDbType.NVarChar, 100) { Value = itemCode.Trim() });
            }

            string sql = @"
SELECT MAHANG, LOT
FROM dbo.FVN_LUUPHIEUGIAOHANG
WHERE NGAYGIAO >= @tu
  AND NGAYGIAO < DATEADD(DAY, 1, @den)
  AND LOT IS NOT NULL
" + itemFilter + ";";

            var result = new List<ItemLotRef>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (DataRow row in LoadData(sql, ps.ToArray()).Rows)
            {
                string ma = Convert.ToString(row["MAHANG"])?.Trim();
                if (string.IsNullOrEmpty(ma)) continue;

                // Cột LOT có thể ghép nhiều LOT: tách bằng helper dùng chung.
                foreach (var part in PCTP.Common.LotCodeHelper.ParseCompositeLotTolerant(
                    Convert.ToString(row["LOT"]), null))
                {
                    if (!part.IsValid) continue;
                    if (seen.Add(ma + "|" + part.LotNo.Trim()))
                        result.Add(new ItemLotRef { ItemCode = ma, LotNo = part.LotNo.Trim() });
                }
            }

            return result;
        }

        public List<ItemLotRef> GetLotsOfDefectDocsBetween(DateTime tuNgay, DateTime denNgay, string itemCode)
        {
            var ps = new List<System.Data.SqlClient.SqlParameter>
            {
                new System.Data.SqlClient.SqlParameter("@tu", SqlDbType.Date) { Value = tuNgay.Date },
                new System.Data.SqlClient.SqlParameter("@den", SqlDbType.Date) { Value = denNgay.Date }
            };

            string itemFilter = string.Empty;
            if (!string.IsNullOrWhiteSpace(itemCode))
            {
                itemFilter = "  AND ct.MaHang = @ma\n";
                ps.Add(new System.Data.SqlClient.SqlParameter("@ma", SqlDbType.NVarChar, 100) { Value = itemCode.Trim() });
            }

            string sql = @"
SELECT DISTINCT LTRIM(RTRIM(ct.MaHang)) AS MaHang, LTRIM(RTRIM(ct.LotNo)) AS LotNo
FROM FVN_PhieuTraHangCT ct
JOIN FVN_PhieuTraHang h ON h.Id = ct.PhieuTraHangId
WHERE ct.MaHang IS NOT NULL
  AND ct.LotNo IS NOT NULL
  AND LTRIM(RTRIM(ct.LotNo)) <> N''
  AND (
        (h.CreatedAt >= @tu AND h.CreatedAt < DATEADD(DAY, 1, @den))
     OR EXISTS (
            SELECT 1
            FROM FVN_PhieuXuLyBatThuongCT d
            JOIN FVN_PhieuXuLyBatThuong x ON x.Id = d.PhieuXuLyBatThuongId
            WHERE d.PhieuTraHangCTId = ct.Id
              AND x.CreatedAt >= @tu
              AND x.CreatedAt < DATEADD(DAY, 1, @den))
      )
" + itemFilter + ";";

            var result = new List<ItemLotRef>();

            foreach (DataRow row in LoadData(sql, ps.ToArray()).Rows)
            {
                result.Add(new ItemLotRef
                {
                    ItemCode = Convert.ToString(row["MaHang"]),
                    LotNo = Convert.ToString(row["LotNo"])
                });
            }

            return result;
        }

        private static List<ItemLookupItem> MapItems(DataTable dt)
        {
            var list = new List<ItemLookupItem>(dt.Rows.Count);

            foreach (DataRow row in dt.Rows)
            {
                list.Add(new ItemLookupItem
                {
                    ItemCode = Convert.ToString(row["ItemCode"])?.Trim(),
                    ItemName = row["ItemName"] == DBNull.Value
                        ? string.Empty
                        : Convert.ToString(row["ItemName"])?.Trim()
                });
            }

            return list;
        }

        public List<ScrapSourceLot> FindScrapSourceLots(string itemCode, string lotNo)
        {
            const string sql = @"
SELECT sl.SlotLotId, sl.SlotId, w.Name AS WarehouseName, r.RackName, s.SlotNumber,
       sl.ItemCode, sl.LotNo, sl.Quantity, sl.PhieuStatus
FROM dbo.FVN_SlotLot sl
JOIN dbo.FVN_Slot s      ON s.SlotId = sl.SlotId
JOIN dbo.FVN_Rack r      ON r.RackId = s.RackId
JOIN dbo.FVN_Warehouse w ON w.WarehouseId = r.WarehouseId
WHERE sl.Quantity > 0
  AND sl.PhieuStatus IN (0, 3)
  AND LTRIM(RTRIM(sl.ItemCode)) = @Item
  AND (@Lot = N'' OR sl.LotNo LIKE @Lot + N'%')
ORDER BY sl.PhieuStatus DESC, w.Name, r.RackName, s.SlotNumber, sl.LotNo;";

            DataTable dt = LoadData(
                sql,
                new System.Data.SqlClient.SqlParameter("@Item", SqlDbType.NVarChar, 100) { Value = (itemCode ?? string.Empty).Trim() },
                new System.Data.SqlClient.SqlParameter("@Lot", SqlDbType.NVarChar, 100) { Value = (lotNo ?? string.Empty).Trim() });

            var list = new List<ScrapSourceLot>(dt.Rows.Count);

            foreach (DataRow row in dt.Rows)
            {
                list.Add(new ScrapSourceLot
                {
                    SlotLotId = Convert.ToInt32(row["SlotLotId"]),
                    SlotId = Convert.ToInt32(row["SlotId"]),
                    ViTri = Convert.ToString(row["WarehouseName"]) + " / " + Convert.ToString(row["RackName"]) + " / " + Convert.ToString(row["SlotNumber"]),
                    ItemCode = Convert.ToString(row["ItemCode"])?.Trim(),
                    LotNo = Convert.ToString(row["LotNo"])?.Trim(),
                    Quantity = Convert.ToInt32(row["Quantity"]),
                    PhieuStatus = Convert.ToByte(row["PhieuStatus"])
                });
            }

            return list;
        }

        public List<ItemLookupItem> GetItemsInSlots()
        {
            // Mã hàng lấy từ Slot/SlotLot đang chứa hàng; tên lấy từ dbo.vFVN_PCTP_ItemCatalog (nếu có).
            const string sql = @"
SELECT x.ItemCode, MAX(i.Name) AS ItemName
FROM (
    SELECT DISTINCT LTRIM(RTRIM(sl.ItemCode)) AS ItemCode
    FROM dbo.FVN_SlotLot sl
    WHERE sl.Quantity > 0
      AND sl.PhieuStatus = 0          -- loại hàng NG cách ly (PhieuStatus = 3)
      AND sl.ItemCode IS NOT NULL
      AND LTRIM(RTRIM(sl.ItemCode)) <> ''
) x
LEFT JOIN dbo.vFVN_PCTP_ItemCatalog i ON i.Code = x.ItemCode
GROUP BY x.ItemCode
ORDER BY x.ItemCode;";

            DataTable dt = LoadData(sql);
            var list = new List<ItemLookupItem>(dt.Rows.Count);

            foreach (DataRow row in dt.Rows)
            {
                list.Add(new ItemLookupItem
                {
                    ItemCode = Convert.ToString(row["ItemCode"]),
                    ItemName = row["ItemName"] == DBNull.Value
                        ? string.Empty
                        : Convert.ToString(row["ItemName"])
                });
            }

            return list;
        }
    }
}
