using PCTP.ClassSQL;
using PCTP.Common;
using PCTP.Modules.BaoCao.Application.Contracts.Queries;
using PCTP.Modules.BaoCao.Application.Contracts.Repositories;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;

namespace PCTP.Modules.BaoCao.Infrastructure.Repositories
{
    /// <summary>
    /// Read-only delivery trace adapter.
    ///
    /// Source of truth:
    ///   dbo.LUUPHIEUGIAOHANG
    ///   dbo.LUUDOCQRCODE
    ///
    /// STT is intentionally NOT used as the QR business join key.
    /// It is only used to reopen the exact delivery row represented by DeliveryKey.
    /// </summary>
    public sealed class DeliveryTraceRepository : SqlRepositoryBase, IDeliveryTraceRepository
    {
        private const string HondaVp = "HON DA - VIET NAM(NHA MAY VP)";
        private const string HondaHn = "HON DA - VIET NAM(NHA MAY HN)";
        private const string Yamaha = "YAMAHA - VIET NAM";

        private readonly ISiteContext _site;

        // Site của phiên làm việc: SqlRepositoryBase tự thêm @site cho mọi câu SQL có tham số @site (cùng cách StockHistoryRepository).
        protected override string AmbientSiteCode => _site.SiteCode;

        public DeliveryTraceRepository()
            : this(new SQLPROVIDER())
        {
        }

        public DeliveryTraceRepository(SQLPROVIDER sql, ISiteContext site = null)
            : base(
                new PhieuSqlExecutor(sql ?? throw new ArgumentNullException("sql")),
                new UnitOfWork(sql ?? throw new ArgumentNullException("sql")))
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        public Task<IReadOnlyList<string>> GetItemCodesAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();

            // Gợi ý mã hàng = MAHANG (mã khách / mã cũ) HỢP với PartNo (mã nhà máy thật của luồng xác nhận,
            // migration 119) - cùng tập cột mà bộ lọc AddPartFilter đang khớp. Trước đây chỉ lấy MAHANG nên
            // phiếu mới (MAHANG rỗng, chỉ có PartNo) không hiện trong danh sách.
            const string sql = @"
SELECT V.PartCode
FROM (
    SELECT LTRIM(RTRIM(P.MAHANG)) AS PartCode FROM dbo.FVN_LUUPHIEUGIAOHANG P WHERE P.SiteCode = @site
    UNION
    SELECT LTRIM(RTRIM(P.PartNo)) AS PartCode FROM dbo.FVN_LUUPHIEUGIAOHANG P WHERE P.SiteCode = @site
) V
WHERE NULLIF(V.PartCode, '') IS NOT NULL
ORDER BY V.PartCode";

            // Đọc Site trên UI thread (ném SiteNotSelectedException / UnauthorizedAccessException ngay nếu chưa chọn / hết quyền),
            // rồi truyền tường minh vào truy vấn nền. Truy vấn DISTINCT không được chặn UI thread (form từng bị treo lúc mở).
            string site = _site.SiteCode;
            var siteParam = new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = site };
            return Task.Run<IReadOnlyList<string>>(() => LoadStringList(sql, cancellationToken, siteParam), cancellationToken);
        }

        public Task<IReadOnlyList<string>> GetCustomersAsync(CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            string site = _site.SiteCode;
            return Task.Run<IReadOnlyList<string>>(() => LoadCustomers(site, cancellationToken), cancellationToken);
        }

        private List<string> LoadCustomers(string site, CancellationToken cancellationToken)
        {
            // Honda (hai nhà máy gộp một mục) và Yamaha luôn có; các khách hàng khác lấy từ NHAMAY có trên phiếu giao
            // để tra cứu theo khách không còn giới hạn ở hai khách này.
            var result = new List<string> { "HON DA - VIET NAM", Yamaha };
            try
            {
                const string sql = @"
SELECT DISTINCT LTRIM(RTRIM(P.NHAMAY)) AS NHAMAY
FROM dbo.FVN_LUUPHIEUGIAOHANG P
WHERE P.SiteCode = @site
  AND NULLIF(LTRIM(RTRIM(P.NHAMAY)), '') IS NOT NULL
ORDER BY LTRIM(RTRIM(P.NHAMAY))";
                foreach (string name in LoadStringList(sql, cancellationToken,
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = site }))
                {
                    if (string.Equals(name, HondaVp, StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(name, HondaHn, StringComparison.OrdinalIgnoreCase) ||
                        string.Equals(name, Yamaha, StringComparison.OrdinalIgnoreCase))
                        continue;
                    if (!result.Contains(name, StringComparer.OrdinalIgnoreCase)) result.Add(name);
                }
            }
            catch (OperationCanceledException) { throw; }
            // Lỗi Site (chưa chọn / hết quyền) phải báo cho người dùng, không được nuốt thành danh sách mặc định.
            catch (SiteNotSelectedException) { throw; }
            catch (UnauthorizedAccessException) { throw; }
            catch (Exception) { /* giữ danh sách mặc định nếu không đọc được NHAMAY */ }

            return result;
        }

        public Task<IReadOnlyList<DeliveryTraceRow>> SearchQrAsync(
            string qrCode,
            string customerLabelData,
            string partNo,
            string customerName,
            DateTime? from,
            DateTime? to,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var where = new List<string> { "1 = 1" };
            var parameters = new List<SqlParameter>();

            AddDateFilter(where, parameters, from, to);
            AddPartFilter(where, parameters, partNo);
            AddCustomerFilter(where, parameters, customerName);

            if (!string.IsNullOrWhiteSpace(qrCode))
            {
                where.Add("ISNULL(D.MAFCC, '') LIKE @QrCode");
                parameters.Add(new SqlParameter("@QrCode", "%" + qrCode.Trim() + "%"));
            }

            if (!string.IsNullOrWhiteSpace(customerLabelData))
            {
                where.Add(@"(
                    ISNULL(D.LOTHVN, '') LIKE @CustomerLabel
                    OR ISNULL(D.MAHANGHVN, '') LIKE @CustomerLabel
                    OR ISNULL(D.MAFCC, '') LIKE @CustomerLabel
                )");
                parameters.Add(new SqlParameter(
                    "@CustomerLabel",
                    "%" + customerLabelData.Trim() + "%"));
            }

            return Task.FromResult<IReadOnlyList<DeliveryTraceRow>>(
                MapRows(Load(where, parameters), cancellationToken));
        }

        public Task<IReadOnlyList<DeliveryTraceRow>> SearchLotAsync(
            string lotNo,
            string partNo,
            string customerName,
            DateTime? from,
            DateTime? to,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var where = new List<string> { "1 = 1" };
            var parameters = new List<SqlParameter>();

            AddDateFilter(where, parameters, from, to);
            AddPartFilter(where, parameters, partNo);
            List<string> requestedLots = ParseRequestedLots(lotNo);
            if (!string.IsNullOrWhiteSpace(lotNo))
            {
                var lotPredicates = new List<string>();
                // Mỗi LOT trong LOT ghép là một khóa riêng (20/13 ký tự đầu). KHÔNG LIKE cả chuỗi ghép,
                // vì LOT in đầy đủ (kèm counter+qty) hoặc thứ tự LOT khác sẽ không khớp.
                for (int i = 0; i < requestedLots.Count; i++)
                {
                    string orderParam = "@OrderLot" + i;
                    lotPredicates.Add("ISNULL(P.LOT, '') LIKE " + orderParam);
                    parameters.Add(new SqlParameter(orderParam, "%" + requestedLots[i] + "%"));
                }

                // QR LOTFCC stores one physical LOT per scan, not the complete
                // "LOT1-qty,LOT2-qty" allocation string. Search each component
                // separately so composite input still returns every matching QR row.
                for (int i = 0; i < requestedLots.Count; i++)
                {
                    string parameterName = "@LotPart" + i;
                    lotPredicates.Add("ISNULL(D.LOTFCC, '') LIKE " + parameterName);
                    parameters.Add(new SqlParameter(parameterName, "%" + requestedLots[i] + "%"));
                }

                where.Add("(" + string.Join(" OR ", lotPredicates) + ")");
            }
            AddCustomerFilter(where, parameters, customerName);

            DataTable table = Load(where, parameters);
            var result = new List<DeliveryTraceRow>(table.Rows.Count);

            foreach (DataRow row in table.Rows)
            {
                cancellationToken.ThrowIfCancellationRequested();
                DeliveryTraceRow mapped = Map(row);

                if (requestedLots.Count > 0 &&
                    !ContainsAnyLot(mapped.LotNoRaw, requestedLots) &&
                    !ContainsAnyLot(mapped.QrLotNo, requestedLots))
                {
                    continue;
                }

                result.Add(mapped);
            }

            return Task.FromResult<IReadOnlyList<DeliveryTraceRow>>(result);
        }

        public Task<IReadOnlyList<DeliveryTraceRow>> SearchCustomerAsync(
            string customerName,
            string partNo,
            DateTime? from,
            DateTime? to,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var where = new List<string> { "1 = 1" };
            var parameters = new List<SqlParameter>();

            AddDateFilter(where, parameters, from, to);
            AddPartFilter(where, parameters, partNo);
            AddCustomerFilter(where, parameters, customerName);

            return Task.FromResult<IReadOnlyList<DeliveryTraceRow>>(
                MapRows(Load(where, parameters), cancellationToken));
        }

        public Task<IReadOnlyList<DeliveryTraceRow>> FindByQrAsync(
            string qrCode,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(qrCode))
                return Task.FromResult<IReadOnlyList<DeliveryTraceRow>>(
                    new List<DeliveryTraceRow>());

            // This is an exact lookup used to resolve a scanned QR to its
            // delivery row. Do NOT use LIKE here: a QR is an identifier, not
            // a free-text search term, and partial matching can reopen/trace
            // the wrong delivery when codes share a prefix or suffix.
            var where = new List<string>
            {
                "ISNULL(LTRIM(RTRIM(D.MAFCC)), '') = @QrCode"
            };
            var parameters = new List<SqlParameter>
            {
                new SqlParameter("@QrCode", qrCode.Trim())
            };

            return Task.FromResult<IReadOnlyList<DeliveryTraceRow>>(
                MapRows(Load(where, parameters), cancellationToken));
        }

        public Task<IReadOnlyList<DeliveryTraceRow>> FindByDeliveryKeyAsync(
            string deliveryKey,
            CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();

            if (string.IsNullOrWhiteSpace(deliveryKey))
                return Task.FromResult<IReadOnlyList<DeliveryTraceRow>>(
                    new List<DeliveryTraceRow>());

            string[] parts = deliveryKey.Trim().Split('|');
            if (parts.Length != 5 || !int.TryParse(parts[4], out int stt))
            {
                return Task.FromResult<IReadOnlyList<DeliveryTraceRow>>(
                    new List<DeliveryTraceRow>());
            }

            var where = new List<string> { "P.STT = @DeliveryStt" };
            var parameters = new List<SqlParameter>
            {
                new SqlParameter("@DeliveryStt", stt)
            };

            if (!string.IsNullOrWhiteSpace(parts[0]))
            {
                where.Add("UPPER(LTRIM(RTRIM(P.NHAMAY))) = @DeliveryFactory");
                parameters.Add(new SqlParameter("@DeliveryFactory", parts[0]));
            }

            return Task.FromResult<IReadOnlyList<DeliveryTraceRow>>(
                MapRows(Load(where, parameters), cancellationToken));
        }

        private DataTable Load(
            List<string> where,
            List<SqlParameter> parameters)
        {
            const string sqlPrefix = @"
SELECT
    P.SiteCode,
    P.DeliveryRowId,
    P.PartNo AS FactoryPartNo,
    P.STT,
    P.CUA,
    P.TRUYEN,
    P.MAHANG,
    P.TENHANG,
    P.LOT,
    P.DV,
    P.SOLUONG,
    P.NGAYGIAO,
    P.GIOGIAO,
    P.STATUS,
    P.TTPHIEU,
    P.NHAMAY,
    P.GIOGIAOFCC,
    P.GearYMVN,
    P.HOP,
    P.STATUSDOC,
    P.Note,
    ISNULL(P.PO_NO, '') AS PO_NO,
    ISNULL(P.PO_ITEM, '') AS PO_ITEM,
    D.LOTFCC,
    D.MAHANGFCC,
    D.SLTEMFCC,
    D.LOTHVN,
    D.MAHANGHVN,
    D.SLTEMHVN,
    D.KETQUA,
    D.NGAYXUAT,
    D.GIOXUAT,
    D.GIOGIAO AS DOC_GIOGIAO,
    D.MAFCC,
    D.STT AS DOC_STT,
    D.STATUS AS DOC_STATUS
FROM dbo.FVN_LUUPHIEUGIAOHANG P
LEFT JOIN dbo.LUUDOCQRCODE D
    ON ISNULL(LTRIM(RTRIM(D.NHAMAY)), '') = ISNULL(LTRIM(RTRIM(P.NHAMAY)), '')
   AND ISNULL(LTRIM(RTRIM(D.MAHANGFCC)), '') = ISNULL(LTRIM(RTRIM(P.MAHANG)), '')
   AND CONVERT(date, D.NGAYXUAT) = CONVERT(date, P.NGAYGIAO)
   AND (
        (
            ISNULL(LTRIM(RTRIM(P.NHAMAY)), '') = 'YAMAHA - VIET NAM'
            AND COALESCE(
                NULLIF(
                    SUBSTRING(
                        LTRIM(RTRIM(D.GIOGIAO)),
                        PATINDEX('%[^0]%', LTRIM(RTRIM(D.GIOGIAO)) + 'x'),
                        50),
                    ''),
                '0') =
                COALESCE(
                    NULLIF(
                        SUBSTRING(
                            LTRIM(RTRIM(P.CUA)),
                            PATINDEX('%[^0]%', LTRIM(RTRIM(P.CUA)) + 'x'),
                            50),
                        ''),
                    '0')
        )
        OR
        (
            ISNULL(LTRIM(RTRIM(P.NHAMAY)), '') <> 'YAMAHA - VIET NAM'
            AND ISNULL(LTRIM(RTRIM(D.GIOXUAT)), '') =
                ISNULL(LTRIM(RTRIM(P.GIOGIAOFCC)), '')
        )
   )
WHERE ";

            // Chỉ lấy phiếu của Site đang làm việc (bảng có cột SiteCode); @site do SqlRepositoryBase tự thêm.
            string sql = sqlPrefix +
                         "P.SiteCode = @site AND " +
                         string.Join(" AND ", where) +
                         @"
ORDER BY P.NGAYGIAO DESC, P.STT DESC, D.STT DESC";

            return LoadData(sql, parameters.ToArray());
        }

        private List<string> LoadStringList(
            string sql,
            CancellationToken cancellationToken,
            params SqlParameter[] parameters)
        {
            DataTable table = LoadData(sql, parameters);
            var result = new List<string>(table.Rows.Count);

            foreach (DataRow row in table.Rows)
            {
                cancellationToken.ThrowIfCancellationRequested();
                if (row[0] == DBNull.Value)
                    continue;

                string value = Convert.ToString(row[0]).Trim();
                if (!string.IsNullOrWhiteSpace(value))
                    result.Add(value);
            }

            return result;
        }

        private static List<DeliveryTraceRow> MapRows(
            DataTable table,
            CancellationToken cancellationToken)
        {
            var result = new List<DeliveryTraceRow>(table.Rows.Count);
            foreach (DataRow row in table.Rows)
            {
                cancellationToken.ThrowIfCancellationRequested();
                result.Add(Map(row));
            }

            return result;
        }

        private static DeliveryTraceRow Map(DataRow row)
        {
            string nhaMay = DbValueHelper.GetString(row, "NHAMAY");
            DateTime? ngayGiao = DbValueHelper.GetNullableDateTime(row, "NGAYGIAO");
            string gioGiao = DbValueHelper.GetString(row, "GIOGIAO");
            string poNo = DbValueHelper.GetString(row, "PO_NO");
            int stt = DbValueHelper.GetInt(row, "STT");
            string orderLot = DbValueHelper.GetString(row, "LOT");

            return new DeliveryTraceRow
            {
                DeliveryKey = BuildDeliveryKey(nhaMay, ngayGiao, gioGiao, poNo, stt),
                SiteCode = row.Table.Columns.Contains("SiteCode") && row["SiteCode"] != DBNull.Value ? Convert.ToString(row["SiteCode"]).Trim() : null,
                FactoryPartNo = row.Table.Columns.Contains("FactoryPartNo") && row["FactoryPartNo"] != DBNull.Value ? Convert.ToString(row["FactoryPartNo"]).Trim() : null,
                DeliveryRowId = row.Table.Columns.Contains("DeliveryRowId") && row["DeliveryRowId"] != DBNull.Value ? Convert.ToInt64(row["DeliveryRowId"]) : (long?)null,
                DeliveryStt = stt,
                Door = DbValueHelper.GetString(row, "CUA"),
                Conveyor = DbValueHelper.GetString(row, "TRUYEN"),
                DocumentNo = poNo,
                DeliveryDate = ngayGiao,
                DeliveryTime = gioGiao,
                CustomerCode = GetCustomerCode(nhaMay),
                CustomerName = GetCustomerName(nhaMay),
                PartNo = DbValueHelper.GetString(row, "MAHANG"),
                PartName = DbValueHelper.GetString(row, "TENHANG"),
                QRCode = DbValueHelper.GetString(row, "MAFCC"),
                QrScanOrder = row["DOC_STT"] == DBNull.Value ? (int?)null : DbValueHelper.GetInt(row, "DOC_STT"),
                QrScanDate = DbValueHelper.GetNullableDateTime(row, "NGAYXUAT"),
                QrScanTime = DbValueHelper.GetString(row, "GIOXUAT"),
                QrLotNo = DbValueHelper.GetString(row, "LOTFCC"),
                QrStatus = DbValueHelper.GetString(row, "DOC_STATUS"),
                CustomerLabelData = DbValueHelper.GetString(row, "LOTHVN"),
                // LUUPHIEUGIAOHANG.LOT is the authoritative delivery allocation.
                // LOTFCC belongs to QR evidence and must never replace the composite order LOT.
                LotNoRaw = orderLot,
                Quantity = DbValueHelper.ToDecimal(row["SOLUONG"]),
                Unit = DbValueHelper.GetString(row, "DV"),
                Factory = nhaMay,
                Status = DbValueHelper.GetString(row, "STATUS")
            };
        }

        private static string GetCustomerCode(string nhaMay)
        {
            if (string.Equals(nhaMay, Yamaha, StringComparison.OrdinalIgnoreCase))
                return "100002";

            if (string.Equals(nhaMay, HondaVp, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(nhaMay, HondaHn, StringComparison.OrdinalIgnoreCase))
                return "100001";

            return null;
        }

        private static string GetCustomerName(string nhaMay)
        {
            if (string.Equals(nhaMay, Yamaha, StringComparison.OrdinalIgnoreCase))
                return Yamaha;

            if (string.Equals(nhaMay, HondaVp, StringComparison.OrdinalIgnoreCase) ||
                string.Equals(nhaMay, HondaHn, StringComparison.OrdinalIgnoreCase))
                return "HON DA - VIET NAM";

            return nhaMay;
        }

        private static void AddCustomerFilter(
            List<string> where,
            List<SqlParameter> parameters,
            string customerName)
        {
            if (string.IsNullOrWhiteSpace(customerName))
                return;

            string customer = customerName.Trim();

            if (string.Equals(customer, "100001", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(customer, "HON DA - VIET NAM", StringComparison.OrdinalIgnoreCase))
            {
                where.Add("P.NHAMAY IN (@HondaVp, @HondaHn)");
                parameters.Add(new SqlParameter("@HondaVp", HondaVp));
                parameters.Add(new SqlParameter("@HondaHn", HondaHn));
                return;
            }

            if (string.Equals(customer, "100002", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(customer, Yamaha, StringComparison.OrdinalIgnoreCase))
            {
                where.Add("P.NHAMAY = @Yamaha");
                parameters.Add(new SqlParameter("@Yamaha", Yamaha));
                return;
            }

            // Khách hàng khác Honda / Yamaha: khớp đúng tên nhà máy (NHAMAY) thay vì loại hết kết quả.
            where.Add("UPPER(LTRIM(RTRIM(P.NHAMAY))) = @CustomerNhaMay");
            parameters.Add(new SqlParameter("@CustomerNhaMay", SqlDbType.NVarChar, 200) { Value = customer.ToUpperInvariant() });
        }

        private static void AddDateFilter(
            List<string> where,
            List<SqlParameter> parameters,
            DateTime? from,
            DateTime? to)
        {
            if (from.HasValue)
            {
                where.Add("P.NGAYGIAO >= @FromDate");
                parameters.Add(new SqlParameter("@FromDate", from.Value.Date));
            }

            if (to.HasValue)
            {
                where.Add("P.NGAYGIAO < @ToDateExclusive");
                parameters.Add(new SqlParameter("@ToDateExclusive", to.Value.Date.AddDays(1)));
            }
        }

        /// <summary>Mã hàng khớp MAHANG (mã khách / mã cũ) HOẶC PartNo (mã nhà máy thật, luồng xác nhận từ migration 119).</summary>
        private static void AddPartFilter(List<string> where, List<SqlParameter> parameters, string partNo)
        {
            if (string.IsNullOrWhiteSpace(partNo))
                return;

            where.Add("(ISNULL(P.MAHANG, '') LIKE @PartNo OR ISNULL(P.PartNo, '') LIKE @PartNo)");
            parameters.Add(new SqlParameter("@PartNo", "%" + partNo.Trim() + "%"));
        }

        private static void AddLikeFilter(
            List<string> where,
            List<SqlParameter> parameters,
            string column,
            string value,
            string parameterName)
        {
            if (string.IsNullOrWhiteSpace(value))
                return;

            where.Add("ISNULL(" + column + ", '') LIKE " + parameterName);
            parameters.Add(new SqlParameter(parameterName, "%" + value.Trim() + "%"));
        }

        /// <summary>
        /// Chuẩn hoá chuỗi nhập (1 LOT, LOT in đầy đủ, hoặc LOT ghép "LOT1-1,LOT2-2") thành danh sách
        /// khóa LOT (20 ký tự đầu hoặc 13 ký tự đầu) để tra cứu từng LOT riêng.
        /// </summary>
        private static List<string> ParseRequestedLots(string rawLot)
        {
            var keys = new List<string>();
            if (string.IsNullOrWhiteSpace(rawLot))
                return keys;

            foreach (LotAllocation part in LotCodeHelper.ParseCompositeLotTolerant(rawLot, null))
            {
                string key = LotCodeHelper.GetSearchKey(part.LotNo);
                if (key.Length > 0 && !keys.Contains(key, StringComparer.OrdinalIgnoreCase))
                    keys.Add(key);
            }
            return keys;
        }

        private static bool ContainsAnyLot(string rawValue, IList<string> requestedLots)
        {
            if (string.IsNullOrWhiteSpace(rawValue) || requestedLots == null || requestedLots.Count == 0)
                return false;

            foreach (string requested in requestedLots)
            {
                if (ContainsLot(rawValue, requested) || ContainsText(rawValue, requested))
                    return true;
            }
            return false;
        }

        private static bool ContainsText(string source, string value)
        {
            return !string.IsNullOrWhiteSpace(source) &&
                   !string.IsNullOrWhiteSpace(value) &&
                   source.IndexOf(value.Trim(), StringComparison.OrdinalIgnoreCase) >= 0;
        }

        private static bool ContainsLot(string rawLot, string requestedLot)
        {
            if (string.IsNullOrWhiteSpace(rawLot) || string.IsNullOrWhiteSpace(requestedLot))
                return false;

            // Duyệt từng LOT của LOT ghép; một token lỗi không làm mất các LOT còn lại.
            foreach (LotAllocation part in LotCodeHelper.ParseCompositeLotTolerant(rawLot, null))
            {
                if (LotCodeHelper.AreLotKeysEquivalent(part.LotNo, requestedLot.Trim()))
                    return true;
            }
            return false;
        }

        private static string BuildDeliveryKey(
            string nhaMay,
            DateTime? ngayGiao,
            string gioGiao,
            string poNo,
            int stt)
        {
            return string.Join(
                "|",
                nhaMay ?? string.Empty,
                ngayGiao.HasValue ? ngayGiao.Value.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture) : string.Empty,
                gioGiao ?? string.Empty,
                poNo ?? string.Empty,
                stt.ToString());
        }
    }
}
