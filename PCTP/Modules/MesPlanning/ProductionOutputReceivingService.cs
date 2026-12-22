using System;
using System.Data;
using System.Data.SqlClient;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Infrastructure.Stock;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Security;
using PCTP.Shared.Common;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Posts a production output receipt directly through the canonical MES ledger repository.
    /// It intentionally avoids the legacy slot-detail adapter.
    /// Claim, InventoryTransaction MOVE, receipt completion and IFS outbox trigger share one UnitOfWork.
    /// </summary>
    public sealed class ProductionOutputReceivingService : IDisposable
    {
        private readonly string _siteCode;
        private readonly PhieuSqlExecutor _db;
        private readonly UnitOfWork _uow;
        private readonly IStockBalanceRepository _balance;
        private readonly IStockWipBalanceRepository _wipBalance;

        public ProductionOutputReceivingService(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode))
                throw new ArgumentException("SiteCode is required.", nameof(siteCode));
            _siteCode = siteCode.Trim().ToUpperInvariant();

            var provider = new SQLPROVIDER();
            _db = new PhieuSqlExecutor(provider);
            _uow = new UnitOfWork(provider);
            _balance = new MesStockBalanceRepository(_db, _uow, AppSettingsSiteContext.Default);
            _wipBalance = _balance as IStockWipBalanceRepository;
            if (_wipBalance == null)
                throw new InvalidOperationException("MES ledger chưa hỗ trợ truy vấn WIP balance.");
        }

        /// <summary>
        /// Resolve a pallet QR to its carton HUs, or a standalone carton QR to that one HU.
        /// This is display-only; receipt posting re-queries the package inside its transaction.
        /// </summary>
        public DataTable GetHandlingUnitCartonsForReceiving(string handlingUnitQr)
        {
            if (string.IsNullOrWhiteSpace(handlingUnitQr))
                throw new ArgumentException("Quét QR pallet hoặc thùng trước khi tải danh sách HU.", nameof(handlingUnitQr));

            using (ActiveSiteStore.UseSite(_siteCode, "WAREHOUSE.RECEIPT"))
            {
                AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
                _uow.Begin();
                try
                {
                    DataTable cartons = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt",
                        new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                        // @PalletQr is the stable SQL 393 parameter name; its value may identify a carton HU.
                        new SqlParameter("@PalletQr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) { Value = handlingUnitQr.Trim() });
                    DemandRowsWarehouseScope(cartons, "VIEW");
                    _uow.Commit();
                    return cartons;
                }
                catch
                {
                    _uow.Rollback();
                    throw;
                }
            }
        }

        /// <summary>
        /// Active A0 and Rack-Slot candidates inside the exact FG warehouse assigned at production handover.
        /// The QR may identify either a pallet or a standalone carton-only package.
        /// </summary>
        public DataTable GetHandlingUnitReceivingSlots(string handlingUnitQr)
        {
            if (string.IsNullOrWhiteSpace(handlingUnitQr))
                throw new ArgumentException("Quét QR pallet hoặc thùng trước khi tải vị trí nhận.", nameof(handlingUnitQr));

            using (ActiveSiteStore.UseSite(_siteCode, "WAREHOUSE.RECEIPT"))
            {
                AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
                _uow.Begin();
                try
                {
                    DataTable slots = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_ReceivingSlots",
                        new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                        // Keep the migration 393 SQL parameter as a compatibility adapter.
                        new SqlParameter("@PalletQr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) { Value = handlingUnitQr.Trim() });
                    DemandRowsWarehouseScope(slots, "VIEW");
                    if (!slots.Columns.Contains("IsA0") || !slots.Columns.Contains("SlotId"))
                        throw new InvalidOperationException("Danh sách vị trí nhận thiếu SlotId/IsA0; từ chối hiển thị.");
                    _uow.Commit();
                    return slots;
                }
                catch
                {
                    _uow.Rollback();
                    throw;
                }
            }
        }

        /// <summary>
        /// Receive every pending carton HU belonging to a pallet QR, or one carton HU by its own QR.
        /// All carton MOVE entries, receipt completion records and HU lifecycle transitions
        /// execute under one UnitOfWork transaction; one failure rolls back the whole request.
        /// </summary>
        public DataTable ReceiveHandlingUnit(string handlingUnitQr, int targetSlotId, string actorCode, string idempotencyKey)
        {
            if (string.IsNullOrWhiteSpace(handlingUnitQr))
                throw new ArgumentException("QR pallet hoặc thùng là bắt buộc.", nameof(handlingUnitQr));
            if (targetSlotId <= 0)
                throw new ArgumentOutOfRangeException(nameof(targetSlotId), "Phải chọn A0 hoặc Rack-Slot FG.");
            if (string.IsNullOrWhiteSpace(actorCode))
                throw new ArgumentException("ActorCode là bắt buộc.", nameof(actorCode));
            if (string.IsNullOrWhiteSpace(idempotencyKey) || idempotencyKey.Trim().Length > 140)
                throw new ArgumentException("IdempotencyKey phải có từ 1 đến 140 ký tự.", nameof(idempotencyKey));

            using (ActiveSiteStore.UseSite(_siteCode, "WAREHOUSE.RECEIPT"))
            {
                AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "CONFIRM");
                _uow.Begin();
                try
                {
                    DataTable cartons = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_PalletCartonsForReceipt",
                        new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                        new SqlParameter("@PalletQr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) { Value = handlingUnitQr.Trim() });
                    DemandRowsWarehouseScope(cartons, "CONFIRM");
                    if (cartons.Rows.Count == 0)
                        throw new InvalidOperationException("QR chưa phân giải được HU carton nào để nhận kho.");

                    int receivedCount = 0;
                    int alreadyReceivedCount = 0;
                    decimal totalQty = 0m;
                    long firstReceiptId = 0;
                    long lastInventoryTransactionId = 0;

                    foreach (DataRow carton in cartons.Rows)
                    {
                        decimal remaining = Convert.ToDecimal(carton["RemainingQty"]);
                        if (remaining <= 0m)
                        {
                            alreadyReceivedCount++;
                            continue;
                        }
                        if (remaining != decimal.Truncate(remaining) || remaining > int.MaxValue)
                            throw new InvalidOperationException("Số lượng HU " + Convert.ToString(carton["Mã HU"])
                                + " không phải số nguyên hợp lệ.");

                        string cartonQr = Convert.ToString(carton["CartonQrPayload"]);
                        long cartonId = Convert.ToInt64(carton["CartonId"]);
                        string cartonKey = idempotencyKey.Trim() + "-HU-" + cartonId.ToString();
                        if (cartonKey.Length > 180)
                            cartonKey = cartonKey.Substring(0, 180);

                        bool cartonOnly = cartons.Columns.Contains("PackageMode")
                            && string.Equals(Convert.ToString(carton["PackageMode"]), "CARTON", StringComparison.OrdinalIgnoreCase);
                        string claimProcedure = cartonOnly
                            ? "MES.usp_FVN_ProductionOutput_ReceiptClaimCartonOnly"
                            : "MES.usp_FVN_ProductionOutput_ReceiptClaim";
                        DataTable claim = cartonOnly
                            ? _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction, claimProcedure,
                                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                                new SqlParameter("@CartonQr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) { Value = cartonQr },
                                new SqlParameter("@ReceiveQty", SqlDbType.Decimal) { Precision = 19, Scale = 6, Value = remaining },
                                new SqlParameter("@ActorCode", SqlDbType.NVarChar, 100) { Value = actorCode.Trim() },
                                new SqlParameter("@IdempotencyKey", SqlDbType.NVarChar, 180) { Value = cartonKey },
                                new SqlParameter("@TargetSlotId", SqlDbType.Int) { Value = targetSlotId })
                            : _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction, claimProcedure,
                                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                                new SqlParameter("@VoucherOrPalletQr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) { Value = handlingUnitQr.Trim() },
                                new SqlParameter("@CartonQr", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) { Value = cartonQr },
                                new SqlParameter("@ReceiveQty", SqlDbType.Decimal) { Precision = 19, Scale = 6, Value = remaining },
                                new SqlParameter("@ActorCode", SqlDbType.NVarChar, 100) { Value = actorCode.Trim() },
                                new SqlParameter("@IdempotencyKey", SqlDbType.NVarChar, 180) { Value = cartonKey },
                                new SqlParameter("@TargetSlotId", SqlDbType.Int) { Value = targetSlotId });

                        if (claim.Rows.Count == 0)
                            throw new InvalidOperationException("Không claim được HU " + Convert.ToString(carton["Mã HU"]) + ".");

                        DataRow claimRow = claim.Rows[0];
                        long receiptId = Convert.ToInt64(claimRow["ReceiptId"]);
                        if (firstReceiptId == 0) firstReceiptId = receiptId;
                        bool alreadyPosted = claim.Columns.Contains("AlreadyPosted")
                            && claimRow["AlreadyPosted"] != DBNull.Value
                            && Convert.ToBoolean(claimRow["AlreadyPosted"]);
                        if (alreadyPosted)
                        {
                            alreadyReceivedCount++;
                            continue;
                        }

                        int postedTargetSlotId = Convert.ToInt32(claimRow["TargetSlotId"]);
                        if (postedTargetSlotId != targetSlotId)
                            throw new InvalidOperationException("Receipt idempotency không khớp Rack-Slot đã chọn.");
                        int destinationSlotId = postedTargetSlotId;
                        string destinationLocation = GetLocationNo(destinationSlotId);
                        AuthorizationGuard.DemandActionAndScope("WAREHOUSE.RECEIPT", "CONFIRM",
                            "WAREHOUSE", destinationLocation, _siteCode);

                        int sourceSlotId = Convert.ToInt32(claimRow["SourceSlotId"]);
                        string partNo = Convert.ToString(claimRow["PartNo"]);
                        string lotNo = Convert.ToString(claimRow["LotNo"]);
                        long materialLotId = Convert.ToInt64(claimRow["MaterialLotId"]);
                        StockLotKey lot = _balance.ResolveLot(partNo, lotNo, false);
                        if (lot == null || lot.MaterialLotId != materialLotId)
                            throw new InvalidOperationException("LOT không khớp MaterialLotId của HU " + cartonId + ".");

                        decimal wipAvailable = _wipBalance.GetWipAvailableQuantity(lot, sourceSlotId);
                        if (wipAvailable < remaining)
                            throw new InvalidOperationException("WIP tại Slot nguồn " + sourceSlotId
                                + " chỉ còn " + wipAvailable.ToString("N3") + ", không đủ nhận HU.");

                        long inventoryTransactionId = _balance.Post(new StockLedgerEntry
                        {
                            MovementType = "MOVE",
                            Lot = lot,
                            Quantity = remaining,
                            FromSlotId = sourceSlotId,
                            FromStockState = "WIP",
                            ToSlotId = destinationSlotId,
                            ToStockState = "AVAILABLE",
                            ReferenceType = "PROD_OUT_RECEIPT",
                            ReferenceNo = receiptId.ToString(),
                            IdempotencyKey = "PROD-OUT-RECEIPT-" + receiptId.ToString(),
                            ActorCode = actorCode.Trim(),
                            OccurredAtUtc = DateTime.UtcNow
                        });

                        _db.ExecuteStoredProcedureNonQuery(_uow.Connection, _uow.Transaction,
                            "MES.usp_FVN_CustomerOrderPart_MoveSlotProjection",
                            new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                            new SqlParameter("@PartNo", SqlDbType.NVarChar, 100) { Value = partNo },
                            new SqlParameter("@MaterialLotId", SqlDbType.BigInt) { Value = materialLotId },
                            new SqlParameter("@FromSlotId", SqlDbType.Int) { Value = sourceSlotId },
                            new SqlParameter("@ToSlotId", SqlDbType.Int) { Value = destinationSlotId },
                            new SqlParameter("@Quantity", SqlDbType.Decimal) { Precision = 19, Scale = 6, Value = remaining });

                        _db.ExecuteStoredProcedureNonQuery(_uow.Connection, _uow.Transaction,
                            "MES.usp_FVN_ProductionOutput_ReceiptComplete",
                            new SqlParameter("@ReceiptId", SqlDbType.BigInt) { Value = receiptId },
                            new SqlParameter("@InventoryTransactionId", SqlDbType.BigInt) { Value = inventoryTransactionId },
                            new SqlParameter("@ActorCode", SqlDbType.NVarChar, 100) { Value = actorCode.Trim() });

                        receivedCount++;
                        totalQty += remaining;
                        lastInventoryTransactionId = inventoryTransactionId;
                    }

                    _uow.Commit();

                    var result = new DataTable();
                    // Legacy result column name retained for callers that consume this DataTable schema.
                    result.Columns.Add("PalletQr", typeof(string));
                    result.Columns.Add("TotalCartons", typeof(int));
                    result.Columns.Add("ReceivedCartons", typeof(int));
                    result.Columns.Add("AlreadyReceivedCartons", typeof(int));
                    result.Columns.Add("ReceivedQty", typeof(decimal));
                    result.Columns.Add("FirstReceiptId", typeof(long));
                    result.Columns.Add("LastInventoryTransactionId", typeof(long));
                    result.Rows.Add(handlingUnitQr.Trim(), cartons.Rows.Count, receivedCount,
                        alreadyReceivedCount, totalQty, firstReceiptId, lastInventoryTransactionId);
                    return result;
                }
                catch
                {
                    _uow.Rollback();
                    throw;
                }
            }
        }

        /// <summary>
        /// Pending production-output vouchers visible to the current user's FG warehouse scope.
        /// A Site-wide grant is unrestricted; an explicit WAREHOUSE policy is queried one
        /// location at a time so rows from other FG locations never reach the client.
        /// </summary>
        public DataTable GetPendingVouchers()
        {
            using (ActiveSiteStore.UseSite(_siteCode, "WAREHOUSE.RECEIPT"))
            {
                var session = AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
                var scope = session.ResolveScopeValues("WAREHOUSE.RECEIPT", "WAREHOUSE", _siteCode);
                var result = new DataTable();

                _uow.Begin();
                try
                {
                    if (scope.Unrestricted)
                    {
                        result = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                            "MES.usp_FVN_ProductionOutput_WarehouseWorklist",
                            new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                            new SqlParameter("@LocationNo", SqlDbType.NVarChar, 100) { Value = DBNull.Value });
                    }
                    else
                    {
                        foreach (string location in scope.Values)
                        {
                            AuthorizationGuard.DemandActionAndScope("WAREHOUSE.RECEIPT", "VIEW",
                                "WAREHOUSE", location, _siteCode);
                            DataTable part = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                                "MES.usp_FVN_ProductionOutput_WarehouseWorklist",
                                new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                                new SqlParameter("@LocationNo", SqlDbType.NVarChar, 100) { Value = location });
                            if (result.Columns.Count == 0) result = part.Clone();
                            foreach (DataRow row in part.Rows) result.ImportRow(row);
                        }
                    }
                    // ResolveScopeValues may be unrestricted through a Site/wildcard grant
                    // while a more specific Location DENY still exists. Apply the final
                    // per-row policy before returning any queue rows to the UI.
                    result = FilterRowsWarehouseScope(result);
                    _uow.Commit();
                    return result;
                }
                catch
                {
                    _uow.Rollback();
                    throw;
                }
            }
        }

        private DataTable FilterRowsWarehouseScope(DataTable rows)
        {
            if (rows == null) throw new InvalidOperationException("Không có dữ liệu phiếu nhận kho.");
            if (!rows.Columns.Contains("Kho nhận"))
                throw new InvalidOperationException("Kết quả truy vấn thiếu Location nhận; từ chối hiển thị để bảo đảm phân quyền.");

            var filtered = rows.Clone();
            var session = AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
            foreach (DataRow row in rows.Rows)
            {
                string location = Convert.ToString(row["Kho nhận"]);
                if (!string.IsNullOrWhiteSpace(location)
                    && session.HasDataScope("WAREHOUSE.RECEIPT", "WAREHOUSE", location.Trim(), _siteCode))
                    filtered.ImportRow(row);
            }
            return filtered;
        }

        private void DemandRowsWarehouseScope(DataTable rows, string actionCode)
        {
            if (rows == null) throw new InvalidOperationException("Không có dữ liệu phiếu nhận kho.");
            if (!rows.Columns.Contains("Kho nhận"))
                throw new InvalidOperationException("Kết quả truy vấn thiếu Location nhận; từ chối hiển thị để bảo đảm phân quyền.");
            foreach (DataRow row in rows.Rows)
            {
                string location = Convert.ToString(row["Kho nhận"]);
                if (string.IsNullOrWhiteSpace(location))
                    throw new UnauthorizedAccessException("Phiếu nhận kho chưa có Location FG đích hợp lệ.");
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.RECEIPT", actionCode,
                    "WAREHOUSE", location.Trim(), _siteCode);
            }
        }

        private string GetLocationNo(int slotId)
        {
            using (var command = new SqlCommand(@"
SELECT sm.LocationNo
FROM dbo.FVN_SlotMesLocation sm
JOIN dbo.FVN_InventoryAreaSlot a
  ON a.SiteCode=sm.SiteCode AND a.SlotId=sm.SlotId
WHERE sm.SiteCode=@SiteCode AND sm.SlotId=@SlotId
  AND sm.IsPrimary=1 AND sm.IsActive=1 AND a.IsActive=1 AND a.AreaCode='FG';",
                _uow.Connection, _uow.Transaction))
            {
                command.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = _siteCode;
                command.Parameters.Add("@SlotId", SqlDbType.Int).Value = slotId;
                object value = command.ExecuteScalar();
                string location = value == null || value == DBNull.Value ? null : Convert.ToString(value);
                if (string.IsNullOrWhiteSpace(location))
                    throw new InvalidOperationException("Không xác định được Location FG của Slot đích " + slotId + ".");
                return location.Trim();
            }
        }

        public void Dispose()
        {
            _uow.Dispose();
        }
    }
}
