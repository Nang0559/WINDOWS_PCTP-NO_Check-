using System;
using System.Data;
using System.Data.SqlClient;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.KhoVatLy.Repositories;
using PCTP.Modules.KhoVatLy.Application.Interfaces;
using PCTP.Modules.KhoVatLy.Kho.Models;
using PCTP.Shared.Common;
using PCTP.Common;
using PCTP.Shared.Models;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Modules.XuatKho.Repositories
{
    /// <summary>Return internal-location stock to a physical Slot and STOCKTP atomically.</summary>
    public sealed partial class InternalTransferRepository
    {
        public DataTable GetReturnCandidates(string lotFilter)
        {
            string sql = $@"
SELECT t.TransferId, t.TransferNo, t.LocationId, l.LocationName,
       t.SiteCode, t.AreaCode, t.DestWarehouseId,
       t.ItemCode, t.LotNo, t.Quantity AS TransferQuantity,
       ISNULL(r.ReturnedQuantity, 0) AS ReturnedQuantity,
       t.Quantity - ISNULL(r.ReturnedQuantity, 0) AS RemainingFromTransfer,
       ISNULL(s.Quantity, 0) AS InternalQuantity
FROM PCTP_InternalTransfer t
JOIN PCTP_InternalLocation l ON l.LocationId = t.LocationId
LEFT JOIN
(
    SELECT TransferId, SUM(Quantity) AS ReturnedQuantity
    FROM PCTP_InternalReturn
    GROUP BY TransferId
) r ON r.TransferId = t.TransferId
LEFT JOIN PCTP_InternalStock s
  ON s.LocationId = t.LocationId AND s.ItemCode = t.ItemCode AND s.LotNo = t.LotNo
WHERE t.Quantity > ISNULL(r.ReturnedQuantity, 0)
  AND ISNULL(s.Quantity, 0) > 0
  AND t.SiteCode = @site AND t.AreaCode IS NOT NULL AND t.DestWarehouseId IS NOT NULL   -- chỉ lần chuyển đã chuẩn Site/Area/Kho (cũ chưa gán: xem MES.vw_FVN_InternalLocationAssignment)
  AND
  (
      @Search = N''
      OR t.TransferNo LIKE N'%' + @Search + N'%'
      OR l.LocationName LIKE N'%' + @Search + N'%'
      OR t.ItemCode LIKE N'%' + @Search + N'%'
      OR t.LotNo LIKE N'%' + @Search + N'%'
      OR (LEN(@Search) >= 13 AND {LotCodeHelper.BuildLotMatchSql("t.LotNo", "@Search")})
  )
ORDER BY l.LocationName, t.LotNo, t.CreatedAt DESC, t.TransferId DESC;";
            DataTable table = LoadData(sql,
                new SqlParameter("@Search", SqlDbType.NVarChar, 200) { Value = (lotFilter ?? string.Empty).Trim() });
            return FilterByAreaScope(table, "AreaCode");
        }

        public DataTable GetReturnSlots(string itemCode, string areaCode)
        {
            const string sql = @"
SELECT s.SlotId,
       w.Name AS WarehouseName,
       r.RackName,
       s.SlotNumber,
       ISNULL(x.Quantity, 0) AS Quantity,
       ISNULL(s.Capacity, 0) AS Capacity,
       ISNULL(x.ItemCode, ISNULL(s.ItemCode, N'')) AS ItemCode,
       CASE
           WHEN ISNULL(x.Quantity, 0) <= 0 THEN N'Trống'
           WHEN ISNULL(s.Capacity, 0) > 0 THEN N'Đang chứa - còn ' + CONVERT(nvarchar(20), s.Capacity - x.Quantity)
           ELSE N'Đang chứa - không giới hạn cấu hình'
       END AS SlotState,
       w.Name + N' / ' + r.RackName + N' / Slot ' + CONVERT(nvarchar(20), s.SlotNumber)
       + N' | Tồn ' + CONVERT(nvarchar(20), ISNULL(x.Quantity, 0))
       + N' / ' + CASE WHEN ISNULL(s.Capacity, 0) <= 0 THEN N'∞' ELSE CONVERT(nvarchar(20), s.Capacity) END
       + N' | ' + CASE WHEN ISNULL(x.Quantity, 0) <= 0 THEN N'Trống' ELSE N'Đang chứa' END AS DisplayText
FROM dbo.FVN_Slot s
JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
OUTER APPLY
(
    SELECT SUM(Quantity) AS Quantity,
           MAX(ItemCode) AS ItemCode,
           MAX(CASE WHEN UPPER(LTRIM(RTRIM(ItemCode))) <> UPPER(LTRIM(RTRIM(@ItemCode))) THEN 1 ELSE 0 END) AS HasOtherItem
    FROM dbo.FVN_SlotLot
    WHERE SlotId = s.SlotId AND PhieuStatus = 0 AND Quantity > 0
) x
WHERE s.SiteCode = @site AND w.AreaCode = @AreaCode   -- cùng Site + cùng Area với lần chuyển gốc; Kho chưa gán Area không được nhận
  AND ISNULL(x.HasOtherItem, 0) = 0
  AND (NULLIF(LTRIM(RTRIM(s.ItemCode)), N'') IS NULL
       OR UPPER(LTRIM(RTRIM(s.ItemCode))) = UPPER(LTRIM(RTRIM(@ItemCode))))
  AND (ISNULL(s.Capacity, 0) <= 0 OR ISNULL(x.Quantity, 0) < ISNULL(s.Capacity, 0))
ORDER BY w.Name, r.RackName, s.SlotNumber;";
            if (string.IsNullOrWhiteSpace(areaCode))
                throw new InvalidOperationException("Lần điều chuyển chưa có khu vực (AreaCode); không tải được Slot nhận.");
            DataTable table = LoadData(sql,
                new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = (itemCode ?? string.Empty).Trim() },
                new SqlParameter("@AreaCode", SqlDbType.VarChar, 8) { Value = areaCode.Trim().ToUpperInvariant() });
            UserSession session = UserSession.Current;
            for (int i = table.Rows.Count - 1; i >= 0; i--)
                if (session == null || !session.HasDataScope(MoveFunction, "WAREHOUSE", Convert.ToString(table.Rows[i]["WarehouseName"]), _site.SiteCode))
                    table.Rows.RemoveAt(i);
            return table;
        }

        public sealed class ReturnResult
        {
            public int ReturnId { get; set; }
            public string ReturnNo { get; set; }
        }

        public ReturnResult ExecuteReturn(
            IUnitOfWork uow,
            IStockMovementService movement,
            IStockHistoryRepository history,
            ISlotService slotService,
            int transferId,
            int targetSlotId,
            int quantity,
            string reason,
            string performedBy,
            Guid requestKey)
        {
            if (uow == null || movement == null || history == null || slotService == null)
                throw new ArgumentNullException("Thiếu dependency thu hồi nội bộ.");
            if (transferId <= 0 || targetSlotId <= 0 || quantity <= 0)
                throw new ArgumentOutOfRangeException("Thông tin thu hồi không hợp lệ.");
            if (string.IsNullOrWhiteSpace(reason))
                throw new ArgumentException("Lý do thu hồi là bắt buộc.");

            uow.Begin();
            try
            {
                DataTable priorRequest = LoadData(@"
SELECT ReturnId, ReturnNo
FROM PCTP_InternalReturn WITH (UPDLOCK, HOLDLOCK)
WHERE RequestKey = @RequestKey;",
                    new SqlParameter("@RequestKey", SqlDbType.UniqueIdentifier) { Value = requestKey });
                if (priorRequest.Rows.Count == 1)
                {
                    int priorId = Convert.ToInt32(priorRequest.Rows[0]["ReturnId"]);
                    string priorNo = Convert.ToString(priorRequest.Rows[0]["ReturnNo"]);
                    uow.Rollback();
                    return new ReturnResult
                    {
                        ReturnId = priorId,
                        ReturnNo = string.IsNullOrWhiteSpace(priorNo) ? "IR-" + priorId.ToString("D10") : priorNo
                    };
                }

                DataTable transfer = LoadData(@"
SELECT TransferId, LocationId, ItemCode, LotNo, Quantity, SiteCode, AreaCode, DestWarehouseId
FROM PCTP_InternalTransfer WITH (UPDLOCK, HOLDLOCK)
WHERE TransferId = @TransferId;",
                    new SqlParameter("@TransferId", SqlDbType.Int) { Value = transferId });
                if (transfer.Rows.Count != 1)
                    throw new InvalidOperationException("Không tìm thấy lần điều chuyển gốc.");

                DataRow t = transfer.Rows[0];
                int locationId = Convert.ToInt32(t["LocationId"]);
                string itemCode = Convert.ToString(t["ItemCode"]);
                string lotNo = Convert.ToString(t["LotNo"]);
                int transferred = Convert.ToInt32(t["Quantity"]);

                // Site → Area → Warehouse: lần chuyển phải thuộc Site hiện tại và đã chuẩn hoá (migration 128); không đoán dữ liệu cũ.
                if (t["SiteCode"] == DBNull.Value || t["AreaCode"] == DBNull.Value || t["DestWarehouseId"] == DBNull.Value)
                    throw new InvalidOperationException("Lần điều chuyển này chưa có Site / khu vực / Kho (dữ liệu trước migration 128). Gán vị trí nội bộ vào Kho bằng MES.usp_FVN_InternalLocation_MapToWarehouse rồi thu hồi.");
                string transferSite = Convert.ToString(t["SiteCode"]);
                string transferArea = WarehouseAreaCodes.Normalize(Convert.ToString(t["AreaCode"]));
                if (!string.Equals(transferSite, _site.SiteCode, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Lần điều chuyển thuộc Site " + transferSite + ", khác Site hiện tại " + _site.SiteCode + ".");
                WarehouseRef holder = ResolveWarehouse(Convert.ToInt32(t["DestWarehouseId"]));
                if (holder == null)
                    throw new InvalidOperationException("Kho đang giữ hàng nội bộ không còn hoạt động trong Site.");
                RequireAssignedArea(holder, "đang giữ hàng");
                if (!string.Equals(holder.AreaCode, transferArea, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Khu vực Kho đang giữ hàng (" + holder.AreaCode + ") khác khu vực lần chuyển (" + transferArea + "). Kiểm tra MES.vw_FVN_InternalLocationAssignment.");
                DemandScope(holder);

                object returnedValue = ExecuteScalar(
                    "SELECT ISNULL(SUM(Quantity),0) FROM PCTP_InternalReturn WITH (UPDLOCK, HOLDLOCK) WHERE TransferId=@TransferId",
                    new SqlParameter("@TransferId", SqlDbType.Int) { Value = transferId });
                int returned = Convert.ToInt32(returnedValue);
                if (quantity > transferred - returned)
                    throw new InvalidOperationException("Số lượng thu hồi vượt phần chưa thu hồi của lần điều chuyển gốc.");

                object internalValue = ExecuteScalar(@"
SELECT Quantity FROM PCTP_InternalStock WITH (UPDLOCK, HOLDLOCK)
WHERE LocationId=@LocationId AND ItemCode=@ItemCode AND LotNo=@LotNo;",
                    new SqlParameter("@LocationId", SqlDbType.Int) { Value = locationId },
                    new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = itemCode },
                    new SqlParameter("@LotNo", SqlDbType.NVarChar, 200) { Value = lotNo });
                int internalAvailable = internalValue == null || internalValue == DBNull.Value ? 0 : Convert.ToInt32(internalValue);
                if (internalAvailable < quantity)
                    throw new InvalidOperationException("Số dư tại vị trí nội bộ không đủ hoặc đã được thu hồi ở giao dịch khác.");

                slotService.LockSlotForUpdate(targetSlotId);
                DataTable slot = LoadData(@"
SELECT ISNULL(x.Quantity,0) AS Quantity, ISNULL(s.Capacity,0) AS Capacity,
       ISNULL(x.ItemCode, ISNULL(s.ItemCode,N'')) AS ItemCode,
       ISNULL(x.HasOtherItem,0) AS HasOtherItem
FROM dbo.FVN_Slot s WITH (UPDLOCK, HOLDLOCK)
OUTER APPLY
(
    SELECT SUM(Quantity) AS Quantity, MAX(ItemCode) AS ItemCode,
           MAX(CASE WHEN UPPER(LTRIM(RTRIM(ItemCode))) <> UPPER(LTRIM(RTRIM(@ItemCode))) THEN 1 ELSE 0 END) AS HasOtherItem
    FROM dbo.FVN_SlotLot WHERE SlotId=s.SlotId AND PhieuStatus=0 AND Quantity>0
) x
WHERE s.SlotId=@SlotId;",
                    new SqlParameter("@SlotId", SqlDbType.Int) { Value = targetSlotId },
                    new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = itemCode });
                if (slot.Rows.Count != 1)
                    throw new InvalidOperationException("Không tìm thấy Slot nhận hàng.");
                WarehouseRef target = ResolveSlotWarehouse(targetSlotId);
                if (target == null)
                    throw new InvalidOperationException("Slot nhận không thuộc Site hiện tại.");
                RequireAssignedArea(target, "nhận");
                if (!string.Equals(target.AreaCode, transferArea, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Slot nhận thuộc khu vực " + target.AreaCode + ", khác khu vực lần chuyển (" + transferArea + "). Chỉ thu hồi về cùng khu vực.");
                DemandScope(target);
                int slotQty = Convert.ToInt32(slot.Rows[0]["Quantity"]);
                int capacity = Convert.ToInt32(slot.Rows[0]["Capacity"]);
                string slotItem = Convert.ToString(slot.Rows[0]["ItemCode"]);
                if (Convert.ToInt32(slot.Rows[0]["HasOtherItem"]) != 0 || (!string.IsNullOrWhiteSpace(slotItem) &&
                    !string.Equals(slotItem.Trim(), itemCode.Trim(), StringComparison.OrdinalIgnoreCase)))
                    throw new InvalidOperationException("Slot nhận đang chứa mã hàng khác.");
                if (capacity > 0 && slotQty + quantity > capacity)
                    throw new InvalidOperationException("Slot nhận không đủ sức chứa cho số lượng thu hồi.");

                int returnId = CreateReturn(requestKey, transferId, targetSlotId, target, quantity, reason, performedBy);
                int changed = ExecuteNonQuery(@"
UPDATE PCTP_InternalStock
SET Quantity = Quantity - @Quantity, UpdatedAt = GETDATE()
WHERE LocationId=@LocationId AND ItemCode=@ItemCode AND LotNo=@LotNo AND Quantity >= @Quantity;",
                    new SqlParameter("@Quantity", SqlDbType.Int) { Value = quantity },
                    new SqlParameter("@LocationId", SqlDbType.Int) { Value = locationId },
                    new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = itemCode },
                    new SqlParameter("@LotNo", SqlDbType.NVarChar, 200) { Value = lotNo });
                if (changed != 1)
                    throw new InvalidOperationException("Không thể trừ tồn nội bộ; dữ liệu đã thay đổi.");

                var movementResult = movement.Receive(new StockMovementRequest
                {
                    MovementType = StockMovementRequest.Types.Receive,
                    TargetSlotId = targetSlotId,
                    LotNo = lotNo,
                    ItemCode = itemCode,
                    Quantity = quantity,
                    ReferenceType = "INTERNAL_RETURN",
                    ReferenceId = returnId.ToString(),
                    PerformedBy = performedBy,
                    OccurredAt = DateTime.Now,
                    Reason = "THU_HOI_NOI_BO"
                });
                if (movementResult == null || !movementResult.Success)
                    throw new InvalidOperationException(movementResult == null ? "Không nhận được kết quả nhập kho." : movementResult.Message);

                // StockMovementService inserts SlotLot; synchronize the Slot header in this same transaction.
                RefreshSlotHeader(targetSlotId);

                history.SaveHistory(
                    "RETURN_INT",
                    itemCode,
                    new LotInfo
                    {
                        ItemCode = itemCode,
                        LotNo = lotNo,
                        Quantity = quantity,
                        TemCode = null,
                        RawQr = null,
                        QRInfo = new QRCodeInfo { MaPhieu = "IR-" + returnId }
                    },
                    null,
                    targetSlotId,
                    performedBy);

                uow.Commit();
                return new ReturnResult { ReturnId = returnId, ReturnNo = "IR-" + returnId.ToString("D10") };
            }
            catch
            {
                try { uow.Rollback(); } catch { }
                throw;
            }
        }

        private void RefreshSlotHeader(int slotId)
        {
            ExecuteNonQuery(@"
UPDATE s
SET s.Quantity = ISNULL(x.TotalQty, 0),
    s.IsOccupied = CASE WHEN ISNULL(x.TotalQty, 0) > 0 THEN 1 ELSE 0 END,
    s.ItemCode = CASE WHEN ISNULL(x.TotalQty, 0) > 0 THEN l.ItemCode ELSE NULL END,
    s.ImportDate = CASE WHEN ISNULL(x.TotalQty, 0) > 0 THEN x.MaxImportDate ELSE NULL END
FROM dbo.FVN_Slot s
OUTER APPLY (
    SELECT SUM(Quantity) AS TotalQty, MAX(ImportDate) AS MaxImportDate
    FROM dbo.FVN_SlotLot WHERE SlotId=s.SlotId AND PhieuStatus=0
) x
OUTER APPLY (
    SELECT TOP 1 ItemCode FROM dbo.FVN_SlotLot
    WHERE SlotId=s.SlotId AND PhieuStatus=0 AND Quantity>0
    ORDER BY ImportDate DESC, SlotLotId DESC
) l
WHERE s.SlotId=@SlotId;",
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });
        }

        private int CreateReturn(Guid requestKey, int transferId, int targetSlotId, WarehouseRef target, int quantity, string reason, string performedBy)
        {
            object id = ExecuteScalar(@"
INSERT INTO PCTP_InternalReturn
    (RequestKey, TransferId, TargetSlotId, Quantity, Reason, PerformedBy, CreatedAt, SiteCode, AreaCode, TargetWarehouseId)
OUTPUT INSERTED.ReturnId
VALUES
    (@RequestKey, @TransferId, @TargetSlotId, @Quantity, @Reason, @PerformedBy, GETDATE(), @SiteCode, @AreaCode, @TargetWarehouseId);",
                new SqlParameter("@RequestKey", SqlDbType.UniqueIdentifier) { Value = requestKey },
                new SqlParameter("@TransferId", SqlDbType.Int) { Value = transferId },
                new SqlParameter("@TargetSlotId", SqlDbType.Int) { Value = targetSlotId },
                new SqlParameter("@Quantity", SqlDbType.Int) { Value = quantity },
                new SqlParameter("@Reason", SqlDbType.NVarChar, 500) { Value = reason.Trim() },
                new SqlParameter("@PerformedBy", SqlDbType.NVarChar, 100) { Value = (object)performedBy ?? Environment.UserName },
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = target.SiteCode },
                new SqlParameter("@AreaCode", SqlDbType.VarChar, 8) { Value = target.AreaCode },
                new SqlParameter("@TargetWarehouseId", SqlDbType.Int) { Value = target.WarehouseId });
            int returnId = Convert.ToInt32(id);
            ExecuteNonQuery("UPDATE PCTP_InternalReturn SET ReturnNo=@No WHERE ReturnId=@Id;",
                new SqlParameter("@No", SqlDbType.NVarChar, 40) { Value = "IR-" + returnId.ToString("D10") },
                new SqlParameter("@Id", SqlDbType.Int) { Value = returnId });
            return returnId;
        }
    }
}
