using PCTP.Common;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.KhoCore.Models;
using PCTP.Modules.KhoVatLy.Kho.Models;

using PCTP.Shared.Common;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;


namespace PCTP.Modules.KhoVatLy.Repositories
{

    public sealed class SlotRepository
     : SqlRepositoryBase, ISlotRepository
    {
        private readonly ISiteContext _site;

        public SlotRepository(
            PhieuSqlExecutor db,
            IUnitOfWork uow,
            ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        /// <summary>FVN_PCTP là DB đa site: mọi truy vấn Warehouse/Rack/Slot/SlotLot phải lọc theo SiteCode.</summary>
        private SqlParameter SiteParam()
        {
            return new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode };
        }

        // ============================================================
        // TÌM SLOT
        // ============================================================

        public int GetSlotId(
            string warehouseName,
            string rackName,
            int slotNumber)
        {
            if (string.IsNullOrWhiteSpace(warehouseName))
                throw new ArgumentException("Tên kho không được rỗng.", nameof(warehouseName));

            if (string.IsNullOrWhiteSpace(rackName))
                throw new ArgumentException("Tên Rack không được rỗng.", nameof(rackName));

            if (slotNumber <= 0)
                throw new ArgumentException("Số Slot không hợp lệ.", nameof(slotNumber));

            const string sql = @"
            SELECT TOP 1 s.SlotId
            FROM dbo.FVN_Slot s
            INNER JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
            INNER JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
            WHERE s.SiteCode = @site
              AND w.Name = @WarehouseName
              AND r.RackName = @RackName
              AND s.SlotNumber = @SlotNumber;";

            object result = ExecuteScalar(sql,
                SiteParam(),
                new SqlParameter("@WarehouseName", SqlDbType.NVarChar, 100) { Value = warehouseName.Trim() },
                new SqlParameter("@RackName", SqlDbType.NVarChar, 100) { Value = rackName.Trim() },
                new SqlParameter("@SlotNumber", SqlDbType.Int) { Value = slotNumber });

            return DbValueHelper.ToInt(result);
        }

        public string GetWarehouseNameBySlotId(int slotId)
        {
            if (slotId <= 0) return null;
            const string sql = @"
SELECT TOP 1 w.Name
FROM dbo.FVN_Slot s
INNER JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId
INNER JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId
WHERE s.SiteCode=@site AND s.SlotId=@SlotId;";
            object value = ExecuteScalar(sql, SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });
            return value == null || value == DBNull.Value ? null : Convert.ToString(value);
        }

        // ============================================================
        // CAPACITY
        // ============================================================

        public int GetCapacity(int slotId)
        {
            if (slotId <= 0) return 0;

            const string sql = "SELECT ISNULL(Capacity, 0) FROM dbo.FVN_Slot WHERE SiteCode = @site AND SlotId = @SlotId;";

            object result = ExecuteScalar(sql, SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });

            return DbValueHelper.ToInt(result);
        }

        // ============================================================
        // QUANTITY
        // ============================================================

        public int GetQuantity(int slotId)
        {
            if (slotId <= 0) return 0;

            const string sql = "SELECT ISNULL(Quantity, 0) FROM dbo.FVN_Slot WHERE SiteCode = @site AND SlotId = @SlotId;";

            object result = ExecuteScalar(sql, SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });

            return DbValueHelper.ToInt(result);
        }

        // ============================================================
        // QUANTITY - LOCK (phải gọi trong UnitOfWork transaction)
        // ============================================================

        public int GetQuantityWithLock(int slotId)
        {
            if (slotId <= 0) return 0;

            if (!HasTransaction)
                throw new InvalidOperationException("GetQuantityWithLock phải được gọi trong transaction.");

            const string sql = @"
            SELECT ISNULL(Quantity, 0)
            FROM dbo.FVN_Slot WITH (UPDLOCK, ROWLOCK)
            WHERE SiteCode = @site AND SlotId = @SlotId;";

            object result = ExecuteScalar(sql, SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });

            return DbValueHelper.ToInt(result);
        }

        // ============================================================
        // ✅ FIX: đổi tên UpdateSlot → AddQuantity — CỘNG DỒN, khớp đúng lời gọi
        // trong NhapTpReceivingService.NhapTpVaoSlot. Đặt tên rõ ràng để không
        // nhầm với UpdateSlotAfterExport/CapNhatSlotHeader (SET tuyệt đối bên dưới).
        // ============================================================
        // Kho/Repositories/SlotRepository.cs — implement (kế thừa SqlRepositoryBase)
        public void LockSlotForUpdate(int slotId)
        {
            if (!HasTransaction)
                throw new InvalidOperationException(
                    "LockSlotForUpdate phải chạy trong transaction (Uow.Begin() trước).");

            ExecuteScalar(
                "SELECT SlotId FROM dbo.FVN_Slot WITH (UPDLOCK, ROWLOCK) WHERE SiteCode = @site AND SlotId = @SlotId",
                SiteParam(),
                new SqlParameter("@SlotId", slotId));
        }
        public void AddQuantity(
        int slotId,
        int quantity,
        string itemCode,
        DateTime? importDate)
        {
            if (slotId <= 0)
                throw new ArgumentException(
                    "SlotId không hợp lệ.",
                    nameof(slotId));

            if (quantity <= 0)
                throw new ArgumentException(
                    "Số lượng phải lớn hơn 0.",
                    nameof(quantity));

            const string sql = @"
        UPDATE dbo.FVN_Slot
        SET
            Quantity = ISNULL(Quantity, 0) + @Quantity,
            ItemCode = @ItemCode,
            ImportDate = @ImportDate,
            IsOccupied = 1
        WHERE SiteCode=@site AND SlotId = @SlotId;";

            int affected = ExecuteNonQuery(
                sql,
                SiteParam(),
                new SqlParameter("@Quantity", SqlDbType.Int)
                {
                    Value = quantity
                },
                new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100)
                {
                    Value = (object)itemCode ?? DBNull.Value
                },
                new SqlParameter("@ImportDate", SqlDbType.DateTime)
                {
                    Value = (object)importDate ?? DBNull.Value
                },
                new SqlParameter("@SlotId", SqlDbType.Int)
                {
                    Value = slotId
                });

            if (affected == 0)
                throw new InvalidOperationException(
                    $"Không tìm thấy SlotId [{slotId}].");
        }

        // ============================================================
        // CÁC METHOD SET TUYỆT ĐỐI — dùng cho luồng xuất/di chuyển
        // ============================================================


        public void Clear(int slotId)
        {
            if (slotId <= 0)
                throw new ArgumentException("SlotId không hợp lệ.", nameof(slotId));

            const string sql = @"
UPDATE dbo.FVN_Slot
SET Quantity = 0, ItemCode = NULL, ImportDate = NULL, IsOccupied = 0
WHERE SiteCode=@site AND SlotId = @SlotId;";

            ExecuteNonQuery(sql,
                SiteParam(), new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });
        }

        public void UpdateQuantityFromLots(int slotId)
        {
            if (slotId <= 0)
                throw new ArgumentException(
                    "SlotId không hợp lệ.",
                    nameof(slotId));

            const string sql = @"
        UPDATE dbo.FVN_Slot
        SET Quantity = (
            SELECT ISNULL(SUM(sl.Quantity), 0)
            FROM dbo.FVN_SlotLot sl
            WHERE sl.SiteCode=Slot.SiteCode AND sl.SlotId = Slot.SlotId
              AND sl.PhieuStatus = 0
        )
        WHERE SiteCode=@site AND SlotId = @SlotId;";

            ExecuteNonQuery(
                sql,
                SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int)
                {
                    Value = slotId
                });
        }

        // ============================================================
        // ✅ FIX: implement GetLots — port từ SlotHelper.GetSlotLots cũ,
        // chỉ đổi cách gọi SQL sang LoadData(...) của SqlRepositoryBase.
        // ============================================================

        public List<LotInfo> GetLots(int slotId)
        {
            if (slotId <= 0) return new List<LotInfo>();

            const string sql = @"
            SELECT ItemCode, LotNo, Quantity, TemCode, QrData, MaPhieu, ImportDate
            FROM dbo.FVN_SlotLot
            WHERE SiteCode = @site AND SlotId = @SlotId AND PhieuStatus = 0
            ORDER BY LotNo;";

            DataTable dt = LoadData(sql, SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });

            var lots = new List<LotInfo>();
            if (dt == null) return lots;

            foreach (DataRow row in dt.Rows)
            {
                string lotNo = row["LotNo"] == DBNull.Value ? "" : row["LotNo"].ToString();
                int quantity = Convert.ToInt32(row["Quantity"]);
                string temCode = row["TemCode"] == DBNull.Value ? "" : row["TemCode"].ToString();
                string qrData = row["QrData"] == DBNull.Value ? "" : row["QrData"].ToString();

                QRCodeInfo qrInfo = null;
                if (!string.IsNullOrWhiteSpace(qrData))
                {
                    try { qrInfo = QRCodeParser.ParseQRCode(qrData); }
                    catch (FormatException) { qrInfo = null; }
                }

                if (qrInfo == null)
                {
                    qrInfo = new QRCodeInfo
                    {
                        LotNo = lotNo,
                        ItemCode = row["ItemCode"] == DBNull.Value ? "" : row["ItemCode"].ToString(),
                        Quantity = quantity,
                        MaPhieu = row["MaPhieu"] == DBNull.Value ? "" : row["MaPhieu"].ToString(),
                        ImportDate = row["ImportDate"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(row["ImportDate"]),
                        RawQr = qrData
                    };
                }
                else
                {
                    qrInfo.Quantity = quantity;
                    qrInfo.ImportDate = row["ImportDate"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(row["ImportDate"]);
                }

                lots.Add(new LotInfo { LotNo = lotNo, Quantity = quantity, TemCode = temCode, RawQr = qrData, QRInfo = qrInfo });
            }

            return lots;
        }
        public List<SlotLotViewInfo> GetAllActiveSlotLots()
        {
            const string sql = @"
            SELECT s.SlotId, sl.SlotLotId,
                   w.Name AS WarehouseName, r.RackName, s.SlotNumber,
                   sl.ItemCode, sl.LotNo, sl.Quantity, sl.TemCode
            FROM dbo.FVN_SlotLot sl
            JOIN dbo.FVN_Slot s      ON s.SiteCode = sl.SiteCode AND s.SlotId = sl.SlotId
            JOIN dbo.FVN_Rack r      ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
            JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
            WHERE sl.SiteCode = @site
              AND sl.Quantity > 0
              AND sl.PhieuStatus = 0
            ORDER BY w.Name, r.RackName, s.SlotNumber, sl.LotNo";

            DataTable dt = LoadData(sql, SiteParam());
            var list = new List<SlotLotViewInfo>();
            foreach (DataRow row in dt.Rows)
            {
                list.Add(new SlotLotViewInfo
                {
                    SlotId = Convert.ToInt32(row["SlotId"]),
                    SlotLotId = row["SlotLotId"] == DBNull.Value ? 0 : Convert.ToInt32(row["SlotLotId"]),
                    WarehouseName = row["WarehouseName"] as string,
                    RackName = row["RackName"] as string,
                    SlotNumber = Convert.ToInt32(row["SlotNumber"]),
                    ItemCode = row["ItemCode"] as string,
                    LotNo = row["LotNo"] as string,
                    Quantity = row["Quantity"] == DBNull.Value ? 0 : Convert.ToInt32(row["Quantity"]),
                    TemCode = row["TemCode"] as string
                });
            }
            return list;
        }
        public bool SlotExists(int slotId)
        {
            if (slotId <= 0) return false;

            object result = ExecuteScalar(
                "SELECT COUNT(1) FROM dbo.FVN_Slot WHERE SiteCode = @site AND SlotId = @SlotId;",
                SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });

            return DbValueHelper.ToInt(result) > 0;
        }

        public List<Slot> GetAllSlots()
        {
            const string sql = @"
            SELECT s.SlotId, w.Name AS WarehouseName, r.RackName, s.SlotNumber,
                   s.ItemCode, ISNULL(s.Quantity, 0) AS Quantity
            FROM dbo.FVN_Slot s
            JOIN dbo.FVN_Rack r      ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
            JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
            WHERE s.SiteCode = @site
            ORDER BY w.Name, r.RackName, s.SlotNumber";

            DataTable dt = LoadData(sql, SiteParam());
            var list = new List<Slot>(dt.Rows.Count);
            foreach (DataRow row in dt.Rows)
            {
                list.Add(new Slot
                {
                    SlotId = Convert.ToInt32(row["SlotId"]),
                    whname = row["WarehouseName"] as string,
                    RackName = row["RackName"] as string,
                    SlotNumber = Convert.ToInt32(row["SlotNumber"]),
                    ItemCode = row["ItemCode"] as string,
                    Quantity = Convert.ToInt32(row["Quantity"])
                });
            }
            return list;
        }

        public SlotLotInfo GetSlotLotById(int slotLotId)
        {
            DataTable dt = LoadData(
                "SELECT SlotLotId, SlotId, LotNo, ItemCode, Quantity, TemCode, QrData, ImportDate, NgaySX, SoPhieuTong, MaPhieu, PhieuStatus " +
                "FROM dbo.FVN_SlotLot WHERE SiteCode = @site AND SlotLotId = @id",
                SiteParam(),
                new SqlParameter("@id", slotLotId));

            if (dt.Rows.Count == 0) return null;

            DataRow r = dt.Rows[0];
            return new SlotLotInfo
            {
                SlotLotId = Convert.ToInt32(r["SlotLotId"]),
                SlotVatLyId = Convert.ToInt32(r["SlotId"]),
                LotNo = r["LotNo"] as string,
                ItemCode = r["ItemCode"] as string,
                Quantity = Convert.ToInt32(r["Quantity"]),
                TemCode = r["TemCode"] as string,
                RawQr = r["QrData"] == DBNull.Value ? null : r["QrData"].ToString(),
                ImportDate = r["ImportDate"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(r["ImportDate"]),
                NgaySX = r["NgaySX"] == DBNull.Value ? null : Convert.ToString(r["NgaySX"]),
                SoPhieuTong = r["SoPhieuTong"] == DBNull.Value ? null : Convert.ToString(r["SoPhieuTong"]),
                MaPhieu = r["MaPhieu"] == DBNull.Value ? null : Convert.ToString(r["MaPhieu"]),
                PhieuStatus = r["PhieuStatus"] == DBNull.Value ? (byte)0 : Convert.ToByte(r["PhieuStatus"])
            };
        }

        public void UpdateSlotLotQuantity(int slotLotId, int newQuantity)
        {
            int rows = ExecuteNonQuery(
                "UPDATE dbo.FVN_SlotLot SET Quantity = @qty WHERE SiteCode=@site AND SlotLotId = @id",
                SiteParam(), new SqlParameter("@qty", newQuantity),
                new SqlParameter("@id", slotLotId));
            if (rows == 0)
                throw new InvalidOperationException($"Không tìm thấy SlotLot Id={slotLotId} để cập nhật.");
        }

        public void DeleteSlotLot(int slotLotId)
        {
            ExecuteNonQuery("DELETE FROM dbo.FVN_SlotLot WHERE SiteCode=@site AND SlotLotId = @id",
                SiteParam(), new SqlParameter("@id", slotLotId));
        }
        // ============================================================
        // ✅ FIX: implement SaveLots — xoá cũ, insert lại toàn bộ
        // (giữ hành vi SlotHelper.SaveSlotLots cũ). Không tự UpdateQuantity
        // ở đây — caller (service tầng trên) tự gọi UpdateQuantity nếu cần,
        // để giữ đúng ranh giới transaction do IUnitOfWork quản lý.
        // ============================================================

        public void SaveLots(int slotId, List<LotInfo> lots)
        {
            if (slotId <= 0)
                throw new ArgumentException("SlotId không hợp lệ.", nameof(slotId));

            lots = lots ?? new List<LotInfo>();

            // FVN_PCTP: SlotLot là projection của MES ledger. Chỉ được thay toàn bộ projection của Slot
            // qua dbo.usp_FVN_Slot_SaveLots (migration 019) SAU KHI đã ghi MES ledger
            // (dbo.usp_FVN_PCTP_PostStockMovement). SP từ chối nếu tổng theo LOT lệch MES.FVN_InventoryBalance.
            var table = new DataTable();
            table.Columns.Add("ItemCode", typeof(string));
            table.Columns.Add("LotNo", typeof(string));
            table.Columns.Add("Quantity", typeof(int));
            table.Columns.Add("TemCode", typeof(string));
            table.Columns.Add("QrData", typeof(string));
            table.Columns.Add("ImportDate", typeof(DateTime));
            table.Columns.Add("NgaySX", typeof(string));
            table.Columns.Add("SoPhieuTong", typeof(string));
            table.Columns.Add("MaPhieu", typeof(string));

            // H-03: chỉ dòng PhieuStatus=0 được thay (migration 431 giữ nguyên dòng cách ly).
            // LotInfo không mang đủ NgaySX/SoPhieuTong nên lấy lại từ dòng đang có để không ghi NULL đè lên.
            var metadata = LoadActiveLotMetadata(slotId);

            foreach (var lot in lots)
            {
                string itemCode = lot.QRInfo?.ItemCode;
                if (string.IsNullOrWhiteSpace(itemCode))
                    throw new ArgumentException("ItemCode không được rỗng (FVN_SlotLot.ItemCode là NOT NULL).", nameof(lots));

                string ngaySx = lot.QRInfo?.NgaySX;
                string soPhieuTong = null;
                Queue<Tuple<string, string>> kept;
                if (metadata.TryGetValue(LotMetadataKey(itemCode, lot.LotNo, lot.TemCode, lot.QRInfo?.RawQr), out kept) && kept.Count > 0)
                {
                    Tuple<string, string> old = kept.Dequeue();
                    if (!string.IsNullOrWhiteSpace(old.Item1)) ngaySx = old.Item1;
                    soPhieuTong = old.Item2;
                }

                table.Rows.Add(
                    itemCode,
                    lot.LotNo,
                    lot.Quantity,
                    (object)lot.TemCode ?? DBNull.Value,
                    (object)lot.QRInfo?.RawQr ?? DBNull.Value,
                    (object)lot.QRInfo?.ImportDate ?? DateTime.Now,
                    string.IsNullOrWhiteSpace(ngaySx) ? (object)DBNull.Value : ngaySx,
                    string.IsNullOrWhiteSpace(soPhieuTong) ? (object)DBNull.Value : soPhieuTong,
                    (object)lot.QRInfo?.MaPhieu ?? DBNull.Value);
            }

            ExecuteStoredProcedure("dbo.usp_FVN_Slot_SaveLots",
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId },
                new SqlParameter("@Lots", SqlDbType.Structured)
                {
                    TypeName = "dbo.FVN_SlotLotTableType",
                    Value = table
                });
        }

        private static string LotMetadataKey(string itemCode, string lotNo, string temCode, string qrData)
        {
            return string.Join("\u001F", (itemCode ?? "").Trim(), (lotNo ?? "").Trim(),
                (temCode ?? "").Trim(), (qrData ?? "").Trim()).ToUpperInvariant();
        }

        private Dictionary<string, Queue<Tuple<string, string>>> LoadActiveLotMetadata(int slotId)
        {
            DataTable dt = LoadData(
                @"SELECT ItemCode, LotNo, TemCode, QrData, NgaySX, SoPhieuTong
                  FROM dbo.FVN_SlotLot
                  WHERE SiteCode=@site AND SlotId=@SlotId AND PhieuStatus=0
                  ORDER BY SlotLotId;",
                SiteParam(), new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });

            var result = new Dictionary<string, Queue<Tuple<string, string>>>(StringComparer.Ordinal);
            if (dt == null) return result;
            foreach (DataRow row in dt.Rows)
            {
                string key = LotMetadataKey(Convert.ToString(row["ItemCode"]), Convert.ToString(row["LotNo"]),
                    Convert.ToString(row["TemCode"]), Convert.ToString(row["QrData"]));
                Queue<Tuple<string, string>> queue;
                if (!result.TryGetValue(key, out queue)) result[key] = queue = new Queue<Tuple<string, string>>();
                queue.Enqueue(Tuple.Create(Convert.ToString(row["NgaySX"]), Convert.ToString(row["SoPhieuTong"])));
            }
            return result;
        }

        public void AppendLot(
            int slotId,
            string itemCode,
            string lotNo,
            int quantity,
            string temCode,
            string qrData,
            DateTime importDate,
            byte phieuStatus = 0,
            string ngaySx = null,
            string soPhieuTong = null,
            string maPhieu = null)
        {
            if (slotId <= 0)
                throw new ArgumentException("SlotId không hợp lệ.", nameof(slotId));
            if (string.IsNullOrWhiteSpace(itemCode))
                throw new ArgumentException("ItemCode không được rỗng (SlotLot.ItemCode là NOT NULL).", nameof(itemCode));
            if (string.IsNullOrWhiteSpace(lotNo))
                throw new ArgumentException("LotNo không được rỗng.", nameof(lotNo));
            if (quantity <= 0)
                throw new ArgumentOutOfRangeException(nameof(quantity), "Quantity phải lớn hơn 0.");

            const string sql = @"
INSERT INTO dbo.FVN_SlotLot
    (SiteCode, SlotId, ItemCode, LotNo, Quantity, TemCode, QrData, ImportDate, CreatedDate,
     NgaySX, SoPhieuTong, MaPhieu, PhieuStatus, MaterialLotId)
VALUES
    (@site, @SlotId, @ItemCode, @LotNo, @Quantity, @TemCode, @QrData, @ImportDate, GETDATE(),
     @NgaySX, @SoPhieuTong, @MaPhieu, @PhieuStatus,
     dbo.ufn_FVN_ResolveMaterialLotId(@site, @ItemCode, @LotNo, 1));";

            ExecuteNonQuery(sql,
                SiteParam(),
                new SqlParameter("@PhieuStatus", SqlDbType.TinyInt) { Value = phieuStatus },
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId },
                new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = itemCode.Trim() },
                new SqlParameter("@LotNo", SqlDbType.NVarChar, 200) { Value = lotNo.Trim() },
                new SqlParameter("@Quantity", SqlDbType.Int) { Value = quantity },
                new SqlParameter("@TemCode", SqlDbType.NVarChar, 100) { Value = (object)temCode ?? DBNull.Value },
                new SqlParameter("@QrData", SqlDbType.NVarChar, -1) { Value = (object)qrData ?? DBNull.Value },
                new SqlParameter("@ImportDate", SqlDbType.DateTime) { Value = importDate },
                new SqlParameter("@NgaySX", SqlDbType.NVarChar, 80) { Value = (object)ngaySx ?? DBNull.Value },
                new SqlParameter("@SoPhieuTong", SqlDbType.NVarChar, 100) { Value = (object)soPhieuTong ?? DBNull.Value },
                new SqlParameter("@MaPhieu", SqlDbType.NVarChar, 100) { Value = (object)maPhieu ?? DBNull.Value });
        }

        public void RefreshSlotHeader(int slotId)
        {
            if (slotId <= 0)
                throw new ArgumentException("SlotId không hợp lệ.", nameof(slotId));

            const string sql = @"
UPDATE s
SET s.Quantity   = ISNULL(x.TotalQty, 0),
    s.IsOccupied = CASE WHEN ISNULL(x.TotalQty, 0) > 0 THEN 1 ELSE 0 END,
    s.ItemCode   = CASE WHEN ISNULL(x.TotalQty, 0) > 0 THEN l.ItemCode ELSE NULL END,
    s.ImportDate = CASE WHEN ISNULL(x.TotalQty, 0) > 0 THEN x.MaxImportDate ELSE NULL END
FROM dbo.FVN_Slot s
OUTER APPLY (
    SELECT SUM(Quantity) AS TotalQty, MAX(ImportDate) AS MaxImportDate
    FROM dbo.FVN_SlotLot
    WHERE SiteCode=s.SiteCode AND SlotId = s.SlotId AND PhieuStatus = 0
) x
OUTER APPLY (
    SELECT TOP 1 ItemCode
    FROM dbo.FVN_SlotLot
    WHERE SlotId = s.SlotId AND PhieuStatus = 0 AND Quantity > 0
    ORDER BY ImportDate DESC, SlotLotId DESC
) l
WHERE s.SiteCode=@site AND s.SlotId = @SlotId;";

            ExecuteNonQuery(sql,
                SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });
        }

        public bool ExistsLot(int slotId, string lotNo)
        {
            if (slotId <= 0 || string.IsNullOrWhiteSpace(lotNo)) return false;

            const string sql = @"
SELECT COUNT(1) FROM dbo.FVN_SlotLot
WHERE SiteCode=@site AND SlotId = @SlotId AND LotNo = @LotNo AND PhieuStatus = 0;";

            object result = ExecuteScalar(sql,
                SiteParam(),
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId },
                new SqlParameter("@LotNo", SqlDbType.NVarChar, 100) { Value = lotNo.Trim() });

            return DbValueHelper.ToInt(result) > 0;
        }

        // ============================================================
        // ✅ FIX: implement GetSlotsChuaLot — dùng LotCodeHelper.BuildLotMatchSql
        // thay vì "=" tuyệt đối, vì đầu vào `lot` có thể ở khoá cũ 13 ký tự
        // hoặc mới 20 ký tự (đúng nguyên tắc so khớp LOT xuyên suốt hệ thống).
        // ============================================================

        public List<SlotChuaLotInfo> GetSlotsChuaLot(string lot)
        {
            if (string.IsNullOrWhiteSpace(lot)) return new List<SlotChuaLotInfo>();

            string match = LotCodeHelper.BuildLotMatchSql("sl.LotNo", "@lot");

            string sql = $@"
SELECT sl.SlotId, sl.LotNo, sl.Quantity, sl.TemCode, sl.ImportDate,
       w.Name AS WarehouseName, r.RackName, s.SlotNumber
FROM dbo.FVN_SlotLot sl
JOIN dbo.FVN_Slot s ON s.SiteCode=sl.SiteCode AND s.SlotId = sl.SlotId
JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId = s.RackId
JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId = r.WarehouseId
WHERE sl.SiteCode=@site AND s.SiteCode=@site AND r.SiteCode=@site AND w.SiteCode=@site AND sl.PhieuStatus = 0 AND sl.Quantity > 0
  AND {match}
ORDER BY w.Name, r.RackName, s.SlotNumber;";

            DataTable dt = LoadData(sql,
                SiteParam(),
                new SqlParameter("@lot", SqlDbType.NVarChar, 200) { Value = lot.Trim() });

            var result = new List<SlotChuaLotInfo>();
            if (dt == null) return result;

            foreach (DataRow row in dt.Rows)
            {
                result.Add(new SlotChuaLotInfo
                {
                    SlotId = Convert.ToInt32(row["SlotId"]),
                    ImportDate = Convert.ToDateTime(row["ImportDate"]),
                    Quantity = Convert.ToInt32(row["Quantity"]),
                    TemCode = row["TemCode"]?.ToString(),
                    WarehouseName = row["WarehouseName"]?.ToString(),
                    RackName = row["RackName"]?.ToString(),
                    SlotNumber = Convert.ToInt32(row["SlotNumber"])
                });
            }

            return result;
        }
        // SlotRepository.cs — thêm 2 method
        public List<string> GetEmptySlots(string itemCode, int soLuongNhap)
        {
            const string sql = @"
        SELECT w.Name AS WarehouseName, r.RackName, s.SlotNumber,
               s.IsOccupied, s.Quantity, s.Capacity,
               STUFF((
                   SELECT ',' + sl.TemCode
                   FROM dbo.FVN_SlotLot sl
                   WHERE sl.SiteCode=s.SiteCode AND sl.SlotId = s.SlotId AND sl.PhieuStatus = 0
                   FOR XML PATH(''), TYPE
               ).value('.', 'NVARCHAR(MAX)'), 1, 1, '') AS TemCode
        FROM dbo.FVN_Slot s
        JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND s.RackId = r.RackId
        JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND r.WarehouseId = w.WarehouseId
        WHERE s.SiteCode=@site AND r.SiteCode=@site AND w.SiteCode=@site AND w.Name NOT IN (@BulkWhFg, @BulkWhPart, @BulkWhWip)
          AND (
                (s.ItemCode = @ItemCode AND (s.Capacity - s.Quantity) >= @SoLuongNhap)
                OR (s.IsOccupied = 0)
          )
        ORDER BY CASE WHEN s.ItemCode = @ItemCode THEN 0 ELSE 1 END,
                 w.Name, r.RackName, s.SlotNumber;";

            DataTable dt = LoadData(sql,
                SiteParam(),
                new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = (object)itemCode ?? DBNull.Value },
                new SqlParameter("@SoLuongNhap", SqlDbType.Int) { Value = soLuongNhap },
                new SqlParameter("@BulkWhFg", SqlDbType.NVarChar, 100) { Value = BulkImportConfig.WarehouseName },
                new SqlParameter("@BulkWhPart", SqlDbType.NVarChar, 100) { Value = BulkImportConfig.PartWarehouseName },
                new SqlParameter("@BulkWhWip", SqlDbType.NVarChar, 100) { Value = BulkImportConfig.WipWarehouseName });

            var result = new List<string>();
            foreach (DataRow row in dt.Rows)
            {
                string wh = row["WarehouseName"].ToString();
                string rack = row["RackName"].ToString();
                int slotNum = Convert.ToInt32(row["SlotNumber"]);
                int capacity = row["Capacity"] == DBNull.Value ? 0 : Convert.ToInt32(row["Capacity"]);
                bool isOccupied = Convert.ToBoolean(row["IsOccupied"]);

                string display = $"WH : {wh} - Rack : {rack} - Slot : {slotNum} - Capacity : {capacity}";
                if (isOccupied)
                {
                    string temCode = row["TemCode"]?.ToString() ?? "";
                    int qty = row["Quantity"] == DBNull.Value ? 0 : Convert.ToInt32(row["Quantity"]);
                    display += $" - TemCode: {temCode} - Qty: {qty}";
                }
                result.Add(display);
            }
            return result;
        }

        public string GetOrCreateNamedSlot(string warehouseName, string rackName, int capacity)
        {
            const string findSql = @"
        SELECT s.SlotNumber, s.Capacity
        FROM dbo.FVN_Slot s
        JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId = s.RackId
        JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId = r.WarehouseId
        WHERE s.SiteCode=@site AND r.SiteCode=@site AND w.SiteCode=@site AND w.Name = @wh AND r.RackName = @rack;";

            DataTable dt = LoadData(findSql,
                SiteParam(),
                new SqlParameter("@wh", SqlDbType.NVarChar, 100) { Value = warehouseName },
                new SqlParameter("@rack", SqlDbType.NVarChar, 100) { Value = rackName });

            if (dt.Rows.Count > 0)
            {
                int slotNo = Convert.ToInt32(dt.Rows[0]["SlotNumber"]);
                int cap = Convert.ToInt32(dt.Rows[0]["Capacity"]);
                return $"WH : {warehouseName} - Rack : {rackName} - Slot : {slotNo} - Capacity : {cap}";
            }

            // Tự tạo mới Warehouse+Rack+Slot trong 1 transaction — giữ atomic vì cả 3
            // bảng đều được ghi trong cùng Uow của repo này (không cross-repo để tránh
            // vấn đề WarehouseRepository/RackRepository hiện KHÔNG kế thừa SqlRepositoryBase,
            // tức KHÔNG chia sẻ transaction — xem ghi chú bên dưới).
            bool ownTransaction = !HasTransaction;
            if (ownTransaction) Uow.Begin();
            try
            {
                int whId = DbValueHelper.ToInt(ExecuteScalar(
                    "INSERT INTO dbo.FVN_Warehouse (SiteCode, Name) OUTPUT INSERTED.WarehouseId VALUES (@site, @n)",
                    SiteParam(), new SqlParameter("@n", SqlDbType.NVarChar, 100) { Value = warehouseName }));

                int rackId = DbValueHelper.ToInt(ExecuteScalar(
                    "INSERT INTO dbo.FVN_Rack (SiteCode, WarehouseId, RackName) OUTPUT INSERTED.RackId VALUES (@site, @w,@r)",
                    SiteParam(), new SqlParameter("@w", SqlDbType.Int) { Value = whId },
                    new SqlParameter("@r", SqlDbType.NVarChar, 100) { Value = rackName }));

                ExecuteNonQuery(
                    "INSERT INTO dbo.FVN_Slot (SiteCode, RackId, SlotNumber, IsOccupied, Capacity, Quantity) VALUES (@site, @rk, 1, 0, @cap, 0)",
                    SiteParam(), new SqlParameter("@rk", SqlDbType.Int) { Value = rackId },
                    new SqlParameter("@cap", SqlDbType.Int) { Value = capacity });

                if (ownTransaction) Uow.Commit();
            }
            catch { if (ownTransaction) Uow.Rollback(); throw; }

            return $"WH : {warehouseName} - Rack : {rackName} - Slot : 1 - Capacity : {capacity}";
        }
        public void UpdateHeader(
        int slotId,
        string itemCode,
        DateTime? importDate,
        int quantity)
        {
            if (slotId <= 0)
                throw new ArgumentException(
                    "SlotId không hợp lệ.",
                    nameof(slotId));

            if (quantity < 0)
                throw new ArgumentException(
                    "Quantity không được âm.",
                    nameof(quantity));

            const string sql = @"
        UPDATE dbo.FVN_Slot
        SET
            ItemCode = @ItemCode,
            ImportDate = @ImportDate,
            Quantity = @Quantity,
            IsOccupied = CASE
                WHEN @Quantity > 0 THEN 1
                ELSE 0
            END
        WHERE SiteCode=@site AND SlotId = @SlotId;";

            int affected = ExecuteNonQuery(
                sql,
                SiteParam(),
                new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100)
                {
                    Value = string.IsNullOrWhiteSpace(itemCode)
                        ? (object)DBNull.Value
                        : itemCode.Trim()
                },
                new SqlParameter("@ImportDate", SqlDbType.DateTime)
                {
                    Value = importDate.HasValue
                        ? (object)importDate.Value
                        : DBNull.Value
                },
                new SqlParameter("@Quantity", SqlDbType.Int)
                {
                    Value = quantity
                },
                new SqlParameter("@SlotId", SqlDbType.Int)
                {
                    Value = slotId
                });

            if (affected == 0)
                throw new InvalidOperationException(
                    $"Không tìm thấy SlotId [{slotId}].");
        }
   
        public int GetSingleSlotIdInRack(string warehouseName, string rackName)
        {
            // Join qua Rack (RackName) — Warehouse chỉ dùng để xác nhận đúng kho ảo,
            // không lọc riêng vì Slot không có cột WarehouseName trực tiếp (whname
            // nằm ở cấp cao hơn theo BulkImportConfig.IsBulkSlot).
            DataTable dt = LoadData(
                "SELECT s.SlotId " +
                "FROM dbo.FVN_Slot s " +
                "INNER JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId = s.RackId " +
                "WHERE s.SiteCode=@site AND r.SiteCode=@site AND r.RackName = @rack",
                SiteParam(), new SqlParameter("@rack", rackName));

            if (dt.Rows.Count != 1)
                return 0; // 0 hoặc >1 dòng đều coi là không xác định được — không đoán bừa

            return Convert.ToInt32(dt.Rows[0]["SlotId"]);
        }
        /// <summary>
        /// Dời toàn bộ các dòng SlotLot đang hoạt động của 1 LOT sang Slot đích bằng đúng 1 câu UPDATE SlotId.
        /// Giữ nguyên SlotLotId + QrData + MaPhieu + TemCode + NgaySX của từng dòng; KHÔNG đọc/ghi lại các
        /// LOT khác trong cả 2 Slot (trước đây GetLots + SaveLots làm mất dữ liệu A0 và còn xoá mất các
        /// dòng thứ 2 trở đi của cùng LOT).
        /// </summary>
        public void MoveLot(int fromSlotId, int toSlotId, string lotNo)
        {
            if (fromSlotId <= 0)
                throw new ArgumentException("SlotId nguồn không hợp lệ.", nameof(fromSlotId));
            if (toSlotId <= 0)
                throw new ArgumentException("SlotId đích không hợp lệ.", nameof(toSlotId));
            if (string.IsNullOrWhiteSpace(lotNo))
                throw new ArgumentException("LotNo không được rỗng.", nameof(lotNo));
            if (fromSlotId == toSlotId)
                throw new ArgumentException("Slot nguồn và đích không được trùng nhau.");

            // Giống pattern GetOrCreateNamedSlot: tự mở transaction nếu chưa có sẵn,
            // để MoveLot dùng độc lập được (không bắt buộc caller phải Uow.Begin() trước).
            bool ownTransaction = !HasTransaction;
            if (ownTransaction) Uow.Begin();
            try
            {
                // Khoá 2 Slot theo THỨ TỰ SlotId tăng dần — 2 luồng dời ngược chiều không còn deadlock.
                LockSlotForUpdate(Math.Min(fromSlotId, toSlotId));
                LockSlotForUpdate(Math.Max(fromSlotId, toSlotId));

                int moved = ExecuteNonQuery(
                    @"UPDATE dbo.FVN_SlotLot
                      SET SlotId = @To
                      WHERE SiteCode=@site AND SlotId = @From AND PhieuStatus = 0 AND LotNo = @LotNo;",
                    SiteParam(), new SqlParameter("@To", SqlDbType.Int) { Value = toSlotId },
                    new SqlParameter("@From", SqlDbType.Int) { Value = fromSlotId },
                    new SqlParameter("@LotNo", SqlDbType.NVarChar, 200) { Value = lotNo.Trim() });

                if (moved <= 0)
                    throw new InvalidOperationException(
                        $"Không tìm thấy LOT [{lotNo}] trong Slot nguồn [{fromSlotId}].");

                RefreshSlotHeader(fromSlotId);
                RefreshSlotHeader(toSlotId);

                if (ownTransaction) Uow.Commit();
            }
            catch
            {
                if (ownTransaction) Uow.Rollback();
                throw;
            }
        }

        // ============================================================
        // TAKE LOT — FIFO, cập nhật TỪNG DÒNG (không SaveLots)
        // ============================================================

        private sealed class TakeCandidate
        {
            public int SlotLotId;
            public LotInfo Lot;
        }

        public List<LotInfo> TakeLotFifo(int slotId, string lotNo, string itemCode, int quantity)
        {
            if (slotId <= 0)
                throw new ArgumentOutOfRangeException(nameof(slotId));
            if (string.IsNullOrWhiteSpace(lotNo))
                throw new ArgumentException("LotNo không được rỗng.", nameof(lotNo));
            if (string.IsNullOrWhiteSpace(itemCode))
                throw new ArgumentException("ItemCode không được rỗng.", nameof(itemCode));
            if (quantity <= 0)
                throw new ArgumentOutOfRangeException(nameof(quantity));

            bool ownTransaction = !HasTransaction;
            if (ownTransaction) Uow.Begin();
            try
            {
                // Khoá các dòng ứng viên (cùng Slot + ItemCode) để 2 luồng không cùng lấy 1 dòng.
                DataTable dt = LoadData(
                    @"SELECT SlotLotId, ItemCode, LotNo, Quantity, TemCode, QrData, MaPhieu, ImportDate
                      FROM dbo.FVN_SlotLot WITH (UPDLOCK, ROWLOCK)
                      WHERE SiteCode=@site AND SlotId = @SlotId AND PhieuStatus = 0 AND Quantity > 0 AND ItemCode = @ItemCode;",
                    SiteParam(), new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId },
                    new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = itemCode.Trim() });

                // So khớp LOT theo khoá tương đương 13/20 ký tự (giữ đúng logic cũ), FIFO theo ImportDate.
                var matched = new List<TakeCandidate>();
                foreach (DataRow row in dt.Rows)
                {
                    var lot = MapLotRow(row, slotId);
                    if (!LotCodeHelper.AreLotKeysEquivalent(lot.LotNo, lotNo)) continue;
                    matched.Add(new TakeCandidate { SlotLotId = Convert.ToInt32(row["SlotLotId"]), Lot = lot });
                }

                matched = matched
                    .OrderBy(x => x.Lot.ImportDate ?? DateTime.MaxValue)
                    .ThenBy(x => x.SlotLotId)
                    .ToList();

                int available = matched.Sum(x => x.Lot.Quantity);
                if (available < quantity)
                    throw new InvalidOperationException(
                        $"LOT [{lotNo}] / Item [{itemCode}] trong Slot {slotId} chỉ còn {available}, không đủ {quantity}.");

                // Phần đã lấy (tách QR theo số lượng nếu lấy một phần) — cùng thuật toán cũ.
                var split = LotNoHelper.SubtractLots(matched.Select(x => x.Lot).ToList(), quantity);

                int remain = quantity;
                int consumedIndex = 0;
                foreach (var cand in matched)
                {
                    if (remain <= 0) break;

                    int take = Math.Min(remain, cand.Lot.Quantity);
                    int affected;

                    if (take == cand.Lot.Quantity)
                    {
                        affected = ExecuteNonQuery(
                            "DELETE FROM dbo.FVN_SlotLot WHERE SiteCode=@site AND SlotLotId = @Id AND Quantity = @Q;",
                            SiteParam(), new SqlParameter("@Id", SqlDbType.Int) { Value = cand.SlotLotId },
                            new SqlParameter("@Q", SqlDbType.Int) { Value = take });
                    }
                    else
                    {
                        affected = ExecuteNonQuery(
                            "UPDATE dbo.FVN_SlotLot SET Quantity = Quantity - @Q WHERE SiteCode=@site AND SlotLotId = @Id AND Quantity >= @Q;",
                            SiteParam(), new SqlParameter("@Id", SqlDbType.Int) { Value = cand.SlotLotId },
                            new SqlParameter("@Q", SqlDbType.Int) { Value = take });
                    }

                    if (affected != 1)
                        throw new InvalidOperationException(
                            $"SlotLot {cand.SlotLotId} đã thay đổi trong lúc lấy hàng. Vui lòng thử lại.");

                    // SubtractLots không copy ItemCode/ImportDate — bổ sung từ dòng gốc.
                    if (consumedIndex < split.ExportLots.Count)
                    {
                        var exported = split.ExportLots[consumedIndex];
                        exported.ItemCode = cand.Lot.ItemCode;
                        exported.ImportDate = cand.Lot.ImportDate;
                        exported.SlotVatLyId = slotId;
                    }
                    consumedIndex++;
                    remain -= take;
                }

                RefreshSlotHeader(slotId);

                if (ownTransaction) Uow.Commit();
                return split.ExportLots;
            }
            catch
            {
                if (ownTransaction) Uow.Rollback();
                throw;
            }
        }

        /// <summary>Map 1 dòng SlotLot → LotInfo (QRInfo parse từ QrData, fallback dựng từ cột) — cùng quy ước GetLots.</summary>
        private static LotInfo MapLotRow(DataRow row, int slotId)
        {
            string lotNo = row["LotNo"] == DBNull.Value ? "" : row["LotNo"].ToString();
            string itemCode = row["ItemCode"] == DBNull.Value ? null : row["ItemCode"].ToString();
            int quantity = Convert.ToInt32(row["Quantity"]);
            string temCode = row["TemCode"] == DBNull.Value ? "" : row["TemCode"].ToString();
            string qrData = row["QrData"] == DBNull.Value ? "" : row["QrData"].ToString();
            DateTime? importDate = row["ImportDate"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(row["ImportDate"]);

            QRCodeInfo qrInfo = null;
            if (!string.IsNullOrWhiteSpace(qrData))
            {
                try { qrInfo = QRCodeParser.ParseQRCode(qrData); }
                catch (FormatException) { qrInfo = null; }
            }

            if (qrInfo == null)
            {
                qrInfo = new QRCodeInfo
                {
                    LotNo = lotNo,
                    ItemCode = itemCode ?? "",
                    Quantity = quantity,
                    MaPhieu = row["MaPhieu"] == DBNull.Value ? "" : row["MaPhieu"].ToString(),
                    ImportDate = importDate,
                    RawQr = qrData
                };
            }
            else
            {
                qrInfo.Quantity = quantity;
                qrInfo.ImportDate = importDate;
            }

            return new LotInfo
            {
                SlotVatLyId = slotId,
                ItemCode = itemCode,
                LotNo = lotNo,
                Quantity = quantity,
                TemCode = temCode,
                RawQr = qrData,
                QRInfo = qrInfo,
                ImportDate = importDate
            };
        }

        public DataTable GetOccupiedSlotsForLookup() => LoadData(@"
    SELECT s.SlotNumber, w.Name WhName, r.RackName,
           s.ItemCode, s.TemCode, s.LotNo, s.ImportDate
    FROM dbo.FVN_Slot s
    JOIN dbo.FVN_Rack r ON s.RackId = r.RackId
    JOIN dbo.FVN_Warehouse w ON r.WarehouseId = w.WarehouseId
    WHERE s.SiteCode=@site AND r.SiteCode=@site AND w.SiteCode=@site
      AND s.IsOccupied = 1", SiteParam());
    }
}
