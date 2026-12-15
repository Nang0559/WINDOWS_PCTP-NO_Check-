using PCTP.ClassSQL;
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
    /// <summary>Một lần thực hiện công đoạn của LOT sản xuất (MES.FVN_ProductionOperationExecution + bước routing + bàn giao).</summary>
    public sealed class ProductionOperationRow
    {
        public long OperationExecutionId;
        public int SequenceNo;
        public string OperationNo;
        public string OperationName;
        public bool IsFinalOutput;
        public decimal InputQty;
        public decimal GoodQty;
        public decimal NgQty;
        public DateTime? StartedAt;
        public DateTime CompletedAt;
        public string OperatorCode;
        public string Remarks;
        /// <summary>Bàn giao sang công đoạn kế (MES.FVN_ProductionOperationTransfer); null nếu chưa có / công đoạn cuối.</summary>
        public string TransferStatus;
        public string TransferMode;
        public decimal? TransferQty;
        public decimal? TransferReceivedQty;
        public DateTime? TransferReceivedAt;
    }

    public interface IProductionOperationQuery
    {
        /// <summary>Công đoạn của LOT thành phẩm theo MaterialLotId (khóa chính xác, không theo chuỗi LOT). Rỗng nếu LOT không có routing.</summary>
        Task<IReadOnlyList<ProductionOperationRow>> GetAsync(string siteCode, long materialLotId, CancellationToken cancellationToken);
    }

    /// <summary>Read-only. Gọi sau khi đã kiểm tra quyền Site (cùng điều kiện với cây BOM): không tự kiểm quyền.</summary>
    public sealed class ProductionOperationRepository : SqlRepositoryBase, IProductionOperationQuery
    {
        public ProductionOperationRepository() : this(new SQLPROVIDER()) { }

        public ProductionOperationRepository(SQLPROVIDER sql)
            : base(
                new PhieuSqlExecutor(sql ?? throw new ArgumentNullException("sql")),
                new UnitOfWork(sql ?? throw new ArgumentNullException("sql")))
        {
        }

        public Task<IReadOnlyList<ProductionOperationRow>> GetAsync(string siteCode, long materialLotId, CancellationToken cancellationToken)
        {
            cancellationToken.ThrowIfCancellationRequested();
            var rows = new List<ProductionOperationRow>();
            if (string.IsNullOrWhiteSpace(siteCode) || materialLotId <= 0)
                return Task.FromResult<IReadOnlyList<ProductionOperationRow>>(rows);

            const string sql = @"
SELECT e.OperationExecutionId, s.SequenceNo, s.OperationNo, s.OperationName, s.IsFinalOutput,
       e.InputQty, e.GoodQty, e.NgQty, e.StartedAtUtc, e.CompletedAtUtc, e.OperatorCode, e.Remarks,
       x.Status AS TransferStatus, x.TransferMode, x.TransferQty, x.ReceivedQty AS TransferReceivedQty, x.ReceivedAtUtc AS TransferReceivedAtUtc
FROM MES.FVN_MaterialLot ml
JOIN MES.FVN_ProductionLot pl ON pl.MaterialLotId = ml.MaterialLotId
JOIN MES.FVN_ProductionOperationExecution e ON e.ProductionLotId = pl.ProductionLotId
JOIN MES.FVN_ProductionRoutingStep s ON s.RoutingStepId = e.RoutingStepId
LEFT JOIN MES.FVN_ProductionOperationTransfer x ON x.FromExecutionId = e.OperationExecutionId
WHERE ml.SiteCode = @Site AND ml.MaterialLotId = @Lot
ORDER BY s.SequenceNo, e.OperationExecutionId;";
            DataTable t = LoadData(sql,
                new SqlParameter("@Site", SqlDbType.NVarChar, 30) { Value = siteCode.Trim() },
                new SqlParameter("@Lot", SqlDbType.BigInt) { Value = materialLotId });
            foreach (DataRow r in t.Rows)
            {
                rows.Add(new ProductionOperationRow
                {
                    OperationExecutionId = Convert.ToInt64(r["OperationExecutionId"]),
                    SequenceNo = Convert.ToInt32(r["SequenceNo"]),
                    OperationNo = Str(r, "OperationNo"),
                    OperationName = Str(r, "OperationName"),
                    IsFinalOutput = Convert.ToBoolean(r["IsFinalOutput"]),
                    InputQty = Convert.ToDecimal(r["InputQty"]),
                    GoodQty = Convert.ToDecimal(r["GoodQty"]),
                    NgQty = Convert.ToDecimal(r["NgQty"]),
                    StartedAt = Utc(r["StartedAtUtc"]),
                    CompletedAt = Utc(r["CompletedAtUtc"]).Value,
                    OperatorCode = Str(r, "OperatorCode"),
                    Remarks = Str(r, "Remarks"),
                    TransferStatus = Str(r, "TransferStatus"),
                    TransferMode = Str(r, "TransferMode"),
                    TransferQty = r["TransferQty"] == DBNull.Value ? (decimal?)null : Convert.ToDecimal(r["TransferQty"]),
                    TransferReceivedQty = r["TransferReceivedQty"] == DBNull.Value ? (decimal?)null : Convert.ToDecimal(r["TransferReceivedQty"]),
                    TransferReceivedAt = Utc(r["TransferReceivedAtUtc"])
                });
            }
            return Task.FromResult<IReadOnlyList<ProductionOperationRow>>(rows);
        }

        private static DateTime? Utc(object v)
        {
            return v == DBNull.Value ? (DateTime?)null : DateTime.SpecifyKind(Convert.ToDateTime(v), DateTimeKind.Utc).ToLocalTime();
        }

        private static string Str(DataRow r, string c)
        {
            return r.Table.Columns.Contains(c) && r[c] != DBNull.Value ? Convert.ToString(r[c]).Trim() : string.Empty;
        }
    }
}
