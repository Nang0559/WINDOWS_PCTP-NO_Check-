using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Common;
using PCTP.Domain.Entities;
using PCTP.Domain.Interfaces;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Infrastructure.Repositories
{
    /// <summary>
    /// Toàn bộ thao tác DB cho bảng DOCQRCODE.
    /// </summary>

    public class DocQRRepository : IDocQRRepository
    {
        private readonly SQLPROVIDER _sql;
        private readonly CustomerConfig _cfg;  // ← thêm

        public DocQRRepository(SQLPROVIDER sql, CustomerConfig cfg)
        {
            _sql = sql;
            _cfg = cfg;
        }

        private static string Q(string table) => "[dbo].[" + table + "]";
        private static string NormalizeCode(string value)
        {
            return (value ?? string.Empty).Trim().Replace("-", string.Empty).Replace(" ", string.Empty).ToUpperInvariant();
        }

        private static string QValidated(string table)
        {
            if (string.IsNullOrWhiteSpace(table) || table.Any(ch => !(char.IsLetterOrDigit(ch) || ch == '_')))
                throw new ArgumentException("Tên bảng không hợp lệ.", nameof(table));
            return Q(table);
        }

        private string GetDocQRTable(bool isSP = false)
            => isSP && !string.IsNullOrEmpty(_cfg.Delivery.DocQRTableSP)
                ? _cfg.Delivery.DocQRTableSP
                : _cfg.Delivery.DocQRTable;

        private string GetIfsTable(bool isSP = false)
            => isSP && !string.IsNullOrEmpty(_cfg.Delivery.IfsTableSP)
                ? _cfg.Delivery.IfsTableSP
                : _cfg.Delivery.IfsTable;

        private string GetTmpTable(bool isSP = false)
            => isSP && !string.IsNullOrEmpty(_cfg.Delivery.TmpTableSP)
                ? _cfg.Delivery.TmpTableSP
                : _cfg.Delivery.TmpTable;
        // ════════════════════════════════════════════════════════════════════
        // Overload không tham số — dùng config mặc định (isSP = false)
        // ════════════════════════════════════════════════════════════════════
        public IReadOnlyList<DocQRCode> GetAll() => GetAll(GetDocQRTable());
        public DataTable GetAllAsTable() => GetAllAsTable(GetDocQRTable());
        public int Count() => Count(GetDocQRTable());
        public int GetMaxStt() => GetMaxStt(GetDocQRTable());
        public int CountChuaDG() => CountChuaDG(GetDocQRTable());
        public void InsertFCC(DocQRCode item) => InsertFCC(item, GetDocQRTable(), _cfg.Delivery.CoGear);
        public void UpdateHVN(DocQRCode item) => UpdateHVN(item, GetDocQRTable());
        public void UpdateSlHvn(int stt, int slMoi) => UpdateSlHvn(stt, slMoi, GetDocQRTable());
        public void Delete(int stt) => Delete(stt, GetDocQRTable());
        public void DeleteAll() => DeleteAll(GetDocQRTable());
        public int GetTongSlDaBan(string ma) => GetTongSlDaBan(ma, GetDocQRTable());
        public int GetSoLuongGiaoTheoMa(string ma) => GetSoLuongGiaoTheoMa(ma, GetIfsTable());
        // ════════════════════════════════════════════════════════════════════
        // Overload bool isSP — DocQRService gọi khi biết loại
        // ════════════════════════════════════════════════════════════════════
        public IReadOnlyList<DocQRCode> GetAll(bool isSP) => GetAll(GetDocQRTable(isSP));
        public DataTable GetAllAsTable(bool isSP) => GetAllAsTable(GetDocQRTable(isSP));
        public int Count(bool isSP) => Count(GetDocQRTable(isSP));
        public int GetMaxStt(bool isSP) => GetMaxStt(GetDocQRTable(isSP));
        public int CountChuaDG(bool isSP) => CountChuaDG(GetDocQRTable(isSP));
        public void InsertFCC(DocQRCode item, bool isSP) => InsertFCC(item, GetDocQRTable(isSP), _cfg.Delivery.CoGear);
        public void UpdateHVN(DocQRCode item, bool isSP) => UpdateHVN(item, GetDocQRTable(isSP));
        public void UpdateSlHvn(int stt, int slMoi, bool isSP) => UpdateSlHvn(stt, slMoi, GetDocQRTable(isSP));
        public void Delete(int stt, bool isSP) => Delete(stt, GetDocQRTable(isSP));
        public void DeleteAll(bool isSP) => DeleteAll(GetDocQRTable(isSP));
        public int GetTongSlDaBan(string ma, bool isSP) => GetTongSlDaBan(ma, GetDocQRTable(isSP));
        public int GetSoLuongGiaoTheoMa(string ma, bool isSP) => GetSoLuongGiaoTheoMa(ma, GetIfsTable(isSP));

        // ════════════════════════════════════════════════════════════════════
        // Implementations — giữ nguyên, chỉ nhận tên bảng động
        // ════════════════════════════════════════════════════════════════════
        public IReadOnlyList<DocQRCode> GetAll(string docQrTable)
        {
            string query =
                $"SELECT STT, LOTFCC, MAHANGFCC, MAFCC, SLTEMFCC, " +
                $"       LOTHVN, MAHANGHVN, SLTEMHVN, GIO, KETQUA " +
                $"FROM {Q(docQrTable)} ORDER BY STT";
            DataTable dt = _sql.LoadData1(_sql.B7R2_FCCdb, query);
            var list = new List<DocQRCode>(dt.Rows.Count);
            foreach (DataRow r in dt.Rows)
                list.Add(MapRow(r));
            return list;
        }

        public int GetMaxStt(string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(MAX(STT), 0) FROM {Q(docQrTable)}");
            return int.TryParse(raw, out int v) ? v : 0;
        }

        public DataTable GetAllAsTable(string docQrTable)
        {
            string query =
                $"SELECT STT, LOTFCC, MAHANGFCC, SLTEMFCC, " +
                $"       LOTHVN, MAHANGHVN, SLTEMHVN, GIO, SUALOTHVN, KETQUA " +
                $"FROM {Q(docQrTable)} ORDER BY STT";
            return _sql.LoadData1(_sql.B7R2_FCCdb, query);
        }

        public int Count(string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT COUNT(*) FROM {Q(docQrTable)}");
            return int.TryParse(raw, out int v) ? v : 0;
        }

        public int CountChuaDG(string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT COUNT(*) FROM {Q(docQrTable)} " +
                $"WHERE ISNULL(KETQUA,'') <> 'DG'");
            return int.TryParse(raw, out int v) ? v : 0;
        }
        //YMVN
        public string GetGearName(int gearCode)
        {
            // Tra B20Gear — Code 0 là dòng hợp lệ có Name rỗng (phiếu không phân loại Gear).
            // Không chặn gearCode <= 0 trước khi query vì sẽ loại nhầm Code 0.
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(Name,'') FROM B20Gear WHERE Code = {gearCode}");
            return raw.Trim();
        }

        public string GetGearName(string gear)
        {
            // Gear đã là chuỗi — trả thẳng, không tra DB
            // Dùng cho Purchase_Order_YMVN.Gear = "Gear C :150pcs"
            return gear?.Trim() ?? "";
        }
        public bool KiemTraDuSlGear(string maHang, string gio,
    string gear, int slCan, string docQRTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(SUM(SLTEMFCC),0) " +
                $"FROM [{docQRTable}] " +
                $"WHERE MAHANGFCC = '{Esc(maHang)}' " +
                $"  AND GIO       = '{Esc(gio)}' " +
                $"  AND Gear      = '{Esc(gear)}'");

            return int.TryParse(raw, out int sl) && sl >= slCan;
        }

        public void UpdateGear(int stt, string gear, string docQRTable)
        {
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb,
                $"UPDATE [{docQRTable}] " +
                $"SET Gear = '{Esc(gear)}' " +
                $"WHERE STT = {stt}");
        }

        public DataTable GetThongKeGear(string maHang, string gio,
            string docQRTable)
        {
            string sql =
                $"SELECT Gear, " +
                $"       COUNT(*)        AS SoTem, " +
                $"       SUM(SLTEMFCC)   AS TongSL " +
                $"FROM [{docQRTable}] " +
                $"WHERE MAHANGFCC = '{Esc(maHang)}' " +
                $"  AND GIO       = '{Esc(gio)}' " +
                $"GROUP BY Gear " +
                $"ORDER BY Gear";

            return _sql.LoadData1(_sql.B7R2_FCCdb, sql);
        }
        /// ------------------------------------------------------------
        // Thêm vào IDocQRRepository / DocQRRepository — dùng CHUNG cho mọi nơi cần ID pad
        public string GetIdMaHangPadded(string maHang)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                "SELECT STUFF('00000', 5-LEN(id)+1, LEN(id), id) " +
                $"FROM dbo.vFVN_PCTP_ItemCatalog WHERE code = '{Esc(maHang)}'");
            return raw.Trim(); // luôn "00123"
        }

        public bool KiemTraTemMa(string maHvn) => KiemTraTemMa(maHvn, GetDocQRTable());

        public bool KiemTraTemMa(string maHvn, string docQrTable)
        {
            if (string.IsNullOrWhiteSpace(maHvn)) return false;

            // Chỉ ghép HVN với tem FCC đang chờ trên cùng phiên QR.
            object pending = _sql.ExecuteScalar(
                _sql.B7R2_FCCdb,
                $@"SELECT TOP 1 ISNULL(MAHANGFCC, '')
                   FROM {Q(docQrTable)}
                   WHERE (LOTHVN IS NULL OR LOTHVN = '')
                   ORDER BY STT DESC");

            string maFcc = pending == null || pending == DBNull.Value
                ? string.Empty
                : pending.ToString().Trim();
            if (string.IsNullOrWhiteSpace(maFcc)) return false;

            // Tem khách chứa CustomerPartNo; tem FCC chứa FactoryPartNo (IFS Inventory Part).
            // Sales Part / Cross Reference của IFS là nguồn ánh xạ duy nhất. Không fallback ComparePart,
            // cũng không chấp nhận so khớp trực tiếp khi IFS không trả lời.
            string ifsStatus = CheckDeliveryPartWithIfs(maHvn, maFcc);
            return string.Equals(ifsStatus, "MATCH", StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>
        /// MATCH / MISMATCH / MATCH_CONVERSION / NOT_FOUND / NO_SALES_PART / CATALOG_AMBIGUOUS / ERROR.
        /// Mọi trạng thái ngoài MATCH đều fail-closed, không được trừ tồn.
        /// CustomerPartNo và FactoryPartNo được chuẩn hóa trong hàm IFS: bỏ dấu gạch ngang,
        /// khoảng trắng và so sánh không phân biệt hoa thường.
        /// </summary>
        public string GetDeliveryPartCheckStatus(string customerPartNo, string factoryPartNo)
        {
            return CheckDeliveryPartWithIfs(customerPartNo, factoryPartNo);
        }

        private string CheckDeliveryPartWithIfs(string maHvn, string maFcc)
        {
            if (string.IsNullOrWhiteSpace(_cfg.CustomerNo) || string.IsNullOrWhiteSpace(PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode))
                return "ERROR";
            try
            {
                object status = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    @"SELECT CheckStatus FROM MES.fn_FVN_DeliveryPartCheck(@Site, @Customer, @CustomerPart, @FactoryPart)",
                    new[]
                    {
                        new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode },
                        new SqlParameter("@Customer", SqlDbType.NVarChar, 30) { Value = _cfg.CustomerNo },
                        new SqlParameter("@CustomerPart", SqlDbType.NVarChar, 100) { Value = maHvn.Trim() },
                        new SqlParameter("@FactoryPart", SqlDbType.NVarChar, 100) { Value = maFcc.Trim() }
                    });
                string text = status == null || status == DBNull.Value ? null : status.ToString();
                if (string.Equals(text, "MATCH", StringComparison.OrdinalIgnoreCase) ||
                    string.Equals(text, "MISMATCH", StringComparison.OrdinalIgnoreCase))
                {
                    var candidates = new DeliveryStockPartResolver().ResolveCandidates(
                        PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode,
                        _cfg.CustomerNo,
                        maHvn);
                    var matched = candidates.Where(x => x != null &&
                        string.Equals(NormalizeCode(x.StockPartNo), NormalizeCode(maFcc), StringComparison.OrdinalIgnoreCase)).ToList();

                    if (matched.Count == 0)
                        return "MISMATCH";
                    if (matched.Any(x => !string.Equals(x.SourceKind, "CROSS_REF", StringComparison.OrdinalIgnoreCase)))
                        return "NO_SALES_PART";
                    if (matched.Any(x => x.CatalogCount != 1 || string.IsNullOrWhiteSpace(x.CatalogNo)))
                        return "CATALOG_AMBIGUOUS";
                    if (!string.Equals(text, "MATCH", StringComparison.OrdinalIgnoreCase))
                        return "MISMATCH";
                    if (matched.Select(x => NormalizeCode(x.StockPartNo)).Distinct(StringComparer.OrdinalIgnoreCase).Count() != 1)
                        return "MISMATCH";
                    if (matched.Any(x => !string.Equals(x.QtyConversion, "NONE", StringComparison.OrdinalIgnoreCase)))
                        return "MATCH_CONVERSION";
                    return "MATCH";
                }

                if (text == "MATCH_CONVERSION" || text == "NOT_FOUND" ||
                    text == "NO_SALES_PART" || text == "CATALOG_AMBIGUOUS")
                    return text;
                return "ERROR";
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceError("[DocQRRepository] IFS delivery-part check failed closed: " + ex);
                return "ERROR";
            }
        }

        /// <summary>
        /// Resolve every scanned LOT to one factory PartNo from current Site stock.
        /// MES MaterialLot is a consistency/genealogy link when present; legacy stock LOTs may not yet be MES-linked.
        /// Composite LOT tokens are checked independently and ambiguous factory codes fail closed.
        /// </summary>
        public bool CheckFactoryPartLot(string factoryPartNo, string lotNo)
        {
            if (string.IsNullOrWhiteSpace(factoryPartNo) || string.IsNullOrWhiteSpace(lotNo))
                return false;

            var allocations = PCTP.Common.LotCodeHelper.ParseCompositeLotTolerant(lotNo, null);
            if (allocations.Count == 0 || allocations.Any(x => !x.IsValid))
                return false;

            foreach (var allocation in allocations)
            {
                string lotKey = PCTP.Common.LotCodeHelper.GetSearchKey(allocation.LotNo);
                if (string.IsNullOrWhiteSpace(lotKey) || lotKey.Length < PCTP.Common.LotCodeHelper.LEN_LEGACY_KEY)
                    return false;
                if (!CheckFactoryPartLotSingle(factoryPartNo, lotKey))
                    return false;
            }
            return true;
        }

        private bool CheckFactoryPartLotSingle(string factoryPartNo, string lotKey)
        {
            try
            {
                object raw = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    @"WITH exactStock AS
                      (
                          SELECT DISTINCT s.PART
                          FROM dbo.vFVN_STOCKTP AS s
                          WHERE s.SiteCode = @Site AND s.LOT = @LotKey AND ISNULL(s.SLCONLAI, 0) > 0
                      ),
                      stockMatches AS
                      (
                          SELECT PART FROM exactStock
                          UNION ALL
                          SELECT DISTINCT s.PART
                          FROM dbo.vFVN_STOCKTP AS s
                          WHERE s.SiteCode = @Site AND ISNULL(s.SLCONLAI, 0) > 0
                            AND LEFT(s.LOT, LEN(@LotKey)) = @LotKey
                            AND NOT EXISTS (SELECT 1 FROM exactStock)
                      ),
                      stockGrouped AS
                      (
                          SELECT COUNT(DISTINCT PART) AS PartCount, MIN(PART) AS PartNo
                          FROM stockMatches
                      ),
                      exactMes AS
                      (
                          SELECT DISTINCT m.MaterialLotId, m.PartNo
                          FROM MES.FVN_MaterialLot AS m
                          WHERE m.SiteCode = @Site AND m.LotNo = @LotKey
                      ),
                      mesMatches AS
                      (
                          SELECT MaterialLotId, PartNo FROM exactMes
                          UNION ALL
                          SELECT DISTINCT m.MaterialLotId, m.PartNo
                          FROM MES.FVN_MaterialLot AS m
                          WHERE m.SiteCode = @Site AND LEFT(m.LotNo, LEN(@LotKey)) = @LotKey
                            AND NOT EXISTS (SELECT 1 FROM exactMes)
                      ),
                      mesGrouped AS
                      (
                          SELECT COUNT(DISTINCT MaterialLotId) AS LotCount,
                                 COUNT(DISTINCT PartNo) AS MesPartCount,
                                 MIN(PartNo) AS MesPartNo
                          FROM mesMatches
                      )
                      SELECT CASE WHEN s.PartCount = 1
                                      AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(s.PartNo)), N'-', N''), N' ', N'')) =
                                          UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@FactoryPart)), N'-', N''), N' ', N''))
                                      AND (m.LotCount = 0 OR
                                           (m.LotCount = 1 AND m.MesPartCount = 1
                                            AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(m.MesPartNo)), N'-', N''), N' ', N'')) =
                                                UPPER(REPLACE(REPLACE(LTRIM(RTRIM(s.PartNo)), N'-', N''), N' ', N''))))
                                 THEN 1 ELSE 0 END
                      FROM stockGrouped AS s CROSS JOIN mesGrouped AS m",
                    new[]
                    {
                        new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode },
                        new SqlParameter("@FactoryPart", SqlDbType.NVarChar, 100) { Value = factoryPartNo.Trim() },
                        new SqlParameter("@LotKey", SqlDbType.NVarChar, 100) { Value = lotKey }
                    });
                return raw != null && raw != DBNull.Value && Convert.ToInt32(raw) == 1;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceError("[DocQRRepository] FCC PartNo/LOT check failed closed: " + ex);
                return false;
            }
        }

        public bool KiemTraTemSoLuong(string maHvn, int slTemHvn) => KiemTraTemSoLuong(maHvn, slTemHvn, GetDocQRTable());

        public string ResolveCustomerPartForFactoryPart(string factoryPartNo, string orderTable)
        {
            string siteCode = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode;
            string customerNo = _cfg.CustomerNo;
            if (string.IsNullOrWhiteSpace(factoryPartNo) ||
                string.IsNullOrWhiteSpace(siteCode) ||
                string.IsNullOrWhiteSpace(customerNo))
                return null;

            try
            {
                string orderTableSql = QValidated(orderTable);
                var table = new DataTable();
                using (var cn = new SqlConnection(_sql.B7R2_FCCdb))
                using (var cmd = new SqlCommand(
                    $@"SELECT DISTINCT LTRIM(RTRIM(o.MAHANG)) AS CustomerPartNo
                       FROM {orderTableSql} AS o
                       WHERE NULLIF(LTRIM(RTRIM(o.MAHANG)), N'') IS NOT NULL
                         AND EXISTS
                         (
                             SELECT 1
                             FROM MES.fn_FVN_StockPartCandidates(@Site, @CustomerNo, LTRIM(RTRIM(o.MAHANG))) AS c
                             WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(c.StockPartNo)), N'-', N''), N' ', N'')) =
                                   UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@FactoryPartNo)), N'-', N''), N' ', N''))
                               AND c.SourceKind = 'CROSS_REF'
                               AND c.CatalogCount = 1
                               AND NULLIF(LTRIM(RTRIM(c.CatalogNo)), N'') IS NOT NULL
                               AND c.QtyConversion = 'NONE'
                         )", cn) { CommandTimeout = 60 })
                {
                    cmd.Parameters.Add("@Site", SqlDbType.NVarChar, 30).Value = siteCode.Trim();
                    cmd.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customerNo.Trim();
                    cmd.Parameters.Add("@FactoryPartNo", SqlDbType.NVarChar, 100).Value = factoryPartNo.Trim();
                    new SqlDataAdapter(cmd).Fill(table);
                }

                var customerParts = table.AsEnumerable()
                    .Select(r => r["CustomerPartNo"]?.ToString()?.Trim() ?? string.Empty)
                    .Where(x => x.Length > 0)
                    .GroupBy(x => NormalizeCode(x), StringComparer.OrdinalIgnoreCase)
                    .Select(g => g.First())
                    .ToList();
                return customerParts.Count == 1 ? customerParts[0] : null;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceError("[DocQRRepository] FactoryPartNo-to-CustomerPartNo resolution failed closed: " + ex);
                return null;
            }
        }

        public bool KiemTraCustomerPartFccQuantity(string customerPartNo, int newFccQuantity, string docQrTable, string orderTable)
        {
            if (string.IsNullOrWhiteSpace(customerPartNo) || newFccQuantity <= 0)
                return false;

            try
            {
                string qrTableSql = QValidated(docQrTable);
                string orderTableSql = QValidated(orderTable);
                object raw = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    $@"WITH orderQty AS
                      (
                          SELECT SUM(ISNULL(SOLUONG, 0)) AS Qty
                          FROM {orderTableSql}
                          WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(MAHANG)), N'-', N''), N' ', N'')) =
                                UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
                      ),
                      alreadyQty AS
                      (
                          SELECT SUM(ISNULL(SLTEMFCC, 0)) AS Qty
                          FROM {qrTableSql}
                          WHERE NULLIF(LTRIM(RTRIM(LOTHVN)), N'') IS NOT NULL
                            AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(MAHANGHVN)), N'-', N''), N' ', N'')) =
                                UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
                      )
                      SELECT CASE WHEN ISNULL(o.Qty, 0) > 0
                                      AND ISNULL(a.Qty, 0) + @NewFccQuantity <= o.Qty
                                 THEN 1 ELSE 0 END
                      FROM orderQty AS o CROSS JOIN alreadyQty AS a",
                    new[]
                    {
                        new SqlParameter("@CustomerPartNo", SqlDbType.NVarChar, 100) { Value = customerPartNo.Trim() },
                        new SqlParameter("@NewFccQuantity", SqlDbType.Int) { Value = newFccQuantity }
                    });
                return raw != null && raw != DBNull.Value && Convert.ToInt32(raw) == 1;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceError("[DocQRRepository] CustomerPartNo cumulative FCC quantity check failed closed: " + ex);
                return false;
            }
        }

        public bool KiemTraCustomerPartQuantity(string customerPartNo, int newQuantity, string docQrTable, string orderTable)
        {
            if (string.IsNullOrWhiteSpace(customerPartNo) || newQuantity <= 0)
                return false;

            try
            {
                string qrTableSql = QValidated(docQrTable);
                string orderTableSql = QValidated(orderTable);
                object raw = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    $@"WITH orderQty AS
                      (
                          SELECT SUM(ISNULL(SOLUONG, 0)) AS Qty
                          FROM {orderTableSql}
                          WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(MAHANG)), N'-', N''), N' ', N'')) =
                                UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
                      ),
                      alreadyQty AS
                      (
                          SELECT SUM(ISNULL(SLTEMHVN, 0)) AS Qty
                          FROM {qrTableSql}
                          WHERE NULLIF(LTRIM(RTRIM(LOTHVN)), N'') IS NOT NULL
                            AND UPPER(REPLACE(REPLACE(LTRIM(RTRIM(MAHANGHVN)), N'-', N''), N' ', N'')) =
                                UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@CustomerPartNo)), N'-', N''), N' ', N''))
                      )
                      SELECT CASE WHEN ISNULL(o.Qty, 0) > 0
                                      AND ISNULL(a.Qty, 0) + @NewQuantity <= o.Qty
                                 THEN 1 ELSE 0 END
                      FROM orderQty AS o CROSS JOIN alreadyQty AS a",
                    new[]
                    {
                        new SqlParameter("@CustomerPartNo", SqlDbType.NVarChar, 100) { Value = customerPartNo.Trim() },
                        new SqlParameter("@NewQuantity", SqlDbType.Int) { Value = newQuantity }
                    });
                return raw != null && raw != DBNull.Value && Convert.ToInt32(raw) == 1;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceError("[DocQRRepository] CustomerPartNo quantity check failed closed: " + ex);
                return false;
            }
        }

        public bool KiemTraTemSoLuong(string maHvn, int slTemHvn, string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(SLTEMFCC,0) " +
                $"FROM {Q(docQrTable)} " +
                $"WHERE (LOTHVN IS NULL OR LOTHVN = '')");

            if (!int.TryParse(raw, out int slFcc)) return false;
            return slFcc == slTemHvn;
        }

        public int GetTongSlDaBan(string maHang, string docQrTable)
        {
            string raw = _sql.ExecuteReader(_sql.B7R2_FCCdb,
                $"SELECT ISNULL(SUM(SLTEMFCC),0) " +
                $"FROM {Q(docQrTable)} WHERE MAHANGFCC = '{Esc(maHang)}'");
            return int.TryParse(raw, out int v) ? v : 0;
        }

        public bool KiemTraCustomerPartOrderQuantity(string customerPartNo, string orderNo, int labelOrderQuantity, string orderTable)
        {
            if (string.IsNullOrWhiteSpace(customerPartNo) || string.IsNullOrWhiteSpace(orderNo) || labelOrderQuantity <= 0)
                return false;

            string noZero = orderNo.Trim().TrimStart('0');
            if (noZero.Length == 0) noZero = "0";

            try
            {
                string orderTableSql = QValidated(orderTable);
                object raw = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    $@"SELECT CASE WHEN ISNULL(SUM(ISNULL(SOLUONG, 0)), 0) = @LabelQty THEN 1 ELSE 0 END
                       FROM {orderTableSql}
                       WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(MAHANG)), N'-', N''), N' ', N'')) = @CustomerPartNo
                         AND SUBSTRING(LTRIM(RTRIM(PO_NO)), PATINDEX('%[^0]%', LTRIM(RTRIM(PO_NO)) + '.'), 100) = @NoZero",
                    new[]
                    {
                        new SqlParameter("@CustomerPartNo", SqlDbType.NVarChar, 100) { Value = NormalizeCode(customerPartNo) },
                        new SqlParameter("@NoZero", SqlDbType.NVarChar, 100) { Value = noZero },
                        new SqlParameter("@LabelQty", SqlDbType.Int) { Value = labelOrderQuantity }
                    });
                return raw != null && raw != DBNull.Value && Convert.ToInt32(raw) == 1;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceError("[DocQRRepository] CustomerPartNo/PO label quantity check failed closed: " + ex);
                return false;
            }
        }

        public bool KiemTraCustomerPartInOrder(string customerPartNo, string orderNo, string orderTable)
        {
            if (string.IsNullOrWhiteSpace(customerPartNo) || string.IsNullOrWhiteSpace(orderNo))
                return false;

            string noZero = orderNo.Trim().TrimStart('0');
            if (noZero.Length == 0) noZero = "0";

            try
            {
                string orderTableSql = QValidated(orderTable);
                object raw = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    $@"SELECT COUNT(*)
                       FROM {orderTableSql}
                       WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(MAHANG)), N'-', N''), N' ', N'')) = @CustomerPartNo
                         AND SUBSTRING(LTRIM(RTRIM(PO_NO)), PATINDEX('%[^0]%', LTRIM(RTRIM(PO_NO)) + '.'), 100) = @NoZero",
                    new[]
                    {
                        new SqlParameter("@CustomerPartNo", SqlDbType.NVarChar, 100) { Value = NormalizeCode(customerPartNo) },
                        new SqlParameter("@NoZero", SqlDbType.NVarChar, 100) { Value = noZero }
                    });
                return raw != null && raw != DBNull.Value && Convert.ToInt32(raw) > 0;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceError("[DocQRRepository] CustomerPartNo/PO membership check failed closed: " + ex);
                return false;
            }
        }

        public bool KiemTraOrderTrongPhieu(string order, string tmpTable)
        {
            if (string.IsNullOrWhiteSpace(order) || string.IsNullOrWhiteSpace(tmpTable)) return false;
            string raw = order.Trim();
            string noZero = raw.TrimStart('0');          // "01289" is stored as PO_NO = '1289'
            if (noZero.Length == 0) noZero = "0";

            // Order No on the Yamaha item card is the PO number of the phieu, i.e. column
            // PO_NO ("So PO" in the grid). CUA/TRUYEN hold the door/route (e.g. GA06) and
            // are NOT the order number. Compare without leading zeros on both sides so
            // '01290' (card) matches '1290' (PO_NO) and the other way round.
            object kq = _sql.ExecuteScalar(_sql.B7R2_FCCdb,
                $"SELECT COUNT(*) FROM {Q(tmpTable)} " +
                "WHERE SUBSTRING(LTRIM(RTRIM(PO_NO)), PATINDEX('%[^0]%', LTRIM(RTRIM(PO_NO)) + '.'), 100) = @noZero",
                new SqlParameter[] {
                    new SqlParameter("@noZero", noZero)
                });
            return int.TryParse(kq?.ToString(), out int v) && v > 0;
        }

        public bool KiemTraTrungTemTong(string lotFcc, string soPhieu, string docQrTable)
        {
            string matchCondition = LotCodeHelper.BuildLotMatchSql("LOTFCC", "@lot");

            object kq = _sql.ExecuteScalar(_sql.B7R2_FCCdb,
                $"SELECT COUNT(*) FROM {Q(docQrTable)} " +
                $"WHERE {matchCondition} AND SOPHIEU = @sophieu",
                new SqlParameter[] {
            new SqlParameter("@lot",     lotFcc),
            new SqlParameter("@sophieu", soPhieu)
                });
            return int.TryParse(kq?.ToString(), out int v) && v > 0;
        }

        public int GetSoLuongGiaoTheoMa(string factoryPartNo, string ifsTable)
        {
            string siteCode = PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode;
            string customerNo = _cfg.CustomerNo;
            if (string.IsNullOrWhiteSpace(factoryPartNo) ||
                string.IsNullOrWhiteSpace(siteCode) ||
                string.IsNullOrWhiteSpace(customerNo))
                return 0;

            try
            {
                string orderTableSql = QValidated(ifsTable);
                object raw = _sql.ExecuteScalar(
                    _sql.B7R2_FCCdb,
                    $@"SELECT ISNULL(SUM(ISNULL(o.SOLUONG, 0)), 0)
                       FROM {orderTableSql} AS o
                       WHERE EXISTS
                       (
                           SELECT 1
                           FROM MES.fn_FVN_StockPartCandidates(@Site, @CustomerNo, LTRIM(RTRIM(o.MAHANG))) AS c
                           WHERE UPPER(REPLACE(REPLACE(LTRIM(RTRIM(c.StockPartNo)), N'-', N''), N' ', N'')) =
                                 UPPER(REPLACE(REPLACE(LTRIM(RTRIM(@FactoryPartNo)), N'-', N''), N' ', N''))
                             AND c.SourceKind = 'CROSS_REF'
                               AND c.CatalogCount = 1
                               AND NULLIF(LTRIM(RTRIM(c.CatalogNo)), N'') IS NOT NULL
                               AND c.QtyConversion = 'NONE'
                       )",
                    new[]
                    {
                        new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = siteCode.Trim() },
                        new SqlParameter("@CustomerNo", SqlDbType.NVarChar, 30) { Value = customerNo.Trim() },
                        new SqlParameter("@FactoryPartNo", SqlDbType.NVarChar, 100) { Value = factoryPartNo.Trim() }
                    });
                return raw != null && raw != DBNull.Value && int.TryParse(raw.ToString(), out int quantity) ? quantity : 0;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceError("[DocQRRepository] FactoryPartNo order quantity lookup failed closed: " + ex);
                return 0;
            }
        }

        public void InsertFCC(DocQRCode item, string docQrTable,
            bool coGear = false)
        {
            string sql = coGear
                ? $"INSERT INTO {Q(docQrTable)} " +
                  $"(STT,LOTFCC,MAHANGFCC,MAFCC,SLTEMFCC,GIO,Gear,SOPHIEU) " +
                  $"VALUES ({item.STT},'{Esc(item.LotFCC)}','{Esc(item.MaHangFCC)}'," +
                  $"'{Esc(item.MaFCC)}',{item.SlTemFCC},'{Esc(item.Gio)}'," +
                  $"'{Esc(item.Gear)}','{Esc(item.SoPhieu)}')"
                : $"INSERT INTO {Q(docQrTable)} " +
                  $"(STT,LOTFCC,MAHANGFCC,MAFCC,SLTEMFCC,GIO,SOPHIEU) " +
                  $"VALUES ({item.STT},'{Esc(item.LotFCC)}','{Esc(item.MaHangFCC)}'," +
                  $"'{Esc(item.MaFCC)}',{item.SlTemFCC},'{Esc(item.Gio)}'," +
                  $"'{Esc(item.SoPhieu)}')";
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb, sql);
        }

        public void UpdateHVN(DocQRCode item, string docQrTable)
        {
            string sql =
                $"UPDATE {Q(docQrTable)} " +
                $"SET LOTHVN    = '{Esc(item.LotHVN)}', " +
                $"    MAHANGHVN = '{Esc(item.MaHangHVN)}', " +
                $"    SLTEMHVN  = {item.SlTemHVN}, " +
                $"    STATUS    = 1, " +
                $"    KETQUA    = '{Esc(item.KetQua)}' " +
                $"WHERE STT = {item.STT}";
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb, sql);
        }

        public void UpdateSlHvn(int stt, int slMoi, string docQrTable)
        {
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb,
                $"UPDATE {Q(docQrTable)} SET SLTEMHVN = {slMoi} WHERE STT = {stt}");
        }

        public void Delete(int stt, string docQrTable)
        {
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb,
                $"DELETE FROM {Q(docQrTable)} WHERE STT = {stt}");
        }

        public void DeleteAll(string docQrTable)
        {
            _sql.ExecuteNonQuery(_sql.B7R2_FCCdb,
                $"DELETE FROM {Q(docQrTable)}");
        }

        private static DocQRCode MapRow(DataRow r) => new DocQRCode
        {
            STT = r["STT"] == DBNull.Value ? 0 : Convert.ToInt32(r["STT"]),
            LotFCC = r["LOTFCC"] == DBNull.Value ? "" : r["LOTFCC"].ToString(),
            MaHangFCC = r["MAHANGFCC"] == DBNull.Value ? "" : r["MAHANGFCC"].ToString(),
            MaFCC = r["MAFCC"] == DBNull.Value ? "" : r["MAFCC"].ToString(),
            SlTemFCC = r["SLTEMFCC"] == DBNull.Value ? 0 : Convert.ToInt32(r["SLTEMFCC"]),
            LotHVN = r["LOTHVN"] == DBNull.Value ? "" : r["LOTHVN"].ToString(),
            MaHangHVN = r["MAHANGHVN"] == DBNull.Value ? "" : r["MAHANGHVN"].ToString(),
            SlTemHVN = r["SLTEMHVN"] == DBNull.Value ? 0 : Convert.ToInt32(r["SLTEMHVN"]),
            Gio = r["GIO"] == DBNull.Value ? "" : r["GIO"].ToString(),
            KetQua = r["KETQUA"] == DBNull.Value ? "" : r["KETQUA"].ToString()
        };

        private static string Esc(string s) => (s ?? "").Replace("'", "''");
    }
}