using System;
using System.Data;
using System.Data.SqlClient;
using PCTP.Modules.KhoCore.Models;
using PCTP.Modules.KhoVatLy.Kho.Models;
using PCTP.Modules.KhoVatLy.Repositories;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.KhoVatLy.Application.Interfaces;
using PCTP.Shared.Common;
using PCTP.Shared.Models;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Infrastructure.Security;
using PCTP.Security;

namespace PCTP.Modules.XuatKho.Repositories
{
    /// <summary>
    /// Persists internal locations and their independent LOT balance. Từ migration 128 mỗi vị trí nội bộ là MỘT Kho chuẩn
    /// (Site → Area → Warehouse, giống lệnh chuyển kho TT của IFS): chỉ chuyển trong một Site + một Area, Kho nguồn / đích phải
    /// đã gán Area (AreaCode NULL bị chặn cứng) và tài khoản phải có phạm vi WAREHOUSE + AREA tương ứng.
    /// All writes join the caller's UnitOfWork; no customer/delivery document is created.
    /// </summary>
    public sealed partial class InternalTransferRepository : SqlRepositoryBase
    {
        private const string MoveFunction = "WAREHOUSE.MOVE";
        private readonly ISiteContext _site;

        // Chỉ được đọc khi câu SQL có @site (xem SqlRepositoryBase.WithAmbientSite).
        protected override string AmbientSiteCode => _site.SiteCode;

        /// <summary>Kho + Area + Site của một Slot hoặc một Kho.</summary>
        internal sealed class WarehouseRef
        {
            public string SiteCode;
            public int WarehouseId;
            public string WarehouseName;
            public string AreaCode;
            public string IfsWarehouseCode;
        }

        public sealed class TransferResult
        {
            public bool Success { get; set; }
            public string Message { get; set; }
        }

        public InternalTransferRepository(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null) : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        public TransferResult ExecuteTransfer(
            IUnitOfWork uow,
            IStockMovementService movement,
            IStockHistoryRepository history,
            ISlotService slotService,
            SlotLotViewInfo source,
            int destinationWarehouseId,
            string reason,
            int quantity,
            string performedBy,
            Guid requestKey)
        {
            if (uow == null || movement == null || history == null || slotService == null)
                throw new ArgumentNullException("Thiếu dependency điều chuyển kho.");
            if (source == null || source.SlotLotId <= 0 || source.SlotId <= 0)
                throw new ArgumentException("Dòng SlotLot nguồn không hợp lệ.");
            if (quantity <= 0 || quantity > source.Quantity)
                throw new ArgumentOutOfRangeException(nameof(quantity));
            if (destinationWarehouseId <= 0 || string.IsNullOrWhiteSpace(reason))
                throw new ArgumentException("Kho đích và lý do là bắt buộc.");

            uow.Begin();
            try
            {
                slotService.LockSlotForUpdate(source.SlotId);

                // Site → Area → Warehouse: nguồn và đích cùng Site + cùng Area, đã gán Area, đủ quyền — kiểm TRƯỚC khi ghi bất cứ gì.
                WarehouseRef src = ResolveSlotWarehouse(source.SlotId);
                if (src == null)
                    throw new InvalidOperationException("Slot nguồn không tồn tại trong Site hiện tại.");
                RequireAssignedArea(src, "nguồn");
                DemandScope(src);
                WarehouseRef dest = ResolveWarehouse(destinationWarehouseId);
                if (dest == null)
                    throw new InvalidOperationException("Kho đích không tồn tại / không hoạt động trong Site hiện tại.");
                RequireAssignedArea(dest, "đích");
                if (BulkImportConfig.IsBulkWarehouse(dest.WarehouseName))
                    throw new InvalidOperationException("Kho A0 không phải Kho đích chuyển nội bộ.");
                if (string.IsNullOrWhiteSpace(dest.IfsWarehouseCode))
                    throw new InvalidOperationException("Kho đích '" + dest.WarehouseName + "' chưa gắn Kho IFS; chuyển nội bộ chỉ giữa các Kho chuẩn đã map IFS.");
                if (dest.WarehouseId == src.WarehouseId)
                    throw new InvalidOperationException("Kho đích trùng Kho nguồn. Muốn đổi Slot trong cùng Kho hãy dùng chức năng chuyển Slot.");
                if (!string.Equals(src.AreaCode, dest.AreaCode, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Không chuyển nội bộ giữa hai khu vực (" + src.AreaCode + " → " + dest.AreaCode
                        + "). Dùng chứng từ cấp phát / nhập thành phẩm tương ứng.");
                DemandScope(dest);

                int locationId = EnsureDestinationLocation(src, dest, performedBy);
                int transferId = CreateTransfer(source, src, dest, locationId, reason.Trim(), quantity, performedBy, requestKey);
                var result = movement.Export(new StockMovementRequest
                {
                    MovementType = StockMovementRequest.Types.Export,
                    SlotLotId = source.SlotLotId,
                    LotNo = source.LotNo,
                    ItemCode = source.ItemCode,
                    Quantity = quantity,
                    ReferenceType = "INTERNAL_TRANSFER",
                    ReferenceId = transferId.ToString(),
                    PerformedBy = performedBy,
                    OccurredAt = DateTime.Now,
                    Reason = "CHUYEN_NOI_BO"
                });
                if (result == null || !result.Success)
                    throw new InvalidOperationException(result == null ? "Không nhận được kết quả trừ tồn." : result.Message);

                IncreaseDestinationStock(transferId, src, source.ItemCode, source.LotNo, quantity);
                history.SaveHistory(
                    "MOVE_INT",
                    source.ItemCode,
                    new LotInfo
                    {
                        ItemCode = source.ItemCode,
                        LotNo = source.LotNo,
                        Quantity = quantity,
                        TemCode = null,
                        RawQr = null,
                        QRInfo = new QRCodeInfo { MaPhieu = "INT-" + transferId }
                    },
                    source.SlotId,
                    null,
                    performedBy);

                uow.Commit();
                return new TransferResult { Success = true, Message = "Chuyển hàng nội bộ thành công." };
            }
            catch
            {
                try { uow.Rollback(); } catch { }
                throw;
            }
        }


        public DataTable GetInternalStock(string lotFilter)
        {
            const string sql = @"
SELECT l.SiteCode, l.AreaCode, l.LocationName AS WarehouseName, s.ItemCode, s.LotNo, s.Quantity, s.UpdatedAt
FROM PCTP_InternalStock s
JOIN PCTP_InternalLocation l ON l.LocationId = s.LocationId
WHERE s.Quantity > 0
  AND l.SiteCode = @site AND l.WarehouseId IS NOT NULL
  AND (@LotNo = N'' OR LTRIM(RTRIM(s.LotNo)) = LTRIM(RTRIM(@LotNo)))
ORDER BY l.AreaCode, l.LocationName, s.ItemCode, s.LotNo;";
            DataTable table = LoadData(sql,
                new SqlParameter("@LotNo", SqlDbType.NVarChar, 200) { Value = (lotFilter ?? string.Empty).Trim() });
            return FilterByAreaScope(table, "AreaCode");
        }

        /// <summary>
        /// Kho đích hợp lệ cho Slot nguồn: cùng Site + cùng Area, hoạt động, không phải A0, đã gắn Kho IFS, khác Kho nguồn
        /// và tài khoản có phạm vi WAREHOUSE cho Kho đó. Kho nguồn chưa gán Area → ném lỗi (chặn cứng).
        /// </summary>
        public DataTable GetTransferDestinations(int sourceSlotId)
        {
            WarehouseRef src = ResolveSlotWarehouse(sourceSlotId);
            if (src == null)
                throw new InvalidOperationException("Slot nguồn không tồn tại trong Site hiện tại.");
            RequireAssignedArea(src, "nguồn");
            DataTable all = LoadData(@"
SELECT w.WarehouseId, w.Name AS WarehouseName, w.AreaCode,
       CONVERT(nvarchar(100), w.IfsWarehouseCode) AS IfsWarehouseCode,
       w.Name + N' (' + w.AreaCode + N' | IFS ' + CONVERT(nvarchar(100), w.IfsWarehouseCode) + N')' AS DisplayText
FROM dbo.FVN_Warehouse w
WHERE w.SiteCode = @site AND w.IsActive = 1
  AND w.AreaCode = @AreaCode
  AND w.WarehouseId <> @SourceWarehouseId
  AND w.Name NOT IN (@BulkWhFg, @BulkWhPart, @BulkWhWip)
  AND NULLIF(LTRIM(RTRIM(CONVERT(nvarchar(100), w.IfsWarehouseCode))), N'') IS NOT NULL
ORDER BY w.Name;",
                new SqlParameter("@AreaCode", SqlDbType.VarChar, 8) { Value = src.AreaCode },
                new SqlParameter("@SourceWarehouseId", SqlDbType.Int) { Value = src.WarehouseId },
                new SqlParameter("@BulkWhFg", SqlDbType.NVarChar, 100) { Value = BulkImportConfig.WarehouseName },
                new SqlParameter("@BulkWhPart", SqlDbType.NVarChar, 100) { Value = BulkImportConfig.PartWarehouseName },
                new SqlParameter("@BulkWhWip", SqlDbType.NVarChar, 100) { Value = BulkImportConfig.WipWarehouseName });

            UserSession session = UserSession.Current;
            for (int i = all.Rows.Count - 1; i >= 0; i--)
            {
                string name = Convert.ToString(all.Rows[i]["WarehouseName"]);
                if (session == null || !session.HasDataScope(MoveFunction, "WAREHOUSE", name, _site.SiteCode))
                    all.Rows.RemoveAt(i);
            }
            return all;
        }

        /// <summary>Area của Slot (Site hiện tại); null nếu Slot không tồn tại hoặc Kho chưa gán Area.</summary>
        public string GetSlotAreaCode(int slotId)
        {
            WarehouseRef r = ResolveSlotWarehouse(slotId);
            return r == null ? null : r.AreaCode;
        }

        private WarehouseRef ResolveSlotWarehouse(int slotId)
        {
            DataTable dt = LoadData(@"
SELECT TOP (1) w.SiteCode, w.WarehouseId, w.Name AS WarehouseName, w.AreaCode, CONVERT(nvarchar(100), w.IfsWarehouseCode) AS IfsWarehouseCode
FROM dbo.FVN_Slot s
JOIN dbo.FVN_Rack r ON r.SiteCode = s.SiteCode AND r.RackId = s.RackId
JOIN dbo.FVN_Warehouse w ON w.SiteCode = r.SiteCode AND w.WarehouseId = r.WarehouseId
WHERE s.SlotId = @SlotId AND s.SiteCode = @site;",
                new SqlParameter("@SlotId", SqlDbType.Int) { Value = slotId });
            return ToWarehouseRef(dt);
        }

        private WarehouseRef ResolveWarehouse(int warehouseId)
        {
            DataTable dt = LoadData(@"
SELECT TOP (1) w.SiteCode, w.WarehouseId, w.Name AS WarehouseName, w.AreaCode, CONVERT(nvarchar(100), w.IfsWarehouseCode) AS IfsWarehouseCode
FROM dbo.FVN_Warehouse w
WHERE w.WarehouseId = @WarehouseId AND w.SiteCode = @site AND w.IsActive = 1;",
                new SqlParameter("@WarehouseId", SqlDbType.Int) { Value = warehouseId });
            return ToWarehouseRef(dt);
        }

        private static WarehouseRef ToWarehouseRef(DataTable dt)
        {
            if (dt == null || dt.Rows.Count == 0) return null;
            DataRow row = dt.Rows[0];
            return new WarehouseRef
            {
                SiteCode = Convert.ToString(row["SiteCode"]),
                WarehouseId = Convert.ToInt32(row["WarehouseId"]),
                WarehouseName = Convert.ToString(row["WarehouseName"]),
                AreaCode = WarehouseAreaCodes.Normalize(row["AreaCode"] == DBNull.Value ? null : Convert.ToString(row["AreaCode"])),
                IfsWarehouseCode = row["IfsWarehouseCode"] == DBNull.Value ? null : Convert.ToString(row["IfsWarehouseCode"])
            };
        }

        /// <summary>Kho chưa gán Area bị chặn cứng (không còn bỏ qua kiểm tra Area ở giai đoạn chuyển tiếp).</summary>
        private static void RequireAssignedArea(WarehouseRef wh, string role)
        {
            if (wh.AreaCode == null)
                throw new InvalidOperationException("Kho " + role + " '" + wh.WarehouseName
                    + "' chưa gán khu vực (AreaCode). Gán bằng MES.usp_FVN_Warehouse_SetAreaCode (xem MES.vw_FVN_WarehouseAreaAssignment) trước khi chuyển.");
        }

        private void DemandScope(WarehouseRef wh)
        {
            AuthorizationGuard.DemandActionAndScope(MoveFunction, "CONFIRM", "WAREHOUSE", wh.WarehouseName, _site.SiteCode);
            AuthorizationGuard.DemandActionAndScope(MoveFunction, "CONFIRM", "AREA", wh.AreaCode, _site.SiteCode);
        }

        /// <summary>Chỉ giữ các dòng có Area nằm trong phạm vi AREA của tài khoản (SITE / ALL cascade xuống mọi Area).</summary>
        private DataTable FilterByAreaScope(DataTable table, string areaColumn)
        {
            UserSession session = UserSession.Current;
            ScopeValueSet scope = session == null ? null : session.ResolveScopeValues(MoveFunction, "AREA", _site.SiteCode);
            for (int i = table.Rows.Count - 1; i >= 0; i--)
            {
                string area = table.Rows[i][areaColumn] == DBNull.Value ? null : Convert.ToString(table.Rows[i][areaColumn]);
                if (scope == null || !scope.Contains(area)) table.Rows.RemoveAt(i);
            }
            return table;
        }

        private int EnsureDestinationLocation(WarehouseRef src, WarehouseRef dest, string performedBy)
        {
            // Proc kiểm lại các quy tắc (Area đã gán, không A0, có Kho IFS, cùng Area) và tạo / nhận lại vị trí nội bộ của Kho đích.
            object id = ExecuteScalar(
                "EXEC MES.usp_FVN_InternalLocation_EnsureForWarehouse @SiteCode=@SiteCode, @WarehouseId=@WarehouseId, @SourceAreaCode=@SourceAreaCode, @ActorCode=@ActorCode;",
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = dest.SiteCode },
                new SqlParameter("@WarehouseId", SqlDbType.Int) { Value = dest.WarehouseId },
                new SqlParameter("@SourceAreaCode", SqlDbType.VarChar, 8) { Value = src.AreaCode },
                new SqlParameter("@ActorCode", SqlDbType.NVarChar, 100) { Value = (object)performedBy ?? Environment.UserName });
            return Convert.ToInt32(id);
        }

        private int CreateTransfer(SlotLotViewInfo source, WarehouseRef src, WarehouseRef dest, int locationId, string reason, int quantity, string performedBy, Guid requestKey)
        {
            object id = ExecuteScalar(@"
INSERT INTO PCTP_InternalTransfer
    (RequestKey, LocationId, LotNo, ItemCode, Quantity, SourceSlotId, Reason, PerformedBy, CreatedAt,
     SiteCode, AreaCode, SourceWarehouseId, DestWarehouseId)
OUTPUT INSERTED.TransferId
VALUES
    (@RequestKey, @LocationId, @LotNo, @ItemCode, @Quantity, @SourceSlotId, @Reason, @PerformedBy, GETDATE(),
     @SiteCode, @AreaCode, @SourceWarehouseId, @DestWarehouseId);",
                new SqlParameter("@RequestKey", SqlDbType.UniqueIdentifier) { Value = requestKey },
                new SqlParameter("@LocationId", SqlDbType.Int) { Value = locationId },
                new SqlParameter("@LotNo", SqlDbType.NVarChar, 200) { Value = source.LotNo },
                new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = source.ItemCode },
                new SqlParameter("@Quantity", SqlDbType.Int) { Value = quantity },
                new SqlParameter("@SourceSlotId", SqlDbType.Int) { Value = source.SlotId },
                new SqlParameter("@Reason", SqlDbType.NVarChar, 500) { Value = reason },
                new SqlParameter("@PerformedBy", SqlDbType.NVarChar, 100) { Value = (object)performedBy ?? Environment.UserName },
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = src.SiteCode },
                new SqlParameter("@AreaCode", SqlDbType.VarChar, 8) { Value = src.AreaCode },
                new SqlParameter("@SourceWarehouseId", SqlDbType.Int) { Value = src.WarehouseId },
                new SqlParameter("@DestWarehouseId", SqlDbType.Int) { Value = dest.WarehouseId });
            int transferId = Convert.ToInt32(id);
            ExecuteNonQuery("UPDATE PCTP_InternalTransfer SET TransferNo = @No WHERE TransferId = @Id;",
                new SqlParameter("@No", SqlDbType.NVarChar, 40) { Value = "INT-" + transferId.ToString("D10") },
                new SqlParameter("@Id", SqlDbType.Int) { Value = transferId });
            return transferId;
        }

        private void IncreaseDestinationStock(int transferId, WarehouseRef src, string itemCode, string lotNo, int quantity)
        {
            // HOLDLOCK + unique key serialize the update/insert race for a destination + item + LOT.
            int changed = ExecuteNonQuery(@"
UPDATE PCTP_InternalStock WITH (UPDLOCK, HOLDLOCK)
SET Quantity = Quantity + @Quantity, UpdatedAt = GETDATE(), SiteCode = @SiteCode, AreaCode = @AreaCode
WHERE LocationId = (SELECT LocationId FROM PCTP_InternalTransfer WHERE TransferId = @TransferId)
  AND ItemCode = @ItemCode AND LotNo = @LotNo;",
                new SqlParameter("@Quantity", SqlDbType.Int) { Value = quantity },
                new SqlParameter("@TransferId", SqlDbType.Int) { Value = transferId },
                new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = itemCode },
                new SqlParameter("@LotNo", SqlDbType.NVarChar, 200) { Value = lotNo },
                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = src.SiteCode },
                new SqlParameter("@AreaCode", SqlDbType.VarChar, 8) { Value = src.AreaCode });
            if (changed == 0)
                ExecuteNonQuery(@"
INSERT INTO PCTP_InternalStock(LocationId, ItemCode, LotNo, Quantity, UpdatedAt, SiteCode, AreaCode)
SELECT LocationId, @ItemCode, @LotNo, @Quantity, GETDATE(), @SiteCode, @AreaCode
FROM PCTP_InternalTransfer WHERE TransferId = @TransferId;",
                    new SqlParameter("@ItemCode", SqlDbType.NVarChar, 100) { Value = itemCode },
                    new SqlParameter("@LotNo", SqlDbType.NVarChar, 200) { Value = lotNo },
                    new SqlParameter("@Quantity", SqlDbType.Int) { Value = quantity },
                    new SqlParameter("@TransferId", SqlDbType.Int) { Value = transferId },
                    new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = src.SiteCode },
                    new SqlParameter("@AreaCode", SqlDbType.VarChar, 8) { Value = src.AreaCode });
        }
    }
}
