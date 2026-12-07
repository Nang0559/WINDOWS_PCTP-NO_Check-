using PCTP.ClassSQL;
using PCTP.Common;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Threading;
using System.Threading.Tasks;

namespace PCTP.Modules.BaoCao.Infrastructure.Repositories
{
    /// <summary>
    /// Một lần nhập thành phẩm ghi trên dbo.STOCKTP (NGAYNHAP/SLNHAP = lần 0, NGAYNHAP1..5/SLNHAP1..5 = lần 1..5).
    /// Chỉ là bằng chứng ngày/số lượng nhập; không có vị trí, QR hay người thao tác.
    /// </summary>
    public sealed class ProductionReceiptStep
    {
        public int Sequence { get; set; }
        public DateTime? Date { get; set; }
        public decimal? Qty { get; set; }
    }

    /// <summary>Thông tin sản xuất của một LOT thành phẩm (đọc từ dbo.STOCKTP, chỉ các cột sản xuất).</summary>
    public sealed class ProductionLotTraceRow
    {
        public string Lot { get; set; }
        public string PartNo { get; set; }
        public string PartName { get; set; }
        public string Model { get; set; }
        public int? Shift { get; set; }
        public DateTime? ProductionDate { get; set; }
        public decimal? ProducedQty { get; set; }
        public DateTime? ReceivedDate { get; set; }
        public decimal? ReceivedQty { get; set; }
        public string LineCode { get; set; }
        public string DeptCode { get; set; }
        /// <summary>
        /// Các lần nhập có ngày trên STOCKTP (lần 0 = NGAYNHAP/SLNHAP, lần 1..5 = NGAYNHAP1..5). Dùng làm bằng chứng
        /// nhập kho thay thế khi LOT không có dòng nhập trong StockHistory (dữ liệu cũ).
        /// </summary>
        public List<ProductionReceiptStep> Receipts { get; set; } = new List<ProductionReceiptStep>();
    }

    public interface IProductionLotTraceQuery
    {
        /// <summary>Tìm bản ghi sản xuất theo LOT (khớp khóa 13/20 ký tự như LotCodeHelper) và mã hàng.</summary>
        Task<IReadOnlyList<ProductionLotTraceRow>> FindByLotAsync(
            string lotNo, string partNo, CancellationToken cancellationToken);
    }

    /// <summary>
    /// Read-only. Chỉ lấy dữ kiện sản xuất (ngày/ca/SL sản xuất, ngày/SL nhập TP, line, bộ phận).
    /// Không đọc SLCONLAI/SLCONLAITMP: tồn hiện tại không phải bằng chứng lịch sử.
    /// </summary>
    public sealed class ProductionLotTraceRepository : SqlRepositoryBase, IProductionLotTraceQuery
    {
        public ProductionLotTraceRepository() : this(new SQLPROVIDER()) { }

        public ProductionLotTraceRepository(SQLPROVIDER sql)
            : base(
                new PhieuSqlExecutor(sql ?? throw new ArgumentNullException("sql")),
                new UnitOfWork(sql ?? throw new ArgumentNullException("sql")))
        {
        }

        public Task<IReadOnlyList<ProductionLotTraceRow>> FindByLotAsync(
            string lotNo, string partNo, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();

            var result = new List<ProductionLotTraceRow>();
            if (string.IsNullOrWhiteSpace(lotNo))
                return Task.FromResult<IReadOnlyList<ProductionLotTraceRow>>(result);

            string lot = lotNo.Trim();
            object partValue = string.IsNullOrWhiteSpace(partNo) ? (object)DBNull.Value : partNo.Trim();

            // Cột nhập lần 1..5 chỉ để dựng bằng chứng nhập kho cho dữ liệu cũ. Nếu bảng thực tế không có các cột này
            // (schema khác) thì quay về danh sách cột gốc để timeline sản xuất vẫn chạy như trước.
            DataTable table;
            try
            {
                table = LoadData(BuildSql(true), BuildParameters(lot, partValue));
            }
            catch (SqlException)
            {
                table = LoadData(BuildSql(false), BuildParameters(lot, partValue));
            }

            foreach (DataRow row in table.Rows)
            {
                cancellationToken.ThrowIfCancellationRequested();
                string rowLot = Str(row, "LOT");
                // Khớp lại ở C# để giữ cùng quy ước với LotCodeHelper (tránh khớp nhầm prefix/suffix).
                if (!LotCodeHelper.AreLotKeysEquivalent(rowLot, lot))
                    continue;

                var item = new ProductionLotTraceRow
                {
                    Lot = rowLot,
                    PartNo = Str(row, "PART"),
                    PartName = Str(row, "NAME"),
                    Model = Str(row, "MODEL"),
                    Shift = Int(row, "CASX"),
                    ProductionDate = Date(row, "NGAYSX"),
                    ProducedQty = Dec(row, "SLSX"),
                    ReceivedDate = Date(row, "NGAYNHAP"),
                    ReceivedQty = Dec(row, "SLNHAP"),
                    LineCode = Str(row, "LineCodes"),
                    DeptCode = Str(row, "DeptCode")
                };

                AddReceipt(item, 0, Date(row, "NGAYNHAP"), Dec(row, "SLNHAP"));
                for (int i = 1; i <= 5; i++)
                    AddReceipt(item, i, Date(row, "NGAYNHAP" + i), Dec(row, "SLNHAP" + i));

                result.Add(item);
            }

            return Task.FromResult<IReadOnlyList<ProductionLotTraceRow>>(result);
        }

        private static string BuildSql(bool withReceiptColumns)
        {
            return @"
SELECT TOP (50)
    S.LOT, S.PART, S.NAME, S.MODEL, S.CASX, S.NGAYSX, S.SLSX,
    S.NGAYNHAP, S.SLNHAP, S.LineCodes, S.DeptCode" +
                (withReceiptColumns
                    ? @",
    S.NGAYNHAP1, S.SLNHAP1, S.NGAYNHAP2, S.SLNHAP2, S.NGAYNHAP3, S.SLNHAP3,
    S.NGAYNHAP4, S.SLNHAP4, S.NGAYNHAP5, S.SLNHAP5"
                    : string.Empty) + @"
FROM dbo.STOCKTP S
WHERE " + LotCodeHelper.BuildLotMatchSql("S.LOT", "@Lot") + @"
  AND (@Part IS NULL OR LTRIM(RTRIM(S.PART)) = @Part)
ORDER BY S.NGAYSX DESC, S.LOT";
        }

        // Mỗi lần gọi LoadData cần bộ SqlParameter mới (một SqlParameter không dùng chung cho 2 command).
        private static SqlParameter[] BuildParameters(string lot, object partValue)
        {
            return new[]
            {
                new SqlParameter("@Lot", SqlDbType.NVarChar, 100) { Value = lot },
                new SqlParameter("@Part", SqlDbType.NVarChar, 100) { Value = partValue }
            };
        }

        // Chỉ nhận lần nhập có ngày: không có ngày thì không đặt được lên timeline.
        private static void AddReceipt(ProductionLotTraceRow item, int sequence, DateTime? date, decimal? qty)
        {
            if (!date.HasValue) return;
            item.Receipts.Add(new ProductionReceiptStep { Sequence = sequence, Date = date, Qty = qty });
        }

        private static string Str(DataRow r, string c) =>
            r.Table.Columns.Contains(c) && r[c] != DBNull.Value ? Convert.ToString(r[c]).Trim() : string.Empty;

        private static int? Int(DataRow r, string c) =>
            r.Table.Columns.Contains(c) && r[c] != DBNull.Value ? (int?)Convert.ToInt32(r[c]) : null;

        private static decimal? Dec(DataRow r, string c) =>
            r.Table.Columns.Contains(c) && r[c] != DBNull.Value ? (decimal?)Convert.ToDecimal(r[c]) : null;

        private static DateTime? Date(DataRow r, string c) =>
            r.Table.Columns.Contains(c) && r[c] != DBNull.Value ? (DateTime?)Convert.ToDateTime(r[c]) : null;
    }
}
