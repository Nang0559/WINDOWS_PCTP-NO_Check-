
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.NhapKho.Interfaces;
using PCTP.Shared.Common;
using PCTP.Shared.Models;

using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;

// C# 7.3 legacy repository uses null to signal that a LOT was not found.
#pragma warning disable CS8600, CS8603

namespace PCTP.Modules.NhapKho.Repository
{
    public sealed class StockTpRepository : SqlRepositoryBase, IStockTpRepository
    {
        // Đọc qua dbo.vFVN_STOCKTP (SLCONLAI = tồn MES ledger, NAME/MODEL từ IFS); ghi vào dbo.FVN_STOCKTP.
        // Fixture tích hợp có thể dùng #STOCKTP (phải có cột SiteCode) cho cả đọc lẫn ghi.
        // Whitelist định danh vì tham số SQL không bind được tên bảng.
        private readonly string _tableName;      // nguồn đọc
        private readonly string _writeTable;     // đích ghi
        private readonly ISiteContext _site;

        public StockTpRepository(PhieuSqlExecutor db, IUnitOfWork uow, string tableName = "STOCKTP", ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
            if (string.Equals(tableName, "STOCKTP", StringComparison.OrdinalIgnoreCase)
                || string.Equals(tableName, "FVN_STOCKTP", StringComparison.OrdinalIgnoreCase))
            {
                _tableName = "dbo.vFVN_STOCKTP";
                _writeTable = "dbo.FVN_STOCKTP";
            }
            else if (string.Equals(tableName, "#STOCKTP", StringComparison.OrdinalIgnoreCase))
            {
                _tableName = "#STOCKTP";
                _writeTable = "#STOCKTP";
            }
            else
                throw new ArgumentException("Table name must be STOCKTP, FVN_STOCKTP or #STOCKTP.", nameof(tableName));
        }

        private SqlParameter SiteParam()
        {
            return new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode };
        }

        public bool ExistsStockTp(string lot)
        {
            if (string.IsNullOrWhiteSpace(lot))
                return false;

            string sql = $@"
        SELECT COUNT(1)
        FROM {_tableName}
        WHERE SiteCode = @site AND LOT = @lot;";

            object result = ExecuteScalar(sql, SiteParam(), new SqlParameter("@lot", lot));
            int count = ToInt(result);
            if (count > 1)
                throw new InvalidOperationException($"STOCKTP vi phạm khóa nghiệp vụ: LOT '{lot}' có {count} dòng.");
            return count == 1;
        }

        public StockItem GetByLot(string lot)
        {
            if (string.IsNullOrWhiteSpace(lot))
                return null;

            string sql = $@"
        SELECT LOT, PART, NAME, MODEL, SLNHAP, SLCONLAI, SLXUAT,
               SATUS, CASX, NGAYSX, NGAYNHAP
        FROM {_tableName}
        WHERE SiteCode = @site AND LOT = @lot;";

            DataTable dt = LoadData(sql, SiteParam(), new SqlParameter("@lot", lot));
            if (dt == null || dt.Rows.Count == 0)
                return null;
            if (dt.Rows.Count != 1)
                throw new InvalidOperationException($"STOCKTP vi phạm khóa nghiệp vụ: LOT '{lot}' có {dt.Rows.Count} dòng; mỗi LOT chỉ được có một dòng.");

            return MapStockItem(dt.Rows[0]);
        }

        public int GetSlConLai(string lot)
        {
            if (string.IsNullOrWhiteSpace(lot))
                return 0;

            string sql = $@"
        SELECT ISNULL(SLCONLAI, 0)
        FROM {_tableName}
        WHERE SiteCode = @site AND LOT = @lot;";

            DataTable dt = LoadData(sql, SiteParam(), new SqlParameter("@lot", lot));
            if (dt == null || dt.Rows.Count == 0) return 0;
            if (dt.Rows.Count != 1)
                throw new InvalidOperationException($"STOCKTP vi phạm khóa nghiệp vụ: LOT '{lot}' có {dt.Rows.Count} dòng.");
            return ToInt(dt.Rows[0][0]);
        }

        public int GetSlDaNhap(string lot)
        {
            if (string.IsNullOrWhiteSpace(lot))
                return 0;

            string sql = $@"
        SELECT ISNULL(SLNHAP, 0)
        FROM {_tableName}
        WHERE SiteCode = @site AND LOT = @lot;";

            DataTable dt = LoadData(sql, SiteParam(), new SqlParameter("@lot", lot));
            if (dt == null || dt.Rows.Count == 0) return 0;
            if (dt.Rows.Count != 1)
                throw new InvalidOperationException($"STOCKTP vi phạm khóa nghiệp vụ: LOT '{lot}' có {dt.Rows.Count} dòng.");
            return ToInt(dt.Rows[0][0]);
        }

        public void InsertStockTp(NhapKhoItem item, int status)
        {
            if (item == null)
                throw new ArgumentNullException(nameof(item));
            if (string.IsNullOrWhiteSpace(item.Lot))
                throw new ArgumentException("LOT không được để trống.", nameof(item));
            if (item.SlNhap <= 0)
                throw new ArgumentOutOfRangeException(nameof(item.SlNhap), "Số lượng nhập phải lớn hơn 0.");

            if (ExistsStockTp(item.Lot))
                throw new InvalidOperationException($"LOT '{item.Lot}' đã tồn tại trong STOCKTP; không được tạo dòng thứ hai.");

            if (string.IsNullOrWhiteSpace(item.Part))
                throw new ArgumentException("PartNo không được để trống.", nameof(item));
            if (!item.MaterialLotId.HasValue || item.MaterialLotId.Value <= 0)
                throw new ArgumentException("MaterialLotId (MES.FVN_MaterialLot) là bắt buộc để ghi FVN_STOCKTP.", nameof(item));

            // NAME/MODEL do IFS/PartOperationalProfile cung cấp qua vFVN_STOCKTP; SLCONLAI là projection legacy
            // và KHÔNG được tăng tại đây: tồn chỉ đổi khi ghi MES ledger (usp_FVN_PCTP_PostStockMovement).
            string sql = $@"
        INSERT INTO {_writeTable}
        (SiteCode, LOT, PART, CASX, NGAYSX, SLSX, NGAYNHAP, SLNHAP, NGAYXUAT, SLXUAT, SLCONLAI, SATUS, MaterialLotId)
        VALUES
        (@site, @lot, @part, @casx, @ngaysx, @slsx, GETDATE(), @slnhap, GETDATE(), 0, 0, @status, @materialLotId);";

            ExecuteNonQuery(sql,
                SiteParam(),
                new SqlParameter("@lot", item.Lot),
                new SqlParameter("@part", item.Part.Trim()),
                new SqlParameter("@casx", item.CaSX),
                new SqlParameter("@ngaysx", (object)item.NgaySX ?? DBNull.Value),
                new SqlParameter("@slsx", item.SlSanXuat),
                new SqlParameter("@slnhap", item.SlNhap),
                new SqlParameter("@status", status),
                new SqlParameter("@materialLotId", SqlDbType.BigInt) { Value = item.MaterialLotId.Value });
        }

        public void UpdateStockTp(string lot, int slSeNhap, int status)
        {
            if (string.IsNullOrWhiteSpace(lot))
                throw new ArgumentException("LOT không được để trống.", nameof(lot));
            if (slSeNhap <= 0)
                throw new ArgumentOutOfRangeException(nameof(slSeNhap), "Số lượng nhập phải lớn hơn 0.");

            string sql = $@"
        UPDATE {_writeTable}
        SET SLNHAP = ISNULL(SLNHAP, 0) + @sl,
            NGAYNHAP = GETDATE(),
            SATUS = @status
        WHERE SiteCode = @site AND LOT = @lot;";

            int affected = ExecuteNonQuery(sql,
                SiteParam(),
                new SqlParameter("@sl", slSeNhap),
                new SqlParameter("@status", status),
                new SqlParameter("@lot", lot));

            if (affected != 1)
                throw new InvalidOperationException($"STOCKTP yêu cầu đúng một dòng cho LOT '{lot}', nhưng UPDATE tác động {affected} dòng. Transaction phải rollback.");
        }

        public List<(string Lot, int SlConLai)> GetDanhSachLotConTon()
        {
            string sql = $@"
        SELECT LOT, ISNULL(SLCONLAI, 0) AS SLCONLAI
        FROM {_tableName}
        WHERE SiteCode = @site AND ISNULL(SLCONLAI, 0) > 0
        ORDER BY LOT;";

            DataTable dt = LoadData(sql, SiteParam());
            var result = new List<(string Lot, int SlConLai)>();
            if (dt == null) return result;

            foreach (DataRow row in dt.Rows)
            {
                if (row["LOT"] == DBNull.Value) continue;
                string lot = row["LOT"].ToString() ?? string.Empty;
                if (string.IsNullOrWhiteSpace(lot)) continue;
                if (result.Any(x => string.Equals(x.Lot, lot, StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidOperationException($"STOCKTP vi phạm khóa nghiệp vụ: LOT '{lot}' xuất hiện nhiều dòng trong danh sách tồn.");
                result.Add((lot, ToInt(row["SLCONLAI"])));
            }
            return result;
        }

        public Dictionary<string, int> GetSlConLaiBatch(IEnumerable<string> lots)
        {
            var result = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            if (lots == null) return result;

            var lotList = lots.Where(x => !string.IsNullOrWhiteSpace(x))
                               .Select(x => x.Trim())
                               .Distinct(StringComparer.OrdinalIgnoreCase)
                               .ToList();
            if (lotList.Count == 0) return result;

            var parameters = new List<SqlParameter>();
            var placeholders = new List<string>();
            for (int i = 0; i < lotList.Count; i++)
            {
                string name = "@lot" + i;
                placeholders.Add(name);
                parameters.Add(new SqlParameter(name, lotList[i]));
            }

            string sql = $@"
        SELECT LOT, ISNULL(SLCONLAI, 0) AS SLCONLAI
        FROM {_tableName}
        WHERE SiteCode = @site AND LOT IN ({string.Join(", ", placeholders)});";

            parameters.Add(SiteParam());
            DataTable dt = LoadData(sql, parameters.ToArray());
            if (dt == null) return result;

            foreach (DataRow row in dt.Rows)
            {
                if (row["LOT"] == DBNull.Value) continue;
                string lot = row["LOT"].ToString() ?? string.Empty;
                if (string.IsNullOrWhiteSpace(lot)) continue;
                if (result.ContainsKey(lot))
                    throw new InvalidOperationException($"STOCKTP vi phạm khóa nghiệp vụ: LOT '{lot}' xuất hiện nhiều dòng.");
                result.Add(lot, ToInt(row["SLCONLAI"]));
            }
            return result;
        }

        private static StockItem MapStockItem(DataRow row) => new StockItem
        {
            Lot = GetString(row, "LOT"),
            Part = GetString(row, "PART"),
            Name = GetString(row, "NAME"),
            Model = GetString(row, "MODEL"),
            SlNhap = GetNullableInt(row, "SLNHAP"),
            SlConLai = GetNullableInt(row, "SLCONLAI"),
            SlXuat = GetNullableInt(row, "SLXUAT"),
            Satus = GetNullableShort(row, "SATUS"),
            CaSX = GetNullableShort(row, "CASX"),
            NgaySX = GetNullableDateTime(row, "NGAYSX"),
            NgayNhap = GetNullableDateTime(row, "NGAYNHAP")
        };

        private static int ToInt(object value)
        {
            if (value == null || value == DBNull.Value) return 0;
            if (value is int i) return i;
            if (value is decimal dec) return Convert.ToInt32(dec);
            if (value is double dbl) return Convert.ToInt32(dbl);
            if (value is float fl) return Convert.ToInt32(fl);
            if (int.TryParse(value.ToString(), out int result)) return result;
            if (decimal.TryParse(value.ToString(), System.Globalization.NumberStyles.Any,
                    System.Globalization.CultureInfo.InvariantCulture, out decimal d))
                return Convert.ToInt32(d);
            return 0;
        }

        private static string GetString(DataRow row, string column) =>
            !row.Table.Columns.Contains(column) || row[column] == DBNull.Value ? string.Empty : row[column]?.ToString() ?? string.Empty;

        private static int? GetNullableInt(DataRow row, string column) =>
            !row.Table.Columns.Contains(column) || row[column] == DBNull.Value ? (int?)null : ToInt(row[column]);

        private static short? GetNullableShort(DataRow row, string column)
        {
            if (!row.Table.Columns.Contains(column) || row[column] == DBNull.Value) return null;
            try { return Convert.ToInt16(row[column]); } catch { return null; }
        }

        private static DateTime? GetNullableDateTime(DataRow row, string column)
        {
            if (!row.Table.Columns.Contains(column) || row[column] == DBNull.Value) return null;
            if (row[column] is DateTime dt) return dt;
            return DateTime.TryParse(row[column].ToString(), out DateTime result) ? result : (DateTime?)null;
        }

        /// <summary>
        /// Danh sách ItemCode dùng cho lookup điều chỉnh LOT.
        /// Không lọc SLCONLAI để vẫn chọn được mã hàng có LOT hiện đang bằng 0.
        /// </summary>
        /// <summary>
        /// Toàn bộ LOT trong STOCKTP phục vụ tra cứu điều chỉnh, kể cả LOT có SLCONLAI = 0.
        /// </summary>
        public DataTable GetAllLotsForAdjustment()
        {
            string sql = $@"
SELECT LOT, PART, NAME, ISNULL(SLCONLAI,0) AS SLCONLAI,
       ISNULL(SLNHAP,0) AS SLNHAP, ISNULL(SLXUAT,0) AS SLXUAT,
       NGAYNHAP, SATUS
FROM {_tableName}
WHERE SiteCode = @site AND NULLIF(LTRIM(RTRIM(LOT)), '') IS NOT NULL
ORDER BY NGAYNHAP DESC, LOT;";
            DataTable result = LoadData(sql, SiteParam());
            EnsureUniqueLotRows(result, "GetAllLotsForAdjustment");
            return result;
        }

        public DataTable GetItemLookup()
        {
            string sql = $@"
SELECT LTRIM(RTRIM(PART)) AS PART, MAX(LTRIM(RTRIM(NAME))) AS NAME
FROM {_tableName}
WHERE SiteCode = @site AND NULLIF(LTRIM(RTRIM(PART)), '') IS NOT NULL
GROUP BY LTRIM(RTRIM(PART))
ORDER BY LTRIM(RTRIM(PART));";
            return LoadData(sql, SiteParam());
        }

        public DataTable GetTonKhoHienTai()
        {
            string sql = $@"
SELECT LOT, PART, NAME, CASX, NGAYSX, SLSX, NGAYNHAP, SLNHAP,
       NGAYXUAT, SLXUAT, SLCONLAI, SATUS AS Satus
FROM {_tableName}
WHERE SiteCode = @site AND ISNULL(SLCONLAI,0) > 0
ORDER BY NGAYNHAP DESC;";
            DataTable result = LoadData(sql, SiteParam());
            EnsureUniqueLotRows(result, "GetTonKhoHienTai");
            return result;
        }

        /// <summary>
        /// Cổng tìm kiếm thống nhất cho UI: nhận QR, LOT hoặc mã hàng.
        /// QR/LOT chuẩn được chuyển về luồng tra cứu LOT hiện có; chuỗi ngắn
        /// được tìm theo tiền tố PART và LOT để phục vụ lọc danh sách khi nhập.
        /// Chỉ đọc STOCKTP, tuyệt đối không cập nhật tồn kho.
        /// </summary>
        public DataTable SearchStock(string input)
        {
            if (string.IsNullOrWhiteSpace(input))
                return new DataTable();

            string value = input.Trim();

            if (value.IndexOf(':') >= 0)
            {
                try
                {
                    PCTP.Shared.Helpers.QRCodeParser.ParseQRCode(value);
                    return GetTonKhoTheoLot(new List<string> { value });
                }
                catch (FormatException)
                {
                    // Không phải QR hợp lệ; tiếp tục phân loại LOT/mã hàng.
                }
            }

            PCTP.Common.LotKeyKind kind = PCTP.Common.LotCodeHelper.ClassifyLotKey(value);
            if (kind == PCTP.Common.LotKeyKind.Full20 ||
                kind == PCTP.Common.LotKeyKind.Legacy13)
                return GetTonKhoTheoLot(new List<string> { value });

            string prefix = EscapeLike(value) + "%";
            string sql = $@"
SELECT LOT, PART, NAME, CASX, NGAYSX, SLSX, NGAYNHAP, SLNHAP,
       NGAYXUAT, SLXUAT, SLCONLAI, SATUS AS Satus
FROM {_tableName}
WHERE SiteCode = @site AND (PART LIKE @prefix OR LOT LIKE @prefix)
ORDER BY NGAYNHAP DESC;";
            DataTable result = LoadData(sql, SiteParam(), new SqlParameter("@prefix", prefix));
            EnsureUniqueLotRows(result, "SearchStock");
            return result;
        }

        public DataTable GetTonKhoTheoLot(List<string> lots)
        {
            if (lots == null || lots.Count == 0) return new DataTable();

            // Hai chuẩn LOT cùng tồn tại (xem LotCodeHelper.AreLotKeysEquivalent):
            //  - Chuẩn mới 20 ký tự: khớp CHÍNH XÁC khóa 20 ký tự; dòng STOCKTP cũ ngắn hơn 20 ký tự
            //    được khớp theo 13 ký tự đầu.
            //  - Chuẩn cũ 13 ký tự (mã gốc): khớp theo tiền tố 13 ký tự, có thể trả về NHIỀU LOT vật lý
            //    (người gọi phải chọn đúng một LOT trước khi ghi).
            var parameters = new List<SqlParameter>();
            var conditions = new List<string>();
            for (int i = 0; i < lots.Count; i++)
            {
                string searchText = (lots[i] ?? string.Empty).Trim();
                if (searchText.Length == 0) continue;

                // QR chỉ được nhận diện khi parse đúng cấu trúc 4/6 phần.
                // Chuỗi có dấu ':' nhưng không phải QR hợp lệ không được làm hỏng
                // thao tác tìm kiếm; khi đó vẫn được xử lý như đầu vào thông thường.
                string lot = searchText;
                string itemCodeFromQr = null;
                if (searchText.IndexOf(':') >= 0)
                {
                    try
                    {
                        var qr = PCTP.Shared.Helpers.QRCodeParser.ParseQRCode(searchText);
                        lot = qr.LotNo;
                        itemCodeFromQr = qr.ItemCode;
                    }
                    catch (FormatException)
                    {
                        // Không phải QR hợp lệ: giữ nguyên searchText để tìm chính xác.
                    }
                }

                // Chuẩn hóa theo Layout LOT đã publish (có thể dài hơn 20); chỉ V1 mới là 20.
                if (PCTP.Common.LotCodeHelper.ClassifyLotKey(lot) == PCTP.Common.LotKeyKind.Full20)
                    lot = PCTP.Common.LotCodeHelper.GetFullKey(lot);

                string exact = "@lot" + i;
                string like = "@lotLike" + i;
                string item = "@item" + i;

                switch (PCTP.Common.LotCodeHelper.ClassifyLotKey(lot))
                {
                    case PCTP.Common.LotKeyKind.Full20:
                    {
                        string canonicalLot = PCTP.Common.LotCodeHelper.GetFullKey(lot);
                        int canonicalLength = canonicalLot.Length;
                        string legacyKey = PCTP.Common.LotNoLayoutAmbient.GetGenealogyKey(canonicalLot);
                        parameters.Add(new SqlParameter(exact, canonicalLot));
                        parameters.Add(new SqlParameter(like, EscapeLike(legacyKey) + "%"));
                        conditions.Add($"((LEN(LTRIM(RTRIM(LOT))) >= {canonicalLength} AND LEFT(LTRIM(RTRIM(LOT)), {canonicalLength}) = {exact}) OR (LEN(LTRIM(RTRIM(LOT))) < {canonicalLength} AND LTRIM(RTRIM(LOT)) LIKE {like}))");
                        break;
                    }

                    case PCTP.Common.LotKeyKind.Legacy13:
                        parameters.Add(new SqlParameter(like, EscapeLike(PCTP.Common.LotCodeHelper.GetLegacyKey(lot)) + "%"));
                        conditions.Add($"LOT LIKE {like}");
                        break;

                    default:
                        parameters.Add(new SqlParameter(exact, lot));
                        conditions.Add($"LOT = {exact}");
                        break;
                }

                // QR phải khớp đồng thời LOT và mã hàng; không trả về mọi LOT khác cùng PART.
                if (!string.IsNullOrWhiteSpace(itemCodeFromQr))
                {
                    string normalizedItem = itemCodeFromQr.Replace("-", string.Empty).Replace(" ", string.Empty);
                    parameters.Add(new SqlParameter(item, normalizedItem));
                    conditions[conditions.Count - 1] =
                        $"({conditions[conditions.Count - 1]} AND REPLACE(REPLACE(LTRIM(RTRIM(PART)), '-', ''), ' ', '') = {item})";
                }
                else
                {
                    parameters.Add(new SqlParameter(item, searchText));
                    conditions[conditions.Count - 1] = $"({conditions[conditions.Count - 1]} OR PART = {item})";
                }
            }

            if (conditions.Count == 0) return new DataTable();

            string sql = $@"
            SELECT LOT, PART, NAME, CASX, NGAYSX, SLSX, NGAYNHAP, SLNHAP,
                   NGAYXUAT, SLXUAT, SLCONLAI, SATUS AS Satus
            FROM {_tableName}
            WHERE SiteCode = @site AND ({string.Join(" OR ", conditions)})
            ORDER BY NGAYNHAP DESC;";
            parameters.Add(SiteParam());
            DataTable result = LoadData(sql, parameters.ToArray());
            EnsureUniqueLotRows(result, "GetTonKhoTheoLot");
            return result;
        }

        private static string EscapeLike(string value)
        {
            return (value ?? string.Empty)
                .Replace("[", "[[]")
                .Replace("%", "[%]")
                .Replace("_", "[_]");
        }

        private static void EnsureUniqueLotRows(DataTable table, string operation)
        {
            if (table == null || !table.Columns.Contains("LOT")) return;
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow row in table.Rows)
            {
                if (row["LOT"] == DBNull.Value) continue;
                string lot = Convert.ToString(row["LOT"])?.Trim() ?? string.Empty;
                if (string.IsNullOrWhiteSpace(lot)) continue;
                if (!seen.Add(lot))
                    throw new InvalidOperationException($"STOCKTP vi phạm khóa LOT duy nhất tại {operation}: LOT '{lot}' xuất hiện nhiều dòng.");
            }
        }
    }
}
