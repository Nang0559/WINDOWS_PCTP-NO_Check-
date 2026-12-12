using System;
using System.Data;
using System.Data.SqlClient;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Shared.Common;

namespace PCTP.Infrastructure.Stock
{
    /// <summary>
    /// KhoCore receiving persistence trên kiến trúc canonical MES (migration 209B).
    /// Không còn đọc/ghi dbo.FVN_STOCKTP. Thuộc tính LOT (CASX, SLSX, SATUS, NGAYSX...) ghi qua
    /// MES.usp_FVN_FgLotRegister_Upsert / _SetStatus vào MES.FVN_FgLotReceiptRegister; SLNHAP/NGAYNHAP/SLCONLAI
    /// là số liệu SỔ CÁI đọc qua MES.vw_FVN_FgLotRegister (PROD_RECEIPT/NHAP_TP do StockMovementService ghi sau bước này).
    /// Mọi thao tác tham gia UnitOfWork nên register, MES ledger và Slot/SlotLot cùng atomic.
    /// </summary>
    public sealed class StockReceivingRepository : SqlRepositoryBase, IStockReceivingRepository
    {
        private readonly ISiteContext _site;

        public StockReceivingRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        private SqlParameter SiteParam()
        {
            return new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode };
        }

        public bool Exists(string lotNo)
        {
            EnsureTransaction();
            if (string.IsNullOrWhiteSpace(lotNo)) return false;
            // "Đã có" = LOT thành phẩm đã có dòng register (đã từng nhập qua workflow này).
            object value = ExecuteScalar(
                @"SELECT COUNT(1)
FROM MES.FVN_FgLotReceiptRegister AS rg WITH (UPDLOCK, HOLDLOCK)
JOIN MES.FVN_MaterialLot AS ml ON ml.MaterialLotId = rg.MaterialLotId
WHERE ml.SiteCode = @site AND ml.LotNo = @lot AND ml.LotType = 'FG'",
                SiteParam(), new SqlParameter("@lot", lotNo.Trim()));
            int count = value == null || value == DBNull.Value ? 0 : Convert.ToInt32(value);
            if (count > 1) throw new InvalidOperationException(
                string.Format("MES.FVN_FgLotReceiptRegister: LOT [{0}] trùng trên {1} MaterialLot FG.", lotNo, count));
            return count == 1;
        }

        public int GetReceivedQuantity(string lotNo)
        {
            EnsureTransaction();
            if (string.IsNullOrWhiteSpace(lotNo)) return 0;
            DataTable rows = LoadData(
                "SELECT ISNULL(SLNHAP,0) AS SLNHAP FROM MES.vw_FVN_FgLotRegister WHERE SiteCode=@site AND LOT=@lot",
                SiteParam(), new SqlParameter("@lot", lotNo.Trim()));
            if (rows == null || rows.Rows.Count == 0) return 0;
            if (rows.Rows.Count != 1) throw new InvalidOperationException(
                string.Format("MES.vw_FVN_FgLotRegister: LOT [{0}] có {1} dòng (khoá SiteCode+LOT phải duy nhất).", lotNo, rows.Rows.Count));
            return Convert.ToInt32(rows.Rows[0]["SLNHAP"]);
        }

        public void Insert(StockReceivingRecord record)
        {
            if (record == null) throw new ArgumentNullException(nameof(record));
            EnsureTransaction();
            if (string.IsNullOrWhiteSpace(record.LotNo)) throw new ArgumentException("LOT không được để trống.", nameof(record));
            if (string.IsNullOrWhiteSpace(record.ItemCode)) throw new ArgumentException("PartNo (ItemCode) không được để trống.", nameof(record));
            if (record.MaterialLotId <= 0) throw new ArgumentException("MaterialLotId là bắt buộc (MES.FVN_MaterialLot).", nameof(record));
            if (record.ReceivedQuantity <= 0) throw new ArgumentOutOfRangeException(nameof(record.ReceivedQuantity));
            if (Exists(record.LotNo)) throw new InvalidOperationException(
                string.Format("LOT [{0}] đã có trong MES.FVN_FgLotReceiptRegister; không được tạo dòng thứ hai.", record.LotNo));

            int caSx;
            if (!int.TryParse(record.ProductionCase, out caSx)) caSx = 0;

            // SLNHAP/NGAYNHAP KHÔNG ghi ở đây: sổ cái (PROD_RECEIPT/NHAP_TP) là nguồn duy nhất, StockMovementService ghi ngay sau.
            ExecuteNonQuery(@"
EXEC MES.usp_FVN_FgLotRegister_Upsert
     @SiteCode = @site, @MaterialLotId = @materialLotId, @ShiftCode = @casx, @PlannedQty = @slsx,
     @ReceiptStatusCode = @status, @ProductionDate = @ngaysx;",
                SiteParam(),
                new SqlParameter("@materialLotId", SqlDbType.BigInt) { Value = record.MaterialLotId },
                new SqlParameter("@casx", SqlDbType.SmallInt) { Value = (short)caSx },
                new SqlParameter("@slsx", SqlDbType.Int) { Value = record.ProductionQuantity },
                new SqlParameter("@status", SqlDbType.SmallInt) { Value = (short)record.Status },
                new SqlParameter("@ngaysx", SqlDbType.SmallDateTime) { Value = (object)record.ProductionDate ?? DBNull.Value });
        }

        public void Update(string lotNo, int receivedQuantityDelta, int status)
        {
            EnsureTransaction();
            if (string.IsNullOrWhiteSpace(lotNo)) throw new ArgumentException("LOT không được để trống.", nameof(lotNo));
            if (receivedQuantityDelta <= 0) throw new ArgumentOutOfRangeException(nameof(receivedQuantityDelta));
            // receivedQuantityDelta chỉ để validate: số lượng nhập tích luỹ do sổ cái tính. Ở đây chỉ cập nhật trạng thái LOT.
            DataTable res = LoadData(
                "EXEC MES.usp_FVN_FgLotRegister_SetStatus @SiteCode=@site, @LotNo=@lot, @StatusCode=@status;",
                SiteParam(),
                new SqlParameter("@lot", lotNo.Trim()),
                new SqlParameter("@status", SqlDbType.SmallInt) { Value = (short)status });
            if (res == null || res.Rows.Count != 1 || Convert.ToInt32(res.Rows[0]["RowsAffected"]) != 1)
                throw new InvalidOperationException(
                    string.Format("Register LOT [{0}]: SetStatus phải tác động đúng một dòng. Transaction phải rollback.", lotNo));
        }

        private void EnsureTransaction()
        {
            if (!HasTransaction) throw new InvalidOperationException(
                "StockReceivingRepository chỉ được gọi trong UnitOfWork transaction của workflow nhập kho.");
        }
    }
}
