using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using System;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Compatibility boundary for the legacy HVN-PGH snapshot tables.
    /// MES delivery orchestration should call this adapter instead of
    /// manipulating physical snapshot table names directly. This adapter does not create schema on its own. The explicit
    /// EnsureViewSnapshot compatibility method still delegates legacy
    /// host-table creation for existing installations; callers must be
    /// migrated to the canonical session read model before that method
    /// and the legacy snapshot tables can be retired.
    /// </summary>
    internal sealed class LegacyHvnPghDeliverySnapshotAdapter
    {
        private readonly IPhieuRepository _repository;

        public LegacyHvnPghDeliverySnapshotAdapter(IPhieuRepository repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public void EnsureViewSnapshot(string viewTable, string templateTable)
        {
            RequireTableName(viewTable, nameof(viewTable));
            RequireTableName(templateTable, nameof(templateTable));
            if (string.Equals(viewTable, templateTable, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Bảng snapshot VIEW không được trùng bảng TMP dùng chung.");
            _repository.ValidateViewTable(viewTable, templateTable);
        }

        public DataTable LoadViewSnapshot(
            string sourceTable, string procedureName, DataTable orders,
            string deliveryDate, string plant, string deliveryHour, int addNm,
            string viewTable, string docQrTable, string ifsViewTable)
        {
            RequireTableName(sourceTable, nameof(sourceTable));
            RequireTableName(viewTable, nameof(viewTable));
            RequireTableName(docQrTable, nameof(docQrTable));
            RequireTableName(ifsViewTable, nameof(ifsViewTable));
            if (orders == null) throw new ArgumentNullException(nameof(orders));

            return _repository.LuuVaLoad(
                sourceTable, procedureName, orders, deliveryDate, plant,
                deliveryHour, addNm, viewTable, docQrTable, ifsViewTable);
        }

        public void PushSnapshot(string tableName, DataTable rows)
        {
            RequireTableName(tableName, nameof(tableName));
            if (rows == null) throw new ArgumentNullException(nameof(rows));
            _repository.PushIfsSnapshot(tableName, rows);
        }

        private static void RequireTableName(string value, string parameterName)
        {
            if (string.IsNullOrWhiteSpace(value))
                throw new ArgumentException("Tên bảng snapshot legacy không được để trống.", parameterName);
        }
    }
}
