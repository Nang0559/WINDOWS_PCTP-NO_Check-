using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.KhoVatLy.Kho.Models;
using PCTP.Common;
using PCTP.Shared.Common;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

// This legacy application project targets C# 7.3; its null-returning repository contracts
// are intentionally consumed by the nullable-enabled integration harness.
#pragma warning disable CS8625, CS8600, CS8601, CS8603

namespace PCTP.Modules.KhoVatLy.Repositories
{
    public sealed class BulkStockSlotRepository : SqlRepositoryBase, IBulkStockSlotRepository, IStockSlotRepository, IStockSlotAreaResolver
    {
        private readonly string _movementGuardTable = string.Empty;
        private readonly bool _useQcTempTables;
        private readonly string _qcTablePrefix = string.Empty;

        private readonly ISiteContext _site;

        public BulkStockSlotRepository(PhieuSqlExecutor db, IUnitOfWork uow, string movementGuardTable = "dbo.PCTPStockMovementGuard", bool useQcTempTables = false, string qcTablePrefix = null, ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
            _useQcTempTables = useQcTempTables;
            if (!string.IsNullOrWhiteSpace(qcTablePrefix) &&
                !System.Text.RegularExpressions.Regex.IsMatch(qcTablePrefix, @"^##PCTP_QC_[A-Fa-f0-9]{32}_$"))
                throw new ArgumentException("QC table prefix must be a unique ##PCTP_QC_<32-hex>_ prefix.", nameof(qcTablePrefix));
            if (!string.IsNullOrWhiteSpace(qcTablePrefix) && !useQcTempTables)
                throw new ArgumentException("QC table prefix is valid only when useQcTempTables is enabled.", nameof(qcTablePrefix));
            _qcTablePrefix = qcTablePrefix ?? string.Empty;
            if (string.Equals(movementGuardTable, "dbo.PCTPStockMovementGuard", StringComparison.OrdinalIgnoreCase)
                || string.Equals(movementGuardTable, "#PCTPStockMovementGuard", StringComparison.OrdinalIgnoreCase))
                _movementGuardTable = movementGuardTable;
            else if (System.Text.RegularExpressions.Regex.IsMatch(
                movementGuardTable ?? string.Empty,
                @"^##PCTPStockMovementGuard_[A-Fa-f0-9]{32}$"))
                _movementGuardTable = movementGuardTable;
            else
                throw new ArgumentException("Movement guard table must be dbo.PCTPStockMovementGuard or a QC temporary table.", nameof(movementGuardTable));
        }

        // SQL integration runs the real repository against session-local fixtures. This flag is
        // opt-in and leaves every production query/table name unchanged by default.
        private string RewriteTableNames(string sql)
        {
            if (!_useQcTempTables || string.IsNullOrEmpty(sql)) return sql;
            return System.Text.RegularExpressions.Regex.Replace(
                sql,
                @"(?<![@#\w])(?:FVN_)?(Warehouse|Rack|SlotLot|Slot)\b",
                match => (string.IsNullOrEmpty(_qcTablePrefix) ? "#" : _qcTablePrefix) + match.Groups[1].Value,
                System.Text.RegularExpressions.RegexOptions.IgnoreCase);
        }

        private new DataTable LoadData(string sql, params SqlParameter[] parameters)
            => base.LoadData(RewriteTableNames(sql), parameters);

        private new object ExecuteScalar(string sql, params SqlParameter[] parameters)
            => base.ExecuteScalar(RewriteTableNames(sql), parameters);

        private new int ExecuteNonQuery(string sql, params SqlParameter[] parameters)
            => base.ExecuteNonQuery(RewriteTableNames(sql), parameters);

        public int GetOrCreateVirtualSlotId(string warehouseName, string rackName, int capacity)
        {
            if (!HasTransaction)
                throw new InvalidOperationException("GetOrCreateVirtualSlotId phải chạy trong transaction (Uow.Begin() trước).");

            string resource = $"BULK_SLOT_{warehouseName}_{rackName}";
            object lockResult = ExecuteScalar(
                @"DECLARE @res INT;
              EXEC @res = sp_getapplock
                    @Resource = @Resource,
                    @LockMode = 'Exclusive',
                    @LockOwner = 'Transaction',
                    @LockTimeout = 10000;
              SELECT @res;",
                new SqlParameter("@Resource", resource));

            int lockCode = lockResult == null || lockResult == DBNull.Value ? -999 : Convert.ToInt32(lockResult);
            if (lockCode < 0)
                throw new InvalidOperationException($"Không lấy được khoá tạo Slot ảo A0 (mã lỗi {lockCode}). Thử lại sau.");

            DataTable existing = LoadData(
                @"SELECT TOP 1 s.SlotId, s.Capacity
              FROM Slot s
              JOIN Rack r ON r.RackId = s.RackId
              JOIN Warehouse w ON w.WarehouseId = r.WarehouseId
              WHERE w.Name = @wh AND r.RackName = @rack",
                new SqlParameter("@wh", warehouseName),
                new SqlParameter("@rack", rackName));

            if (existing.Rows.Count > 0)
                return Convert.ToInt32(existing.Rows[0]["SlotId"]);

            int whId = Convert.ToInt32(ExecuteScalar(
                "INSERT INTO Warehouse (Name) OUTPUT INSERTED.WarehouseId VALUES (@n)",
                new SqlParameter("@n", warehouseName)));
            int rackId = Convert.ToInt32(ExecuteScalar(
                "INSERT INTO Rack (WarehouseId, RackName) OUTPUT INSERTED.RackId VALUES (@w,@r)",
                new SqlParameter("@w", whId), new SqlParameter("@r", rackName)));
            return Convert.ToInt32(ExecuteScalar(
                @"INSERT INTO Slot (RackId, SlotNumber, IsOccupied, Capacity, Quantity)
              OUTPUT INSERTED.SlotId
              VALUES (@rk, 1, 0, @cap, 0)",
                new SqlParameter("@rk", rackId), new SqlParameter("@cap", capacity)));
        }

        public void LockSlotForUpdate(int slotId)
        {
            if (!HasTransaction)
                throw new InvalidOperationException("LockSlotForUpdate phải chạy trong transaction (Uow.Begin() trước).");
            ExecuteScalar("SELECT SlotId FROM Slot WITH (UPDLOCK, ROWLOCK) WHERE SlotId = @SlotId", new SqlParameter("@SlotId", slotId));
        }

        public List<LotInfo> GetLots(int slotId)
        {
            DataTable dt = LoadData(
                @"SELECT ItemCode, LotNo, Quantity, TemCode, QrData, MaPhieu, ImportDate
              FROM SlotLot WHERE SlotId = @SlotId AND PhieuStatus = 0 ORDER BY LotNo",
                new SqlParameter("@SlotId", slotId));

            var lots = new List<LotInfo>();
            foreach (DataRow row in dt.Rows)
            {
                string lotNo = row["LotNo"] == DBNull.Value ? string.Empty : row["LotNo"].ToString() ?? string.Empty;
                int quantity = Convert.ToInt32(row["Quantity"]);
                string temCode = row["TemCode"] == DBNull.Value ? string.Empty : row["TemCode"].ToString() ?? string.Empty;
                string qrData = row["QrData"] == DBNull.Value ? string.Empty : row["QrData"].ToString() ?? string.Empty;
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
                        ItemCode = row["ItemCode"] == DBNull.Value ? string.Empty : row["ItemCode"].ToString() ?? string.Empty,
                        Quantity = quantity,
                        MaPhieu = row["MaPhieu"] == DBNull.Value ? "" : row["MaPhieu"].ToString(),
                        ImportDate = row["ImportDate"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(row["ImportDate"]),
                        RawQr = qrData
                    };
                }
                else qrInfo.Quantity = quantity;

                lots.Add(new LotInfo
                {
                    LotNo = lotNo,
                    Quantity = quantity,
                    TemCode = temCode,
                    RawQr = qrData,
                    QRInfo = qrInfo,
                    ItemCode = row["ItemCode"] == DBNull.Value ? "" : row["ItemCode"].ToString()
                });
            }
            return lots;
        }

        public List<BulkSlotLotLocation> FindSlotLotsByLot(string lotNo, int excludeSlotId)
        {
            if (string.IsNullOrWhiteSpace(lotNo)) return new List<BulkSlotLotLocation>();
            if (!HasTransaction)
                throw new InvalidOperationException("FindSlotLotsByLot phải chạy trong transaction.");

            DataTable dt = LoadData(
                @"SELECT SlotId, ItemCode, SUM(Quantity) AS Qty, MIN(ImportDate) AS FirstImport
                  FROM SlotLot WITH (UPDLOCK, ROWLOCK)
                  WHERE PhieuStatus = 0 AND Quantity > 0 AND SlotId <> @ex
                    AND " + LotCodeHelper.BuildLotMatchSql("LotNo", "@lot") + @"
                  GROUP BY SlotId, ItemCode
                  ORDER BY MIN(ImportDate) ASC, SlotId ASC",
                new SqlParameter("@ex", excludeSlotId),
                new SqlParameter("@lot", lotNo.Trim()));

            var list = new List<BulkSlotLotLocation>();
            foreach (DataRow r in dt.Rows)
            {
                string item = r["ItemCode"] == DBNull.Value ? string.Empty : r["ItemCode"].ToString() ?? string.Empty;
                if (string.IsNullOrWhiteSpace(item)) continue;
                list.Add(new BulkSlotLotLocation
                {
                    SlotId = Convert.ToInt32(r["SlotId"]),
                    ItemCode = item.Trim(),
                    Quantity = Convert.ToInt32(r["Qty"])
                });
            }
            return list;
        }

        // ================================================================
        // IStockSlotRepository — central KhoCore mutation boundary
        // ================================================================

        public int GetLotQuantity(int slotLotId)
            => Convert.ToInt32(ExecuteScalar("SELECT ISNULL(Quantity,0) FROM SlotLot WHERE SlotLotId=@id", new SqlParameter("@id", slotLotId)) ?? 0);

        public byte GetPhieuStatus(int slotLotId)
        {
            object value = ExecuteScalar("SELECT PhieuStatus FROM SlotLot WHERE SlotLotId=@id", new SqlParameter("@id", slotLotId));
            return value == null || value == DBNull.Value ? (byte)255 : Convert.ToByte(value);
        }

        public StockSlotLot GetLotDetails(int slotLotId)
        {
            DataTable dt = LoadData(
                @"SELECT LotNo, ItemCode, Quantity, TemCode, QrData, ImportDate, NgaySX, SoPhieuTong, MaPhieu, ParentSoPhieu, PhieuStatus FROM SlotLot WHERE SlotLotId=@id",
                new SqlParameter("@id", slotLotId));
            if (dt.Rows.Count == 0) return null;
            DataRow r = dt.Rows[0];
            return new StockSlotLot
            {
                LotNo = Convert.ToString(r["LotNo"]),
                ItemCode = Convert.ToString(r["ItemCode"]),
                Quantity = Convert.ToInt32(r["Quantity"]),
                TemCode = r["TemCode"] == DBNull.Value ? null : Convert.ToString(r["TemCode"]),
                RawQr = r["QrData"] == DBNull.Value ? null : Convert.ToString(r["QrData"]),
                ImportDate = r["ImportDate"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(r["ImportDate"]),
                NgaySX = r["NgaySX"] == DBNull.Value ? null : Convert.ToString(r["NgaySX"]),
                SoPhieuTong = r["SoPhieuTong"] == DBNull.Value ? null : Convert.ToString(r["SoPhieuTong"]),
                MaPhieu = r["MaPhieu"] == DBNull.Value ? null : Convert.ToString(r["MaPhieu"]),
                ParentSoPhieu = r["ParentSoPhieu"] == DBNull.Value ? null : Convert.ToString(r["ParentSoPhieu"]),
                PhieuStatus = r["PhieuStatus"] == DBNull.Value ? (byte)255 : Convert.ToByte(r["PhieuStatus"])
            };
        }

        public string GetLotNo(int slotLotId)
            => Convert.ToString(ExecuteScalar("SELECT LotNo FROM SlotLot WHERE SlotLotId=@id", new SqlParameter("@id", slotLotId)));

        public string GetItemCode(int slotLotId)
            => Convert.ToString(ExecuteScalar("SELECT ItemCode FROM SlotLot WHERE SlotLotId=@id", new SqlParameter("@id", slotLotId)));

        public string GetAreaCodeBySlotId(int slotId)
        {
            if (slotId <= 0) return null;
            DataTable dt = LoadData(
                @"SELECT TOP 1 w.Name AS WarehouseName, w.AreaCode
                  FROM Slot s
                  INNER JOIN Rack r ON r.RackId = s.RackId
                  INNER JOIN Warehouse w ON w.WarehouseId = r.WarehouseId
                  WHERE s.SlotId = @slotId",
                new SqlParameter("@slotId", slotId));
            if (dt.Rows.Count == 0) return null;
            // A0 xác định khu vực theo tên Kho; Kho thường theo dbo.Warehouse.AreaCode (NULL = chưa gán).
            string byName = BulkImportConfig.AreaOfWarehouse(Convert.ToString(dt.Rows[0]["WarehouseName"]));
            if (byName != null) return byName;
            object area = dt.Rows[0]["AreaCode"];
            return area == DBNull.Value ? null : WarehouseAreaCodes.Normalize(Convert.ToString(area));
        }

        public string GetWarehouseNameBySlotId(int slotId)
        {
            if (slotId <= 0) return null;

            object value = ExecuteScalar(
                @"SELECT w.Name
                  FROM Slot s
                  INNER JOIN Rack r ON r.RackId = s.RackId
                  INNER JOIN Warehouse w ON w.WarehouseId = r.WarehouseId
                  WHERE s.SlotId = @slotId",
                new SqlParameter("@slotId", slotId));

            return value == null || value == DBNull.Value
                ? null
                : Convert.ToString(value);
        }

        public int? GetSlotId(int slotLotId)
        {
            object value = ExecuteScalar("SELECT SlotId FROM SlotLot WHERE SlotLotId=@id", new SqlParameter("@id", slotLotId));
            return value == null || value == DBNull.Value ? (int?)null : Convert.ToInt32(value);
        }

        public void DecreaseLotQuantity(int slotLotId, int quantity)
        {
            if (quantity <= 0) throw new ArgumentOutOfRangeException(nameof(quantity));
            int affected = ExecuteNonQuery(
                "UPDATE SlotLot SET Quantity = Quantity - @q WHERE SlotLotId=@id AND Quantity >= @q",
                new SqlParameter("@q", quantity), new SqlParameter("@id", slotLotId));
            if (affected != 1) throw new InvalidOperationException($"SlotLot {slotLotId} không đủ tồn hoặc đã thay đổi.");
            UpdateSlotHeader(slotLotId);
        }

        public void AddQuantity(int slotId, int quantity, string itemCode)
        {
            if (quantity <= 0) throw new ArgumentOutOfRangeException(nameof(quantity));
            ExecuteNonQuery(
                "UPDATE Slot SET Quantity = ISNULL(Quantity,0) + @q, IsOccupied = 1 WHERE SlotId=@id",
                new SqlParameter("@q", quantity), new SqlParameter("@id", slotId));
        }

        public bool TryRegisterMovement(string referenceType, string referenceId, string qrData, string temCode, bool checkExistingQr)
        {
            if (!HasTransaction)
                throw new InvalidOperationException("TryRegisterMovement phải chạy trong cùng UnitOfWork transaction với thao tác tồn kho.");

            bool hasType = !string.IsNullOrWhiteSpace(referenceType);
            bool hasId = !string.IsNullOrWhiteSpace(referenceId);
            if (hasType != hasId)
                throw new ArgumentException("ReferenceType và ReferenceId phải cùng được cung cấp hoặc cùng để trống.");

            string qr = string.IsNullOrWhiteSpace(qrData) ? null : qrData.Trim();
            string tem = string.IsNullOrWhiteSpace(temCode) ? null : temCode.Trim();
            if (!hasType && qr == null && tem == null)
                return true;

            if (checkExistingQr && (qr != null || tem != null))
            {
                object existing = ExecuteScalar(@"
SELECT TOP (1) 1
FROM SlotLot WITH (UPDLOCK, HOLDLOCK)
WHERE (@qr IS NOT NULL AND QrData = @qr)
   OR (@tem IS NOT NULL AND TemCode = @tem);",
                    new SqlParameter("@qr", (object)qr ?? DBNull.Value),
                    new SqlParameter("@tem", (object)tem ?? DBNull.Value));
                if (existing != null && existing != DBNull.Value)
                    return false;
            }

            try
            {
                ExecuteNonQuery($@"
INSERT INTO {_movementGuardTable}
    (ReferenceType, ReferenceId, QrHash, TemHash, CreatedAt)
VALUES
    (@referenceType, @referenceId,
     CASE WHEN @qr IS NULL THEN NULL ELSE HASHBYTES('SHA2_256', CONVERT(varbinary(max), @qr)) END,
     CASE WHEN @tem IS NULL THEN NULL ELSE HASHBYTES('SHA2_256', CONVERT(varbinary(max), @tem)) END,
     SYSUTCDATETIME());",
                    new SqlParameter("@referenceType", hasType ? (object)referenceType.Trim() : DBNull.Value),
                    new SqlParameter("@referenceId", hasId ? (object)referenceId.Trim() : DBNull.Value),
                    new SqlParameter("@qr", (object)qr ?? DBNull.Value),
                    new SqlParameter("@tem", (object)tem ?? DBNull.Value));
                return true;
            }
            catch (SqlException ex) when (ex.Number == 2601 || ex.Number == 2627)
            {
                return false;
            }
        }

        public void AddLot(int slotId, StockSlotLot lot)
        {
            if (lot == null) throw new ArgumentNullException(nameof(lot));
            if (string.IsNullOrWhiteSpace(lot.LotNo)) throw new ArgumentException("LotNo không được rỗng.", nameof(lot));
            if (lot.Quantity <= 0) throw new ArgumentOutOfRangeException(nameof(lot.Quantity));
            if (!HasTransaction) throw new InvalidOperationException("AddLot phải chạy trong transaction để SlotLot và Slot header được cập nhật nguyên tử.");

            // H-05: bảng thật phải có đủ cột khóa SiteCode + MaterialLotId (trim 430 dựa vào đó).
            // Fixture QC (#SlotLot) không có hai cột này nên giữ câu lệnh cũ.
            string keyColumns = _useQcTempTables ? string.Empty : "SiteCode, MaterialLotId, ";
            string keyValues = _useQcTempTables ? string.Empty : "@site, dbo.ufn_FVN_ResolveMaterialLotId(@site, @item, @lot, 1), ";
            var parameters = new List<SqlParameter>
            {
                new SqlParameter("@slot", slotId),
                new SqlParameter("@item", SqlDbType.NVarChar, 100) { Value = (object)lot.ItemCode?.Trim() ?? DBNull.Value },
                new SqlParameter("@lot", SqlDbType.NVarChar, 200) { Value = lot.LotNo.Trim() },
                new SqlParameter("@q", lot.Quantity),
                new SqlParameter("@tem", (object)lot.TemCode ?? DBNull.Value),
                new SqlParameter("@qr", (object)lot.RawQr ?? DBNull.Value),
                new SqlParameter("@date", (object)(lot.ImportDate ?? DateTime.Now)),
                new SqlParameter("@ngaySx", (object)lot.NgaySX ?? DBNull.Value),
                new SqlParameter("@soPhieuTong", (object)lot.SoPhieuTong ?? DBNull.Value),
                new SqlParameter("@maPhieu", (object)lot.MaPhieu ?? DBNull.Value),
                new SqlParameter("@parentSoPhieu", (object)lot.ParentSoPhieu ?? DBNull.Value),
                new SqlParameter("@status", SqlDbType.TinyInt) { Value = lot.PhieuStatus }
            };
            if (!_useQcTempTables)
            {
                if (string.IsNullOrWhiteSpace(_site.SiteCode))
                    throw new InvalidOperationException("Chưa cấu hình SiteCode; không ghi SlotLot.");
                parameters.Add(new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode });
            }

            ExecuteNonQuery(
                "INSERT INTO SlotLot (" + keyColumns + @"SlotId, ItemCode, LotNo, Quantity, TemCode, QrData, ImportDate, CreatedDate,
                   NgaySX, SoPhieuTong, MaPhieu, ParentSoPhieu, PhieuStatus)
                  VALUES (" + keyValues + @"@slot,@item,@lot,@q,@tem,@qr,@date,GETDATE(),
                   @ngaySx,@soPhieuTong,@maPhieu,@parentSoPhieu,@status)",
                parameters.ToArray());
            UpdateSlotHeaderBySlotId(slotId);
        }

        public StockSlotTakeResult TakeLot(int slotId, string lotNo, string itemCode, int quantity)
        {
            if (slotId <= 0) throw new ArgumentOutOfRangeException(nameof(slotId));
            if (string.IsNullOrWhiteSpace(lotNo)) throw new ArgumentException("LotNo không được rỗng.", nameof(lotNo));
            if (string.IsNullOrWhiteSpace(itemCode)) throw new ArgumentException("ItemCode không được rỗng.", nameof(itemCode));
            if (quantity <= 0) throw new ArgumentOutOfRangeException(nameof(quantity));
            if (!HasTransaction) throw new InvalidOperationException("TakeLot phải chạy trong transaction.");

            DataTable rows = LoadData(
                @"SELECT SlotLotId, LotNo, ItemCode, Quantity, TemCode, QrData, ImportDate
                  FROM SlotLot WITH (UPDLOCK, ROWLOCK)
                  WHERE SlotId=@slot AND PhieuStatus=0 AND Quantity>0
                    AND " + LotCodeHelper.BuildLotMatchSql("LotNo", "@lot") + @" AND ItemCode=@item
                  ORDER BY ImportDate ASC, SlotLotId ASC",
                new SqlParameter("@slot", slotId),
                new SqlParameter("@lot", lotNo),
                new SqlParameter("@item", itemCode));

            int remain = quantity;
            var exports = new List<StockSlotLot>();
            foreach (DataRow row in rows.Rows)
            {
                if (remain <= 0) break;
                int id = Convert.ToInt32(row["SlotLotId"]);
                int available = Convert.ToInt32(row["Quantity"]);
                int take = Math.Min(remain, available);

                int affected = ExecuteNonQuery(
                    "UPDATE SlotLot SET Quantity = Quantity - @q WHERE SlotLotId=@id AND Quantity >= @q",
                    new SqlParameter("@q", take), new SqlParameter("@id", id));
                if (affected != 1)
                    throw new InvalidOperationException($"SlotLot {id} đã thay đổi trong lúc Pick.");

                exports.Add(new StockSlotLot
                {
                    LotNo = row["LotNo"].ToString() ?? string.Empty,
                    ItemCode = row["ItemCode"].ToString() ?? string.Empty,
                    Quantity = take,
                    TemCode = row["TemCode"] == DBNull.Value ? null : row["TemCode"].ToString(),
                    RawQr = row["QrData"] == DBNull.Value ? null : row["QrData"].ToString(),
                    ImportDate = row["ImportDate"] == DBNull.Value ? (DateTime?)null : Convert.ToDateTime(row["ImportDate"])
                });
                remain -= take;
            }

            if (remain > 0)
                throw new InvalidOperationException($"LOT [{lotNo}] / Item [{itemCode}] trong Slot {slotId} không đủ {quantity}.");

            UpdateSlotHeaderBySlotId(slotId);
            return new StockSlotTakeResult { Quantity = quantity, ExportLots = exports };
        }

        private void UpdateSlotHeader(int slotLotId)
        {
            object slot = ExecuteScalar("SELECT SlotId FROM SlotLot WHERE SlotLotId=@id", new SqlParameter("@id", slotLotId));
            if (slot != null && slot != DBNull.Value)
                UpdateSlotHeaderBySlotId(Convert.ToInt32(slot));
        }

        private void UpdateSlotHeaderBySlotId(int slotId)
        {
            ExecuteNonQuery(
                @"UPDATE s
                  SET s.Quantity = ISNULL(x.TotalQty,0),
                      s.IsOccupied = CASE WHEN ISNULL(x.TotalQty,0) > 0 THEN 1 ELSE 0 END
                  FROM Slot s
                  OUTER APPLY (SELECT SUM(Quantity) AS TotalQty FROM SlotLot WHERE SlotId=@slot AND PhieuStatus = 0) x
                  WHERE s.SlotId=@slot",
                new SqlParameter("@slot", slotId));
        }

        /// <summary>
        /// Reconciles the MES ledger quantity (via vw_FVN_FgLotRegister.SLCONLAI) and all active SlotLot rows
        /// for one ItemCode + LOT to an exact target in the caller-owned transaction.
        /// Every SlotLot change is paired with one ADJUST_IN/ADJUST_OUT on the MES ledger at the same slot,
        /// posted BEFORE the SlotLot change, idempotent by RequestId. STOCKTP.SLCONLAI is never written.
        /// If ledger total != SlotLot total the request is rejected: the ledger cannot say which slot owns the difference.
        /// Existing inbound rows are consumed FIFO; increases create a separate adjustment row.
        /// </summary>
        public void AdjustLotToTarget(string itemCode, string lotNo, int targetQuantity,
            int? destinationSlotId, string reason, string actor, Guid requestId)
        {
            if (string.IsNullOrWhiteSpace(itemCode)) throw new ArgumentException("ItemCode không được rỗng.", nameof(itemCode));
            if (string.IsNullOrWhiteSpace(lotNo)) throw new ArgumentException("LOT không được rỗng.", nameof(lotNo));
            if (targetQuantity < 0) throw new ArgumentOutOfRangeException(nameof(targetQuantity));
            if (string.IsNullOrWhiteSpace(reason)) throw new ArgumentException("Phải nhập lý do điều chỉnh.", nameof(reason));
            if (requestId == Guid.Empty) throw new ArgumentException("RequestId không hợp lệ.", nameof(requestId));
            if (!HasTransaction) throw new InvalidOperationException("Điều chỉnh LOT phải chạy trong UnitOfWork transaction.");

            string item = itemCode.Trim();
            string lot = lotNo.Trim();
            string user = string.IsNullOrWhiteSpace(actor) ? Environment.UserName : actor.Trim();

            DataTable stockRows = LoadData(
                @"SELECT PART, ISNULL(SLCONLAI,0) AS SLCONLAI, SiteCode, MaterialLotId
                  FROM MES.vw_FVN_FgLotRegister
                  WHERE LTRIM(RTRIM(LOT))=@lot",
                new SqlParameter("@lot", lot));
            if (stockRows.Rows.Count != 1)
                throw new InvalidOperationException("vw_FVN_FgLotRegister phải có đúng một dòng cho LOT [" + lot + "], hiện có " + stockRows.Rows.Count + ".");
            if (stockRows.Rows[0]["MaterialLotId"] == DBNull.Value)
                throw new InvalidOperationException("LOT [" + lot + "] chưa có MES MaterialLotId; không thể điều chỉnh trên sổ cái.");
            long materialLotId = Convert.ToInt64(stockRows.Rows[0]["MaterialLotId"]);
            string ledgerSite = Convert.ToString(stockRows.Rows[0]["SiteCode"])?.Trim() ?? string.Empty;
            string storedItem = Convert.ToString(stockRows.Rows[0]["PART"])?.Trim() ?? string.Empty;
            if (!string.Equals(storedItem, item, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("ItemCode không khớp LOT trên sổ cái; từ chối điều chỉnh chéo mã hàng.");
            int stockBefore = Convert.ToInt32(stockRows.Rows[0]["SLCONLAI"]);

            object duplicate = ExecuteScalar(
                "SELECT COUNT(1) FROM dbo.PCTPStockLotAdjustmentHistory WITH (UPDLOCK,HOLDLOCK) WHERE RequestId=@id",
                new SqlParameter("@id", requestId));
            if (Convert.ToInt32(duplicate) > 0)
                throw new InvalidOperationException("RequestId này đã được xử lý; không chạy lặp lại.");

            object invalidIdentityRows = ExecuteScalar(
                @"SELECT COUNT(1) FROM SlotLot WITH (UPDLOCK,HOLDLOCK)
                  WHERE PhieuStatus=0 AND Quantity>0
                    AND " + LotCodeHelper.BuildLotMatchSql("LotNo", "@lot") + @"
                    AND (ItemCode IS NULL OR UPPER(LTRIM(RTRIM(ItemCode)))<>UPPER(@item))",
                new SqlParameter("@lot", lot), new SqlParameter("@item", item));
            if (Convert.ToInt32(invalidIdentityRows) > 0)
                throw new InvalidOperationException("Có SlotLot của LOT này thiếu ItemCode hoặc thuộc mã hàng khác; từ chối điều chỉnh.");

            List<BulkSlotLotLocation> locations = FindSlotLotsByLot(lot, -1);
            foreach (BulkSlotLotLocation location in locations)
                if (!string.Equals(location.ItemCode, item, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("LOT đang xuất hiện với ItemCode khác tại Slot " + location.SlotId + ".");
            int slotBefore = locations.Sum(x => x.Quantity);
            if (stockBefore != slotBefore)
                throw new InvalidOperationException(
                    "Tồn sổ cái MES (" + stockBefore + ") khác tổng SlotLot (" + slotBefore + ") của LOT [" + lot + "]. " +
                    "Sổ cái không cho biết phần chênh thuộc slot nào nên không tự điều chỉnh; hãy đối soát vị trí trước.");
            int slotDelta = targetQuantity - slotBefore;
            int? actualDestination = null;

            if (slotDelta < 0)
            {
                int remaining = -slotDelta;
                foreach (BulkSlotLotLocation location in locations)
                {
                    if (remaining == 0) break;
                    int take = Math.Min(remaining, location.Quantity);
                    LockSlotForUpdate(location.SlotId);
                    PostAdjustLedger(ledgerSite, item, materialLotId, "ADJUST_OUT", take, location.SlotId, null, requestId, user);
                    TakeLot(location.SlotId, lot, item, take);
                    remaining -= take;
                }
                if (remaining != 0)
                    throw new InvalidOperationException("Không thể giảm đủ SlotLot theo FIFO; rollback toàn bộ.");
            }
            else if (slotDelta > 0)
            {
                bool useDefaultA0 = !destinationSlotId.HasValue || destinationSlotId.Value <= 0;
                int targetSlot = useDefaultA0
                    ? GetOrCreateVirtualSlotId("KHO_AO_NHAP_LOAT", "RACK_AO", 999999999)
                    : destinationSlotId.Value;
                LockSlotForUpdate(targetSlot);

                DataTable slotInfo = LoadData(
                    @"SELECT s.Capacity, ISNULL(x.TotalQty,0) AS CurrentQty,
                             ISNULL(x.OtherItemCount,0) AS OtherItemCount
                      FROM Slot s WITH (UPDLOCK,ROWLOCK)
                      OUTER APPLY (
                          SELECT SUM(Quantity) AS TotalQty,
                                 COUNT(DISTINCT CASE WHEN UPPER(LTRIM(RTRIM(ItemCode)))<>UPPER(@item) THEN ItemCode END) AS OtherItemCount
                          FROM SlotLot WHERE SlotId=s.SlotId AND PhieuStatus=0 AND Quantity>0
                      ) x WHERE s.SlotId=@slot",
                    new SqlParameter("@item", item), new SqlParameter("@slot", targetSlot));
                if (slotInfo.Rows.Count != 1) throw new InvalidOperationException("Không tìm thấy Slot đích " + targetSlot + ".");
                int capacity = Convert.ToInt32(slotInfo.Rows[0]["Capacity"]);
                int current = Convert.ToInt32(slotInfo.Rows[0]["CurrentQty"]);
                // A0 is the shared virtual bulk slot and intentionally contains many ItemCodes.
                // A manually selected physical Slot remains single-item.
                if (!useDefaultA0 && Convert.ToInt32(slotInfo.Rows[0]["OtherItemCount"]) > 0)
                    throw new InvalidOperationException("Slot đích đang chứa mã hàng khác.");
                if ((long)current + slotDelta > capacity)
                    throw new InvalidOperationException("Slot đích không đủ sức chứa.");
                PostAdjustLedger(ledgerSite, item, materialLotId, "ADJUST_IN", slotDelta, null, targetSlot, requestId, user);
                AddLot(targetSlot, new StockSlotLot {
                    LotNo = lot, ItemCode = item, Quantity = slotDelta,
                    TemCode = null, RawQr = null, ImportDate = DateTime.Now, PhieuStatus = 0
                });
                actualDestination = targetSlot;
            }

            int stockDelta = targetQuantity - stockBefore;

            int slotAfter = Convert.ToInt32(ExecuteScalar(
                @"SELECT ISNULL(SUM(Quantity),0) FROM SlotLot WITH (UPDLOCK,HOLDLOCK)
                  WHERE PhieuStatus=0 AND Quantity>0 AND " + LotCodeHelper.BuildLotMatchSql("LotNo", "@lot") + @"
                    AND UPPER(LTRIM(RTRIM(ItemCode)))=UPPER(@item)",
                new SqlParameter("@lot", lot), new SqlParameter("@item", item)));
            int stockAfter = Convert.ToInt32(ExecuteScalar(
                @"SELECT ISNULL(SLCONLAI,0) FROM MES.vw_FVN_FgLotRegister
                  WHERE LTRIM(RTRIM(LOT))=@lot AND UPPER(LTRIM(RTRIM(PART)))=UPPER(@item)",
                new SqlParameter("@lot", lot), new SqlParameter("@item", item)));
            if (stockAfter != targetQuantity || slotAfter != targetQuantity)
                throw new InvalidOperationException("Invariant không đạt: MES ledger=" + stockAfter + ", SlotLot=" + slotAfter + ", target=" + targetQuantity + ".");

            ExecuteNonQuery(
                @"INSERT INTO dbo.PCTPStockLotAdjustmentHistory
                    (RequestId,ItemCode,LotNo,StockBefore,StockAfter,SlotBefore,SlotAfter,
                     StockDelta,SlotDelta,DestinationSlotId,Reason,Actor,CreatedAt)
                  VALUES (@id,@item,@lot,@sb,@sa,@lb,@la,@sd,@ld,@dest,@reason,@actor,SYSUTCDATETIME())",
                new SqlParameter("@id", requestId), new SqlParameter("@item", item), new SqlParameter("@lot", lot),
                new SqlParameter("@sb", stockBefore), new SqlParameter("@sa", stockAfter),
                new SqlParameter("@lb", slotBefore), new SqlParameter("@la", slotAfter),
                new SqlParameter("@sd", stockDelta), new SqlParameter("@ld", slotDelta),
                new SqlParameter("@dest", (object)actualDestination ?? DBNull.Value),
                new SqlParameter("@reason", reason.Trim()), new SqlParameter("@actor", user));

            // Ghi vào StockHistory để báo cáo "Lịch sử kho" / timeline thấy được điều chỉnh.
            // CORRECT = Quantity có dấu (+ tăng tồn -> Nhập, - giảm tồn -> Xuất), xem ItemHistoryRow.SignedTypes.
            // Ưu tiên chênh lệch STOCKTP (số liệu gốc); nếu STOCKTP không đổi mà SlotLot đổi thì ghi chênh lệch SlotLot.
            int historyQty = stockDelta != 0 ? stockDelta : slotDelta;
            if (historyQty != 0)
            {
                int? histSlot = actualDestination;
                if (!histSlot.HasValue && locations.Count > 0) histSlot = locations[0].SlotId;
                string userShort = user.Length > 50 ? user.Substring(0, 50) : user;
                ExecuteNonQuery(
                    @"INSERT INTO FVN_StockHistory
                        (ActionType, ItemCode, TemCode, LotNo, Quantity, [Date], FromSlotId, ToSlotId, QrData, MaPhieu, PerformedBy)
                      VALUES
                        (@act, @item, NULL, @lot, @q, GETDATE(), @from, @to, NULL, @maPhieu, @user)",
                    new SqlParameter("@act", "CORRECT"),
                    new SqlParameter("@item", item),
                    new SqlParameter("@lot", lot),
                    new SqlParameter("@q", historyQty),
                    new SqlParameter("@from", historyQty < 0 && histSlot.HasValue ? (object)histSlot.Value : DBNull.Value),
                    new SqlParameter("@to", historyQty > 0 && histSlot.HasValue ? (object)histSlot.Value : DBNull.Value),
                    new SqlParameter("@maPhieu", "ADJ#" + requestId.ToString("N").Substring(0, 12)),
                    new SqlParameter("@user", userShort));
            }
        }

        /// <summary>
        /// Ghi một ADJUST_IN/ADJUST_OUT lên MES ledger cho một lần đổi SlotLot. Khoá idempotency theo RequestId + chiều + slot,
        /// nên gọi lại cùng RequestId không cộng/trừ hai lần (usp_FVN_PCTP_PostStockMovement trả lại giao dịch cũ hoặc ném lỗi).
        /// </summary>
        private void PostAdjustLedger(string siteCode, string partNo, long materialLotId, string movementType,
            int quantity, int? fromSlotId, int? toSlotId, Guid requestId, string actor)
        {
            if (quantity <= 0) throw new ArgumentOutOfRangeException(nameof(quantity));
            int slot = fromSlotId ?? toSlotId ?? 0;
            string key = "PCTP|ADJLOT|" + requestId.ToString("N") + "|" + movementType + "|S" + slot.ToString(System.Globalization.CultureInfo.InvariantCulture);
            var qty = new SqlParameter("@qty", SqlDbType.Decimal) { Precision = 19, Scale = 6, Value = (decimal)quantity };
            ExecuteScalar(@"
DECLARE @txn bigint;
EXEC dbo.usp_FVN_PCTP_PostStockMovement
    @SiteCode = @site, @PartNo = @part, @MaterialLotId = @lotId,
    @MovementType = @type, @Quantity = @qty, @ReferenceType = 'PCTP_ADJUST_LOT',
    @IdempotencyKey = @idem, @ActorCode = @actor, @InventoryTransactionId = @txn OUTPUT,
    @FromSlotId = @fromSlot, @ToSlotId = @toSlot,
    @ReferenceNo = @refNo;
SELECT @txn;",
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = siteCode },
                new SqlParameter("@part", SqlDbType.NVarChar, 100) { Value = partNo },
                new SqlParameter("@lotId", SqlDbType.BigInt) { Value = materialLotId },
                new SqlParameter("@type", SqlDbType.VarChar, 20) { Value = movementType },
                qty,
                new SqlParameter("@idem", SqlDbType.NVarChar, 180) { Value = key },
                new SqlParameter("@actor", SqlDbType.NVarChar, 100) { Value = string.IsNullOrWhiteSpace(actor) ? Environment.UserName : actor.Trim() },
                new SqlParameter("@fromSlot", SqlDbType.Int) { Value = (object)fromSlotId ?? DBNull.Value },
                new SqlParameter("@toSlot", SqlDbType.Int) { Value = (object)toSlotId ?? DBNull.Value },
                new SqlParameter("@refNo", SqlDbType.NVarChar, 100) { Value = "ADJ#" + requestId.ToString("N").Substring(0, 12) });
        }

    }
}