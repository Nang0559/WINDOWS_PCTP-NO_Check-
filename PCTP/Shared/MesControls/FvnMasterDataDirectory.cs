using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;

namespace PCTP.Shared.MesControls
{
    /// <summary>
    /// Nguồn dữ liệu gốc chuẩn cho các ô chọn dùng chung (cùng vai trò với <see cref="FvnSiteDirectory"/> cho Site):
    /// Chuyền, Bộ phận, Ca, Part và Máy của MỘT Site. Màn hình phải dùng các ô chọn (<see cref="FvnProductionLineLookupEdit"/>,
    /// <see cref="FvnDepartmentLookupEdit"/>, <see cref="FvnShiftLookupEdit"/>, <see cref="FvnPartLookupEdit"/>) nạp từ đây,
    /// không cho gõ tay các mã này.
    /// <para>Chỉ ĐỌC dữ liệu gốc. Người gọi chịu trách nhiệm đã kiểm tra quyền với Site (Site lấy từ
    /// <see cref="FvnSiteLookupEdit"/>, vốn đã giới hạn theo phạm vi dữ liệu của chức năng).</para>
    /// <para>Nguồn: dbo.FVN_ProductionLine, dbo.FVN_ProductionDepartment (mỗi bộ phận thuộc đúng một chuyền),
    /// MES.FVN_ProductionShift, IFS.FVN_InventoryPart, MES.FVN_ProductionLotMachineCodeMap. Chỉ lấy dòng đang hoạt động.</para>
    /// </summary>
    public static class FvnMasterDataDirectory
    {
        /// <summary>Chuyền: LineCode (3 ký tự), LineName, LineDisplay "LineCode - LineName".</summary>
        public const string LinesSql = @"SELECT LineCode, LineName, LineCode + N' - ' + LineName AS LineDisplay
FROM dbo.FVN_ProductionLine WHERE SiteCode = @SiteCode AND IsActive = 1 ORDER BY LineCode;";

        /// <summary>Bộ phận: DepartmentCode (4 ký tự), DepartmentName, LineCode (chuyền chứa bộ phận), DepartmentDisplay.</summary>
        public const string DepartmentsSql = @"SELECT DepartmentCode, DepartmentName, LineCode,
       DepartmentCode + N' - ' + DepartmentName AS DepartmentDisplay
FROM dbo.FVN_ProductionDepartment WHERE SiteCode = @SiteCode AND IsActive = 1 ORDER BY DepartmentCode;";

        /// <summary>Ca: ShiftCode, ShiftName, ShiftDisplay.</summary>
        public const string ShiftsSql = @"SELECT ShiftCode, ShiftName, ShiftCode + N' - ' + ShiftName AS ShiftDisplay
FROM MES.FVN_ProductionShift WHERE SiteCode = @SiteCode AND IsActive = 1 ORDER BY ShiftCode;";

        /// <summary>Part: PartNo, Description, UnitMeas, PartStatus (IFS Inventory Part của Site).</summary>
        public const string PartsSql = @"SELECT PartNo, Description, UnitMeas, PartStatus
FROM IFS.FVN_InventoryPart WHERE SiteCode = @SiteCode ORDER BY PartNo;";

        /// <summary>Máy theo cặp Chuyền + Bộ phận: LotLineCode, DepartmentCode, MachineCode (4 ký tự, đã cắt khoảng trắng).</summary>
        public const string MachinesSql = @"SELECT LotLineCode, DepartmentCode, RTRIM(DepartmentCode4) AS MachineCode
FROM MES.vw_FVN_ProductionLotDepartmentScope WHERE SiteCode = @SiteCode AND IsActive = 1 ORDER BY DepartmentCode, LotLineCode;";

        /// <summary>Chuyền IFS (IFS.FVN_ProductionLine, mã như FACE_ASSY): mã dùng trong kế hoạch sản xuất và chính sách theo dõi BTP. Khác với <see cref="LinesSql"/> (mã LOT 3 ký tự).</summary>
        public const string IfsLinesSql = @"SELECT ProductionLineCode AS LineCode, Description AS LineName,
       ProductionLineCode + N' - ' + ISNULL(Description, N'') AS LineDisplay
FROM IFS.FVN_ProductionLine WHERE SiteCode = @SiteCode AND IsActive = 1 ORDER BY ProductionLineCode;";

        /// <summary>Công đoạn xuất hiện trên dòng BOM IFS của Site (IFS.FVN_BomComponent.OperationNo, bỏ dòng trống).</summary>
        public const string BomOperationsSql = @"SELECT DISTINCT CONVERT(nvarchar(40), OperationNo) AS OperationNo
FROM IFS.FVN_BomComponent WHERE SiteCode = @SiteCode AND OperationNo IS NOT NULL ORDER BY 1;";

        public static DataTable IfsProductionLines(string siteCode) { return Load(IfsLinesSql, "IfsProductionLine", siteCode); }
        public static DataTable BomOperations(string siteCode) { return Load(BomOperationsSql, "BomOperation", siteCode); }
        public static DataTable ProductionLines(string siteCode) { return Load(LinesSql, "ProductionLine", siteCode); }
        public static DataTable Departments(string siteCode) { return Load(DepartmentsSql, "Department", siteCode); }
        public static DataTable Shifts(string siteCode) { return Load(ShiftsSql, "Shift", siteCode); }
        public static DataTable Parts(string siteCode) { return Load(PartsSql, "Part", siteCode); }
        public static DataTable Machines(string siteCode) { return Load(MachinesSql, "Machine", siteCode); }

        /// <summary>Chuẩn hóa mã Site (cắt khoảng trắng, chữ hoa); ném lỗi khi rỗng.</summary>
        public static string NormalizeSite(string siteCode)
        {
            string site = (siteCode ?? string.Empty).Trim().ToUpperInvariant();
            if (site.Length == 0) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            return site;
        }

        private static string ConnectionString()
        {
            ConnectionStringSettings settings = ConfigurationManager.ConnectionStrings["FVN_PCTP"];
            if (settings == null || string.IsNullOrWhiteSpace(settings.ConnectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP.");
            return settings.ConnectionString;
        }

        private static DataTable Load(string sql, string tableName, string siteCode)
        {
            string site = NormalizeSite(siteCode);
            var table = new DataTable(tableName);
            using (var cn = new SqlConnection(ConnectionString()))
            using (var cmd = new SqlCommand(sql, cn))
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(table);
            }
            table.AcceptChanges();
            return table;
        }
    }
}
