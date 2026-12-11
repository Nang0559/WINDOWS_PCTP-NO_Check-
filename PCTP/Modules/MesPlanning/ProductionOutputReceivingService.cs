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

        public DataTable Receive(string voucherOrPalletQr, string cartonQr, decimal receiveQty,
            string actorCode, string idempotencyKey)
        {
            if (receiveQty <= 0 || receiveQty != decimal.Truncate(receiveQty) || receiveQty > int.MaxValue)
                throw new ArgumentOutOfRangeException(nameof(receiveQty), "Số lượng nhận phải là số nguyên dương trong giới hạn hỗ trợ.");
            if (string.IsNullOrWhiteSpace(voucherOrPalletQr) || string.IsNullOrWhiteSpace(cartonQr))
                throw new ArgumentException("Cần quét QR phiếu/Pallet và QR thùng.");
            if (string.IsNullOrWhiteSpace(actorCode))
                throw new ArgumentException("ActorCode là bắt buộc.", nameof(actorCode));
            if (string.IsNullOrWhiteSpace(idempotencyKey))
                throw new ArgumentException("IdempotencyKey là bắt buộc.", nameof(idempotencyKey));

            using (ActiveSiteStore.UseSite(_siteCode, "WAREHOUSE.RECEIPT"))
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.RECEIPT", "CONFIRM", "SITE", _siteCode, _siteCode);
                _uow.Begin();
                try
                {
                    DataTable claim = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_ReceiptClaim",
                        new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                        new SqlParameter("@VoucherOrPalletQr", SqlDbType.NVarChar, 120) { Value = voucherOrPalletQr.Trim() },
                        new SqlParameter("@CartonQr", SqlDbType.NVarChar, 120) { Value = cartonQr.Trim() },
                        new SqlParameter("@ReceiveQty", SqlDbType.Decimal) { Precision = 19, Scale = 6, Value = receiveQty },
                        new SqlParameter("@ActorCode", SqlDbType.NVarChar, 100) { Value = actorCode.Trim() },
                        new SqlParameter("@IdempotencyKey", SqlDbType.NVarChar, 180) { Value = idempotencyKey.Trim() });

                    if (claim.Rows.Count == 0)
                        throw new InvalidOperationException("SQL không trả về kết quả xác nhận nhận kho.");

                    DataRow claimRow = claim.Rows[0];
                    bool alreadyPosted = claim.Columns.Contains("AlreadyPosted")
                        && claimRow["AlreadyPosted"] != DBNull.Value
                        && Convert.ToBoolean(claimRow["AlreadyPosted"]);
                    if (alreadyPosted)
                    {
                        _uow.Commit();
                        return claim;
                    }

                    long receiptId = Convert.ToInt64(claimRow["ReceiptId"]);
                    int sourceSlotId = Convert.ToInt32(claimRow["SourceSlotId"]);
                    int targetSlotId = Convert.ToInt32(claimRow["TargetSlotId"]);
                    string partNo = Convert.ToString(claimRow["PartNo"]);
                    string lotNo = Convert.ToString(claimRow["LotNo"]);
                    long materialLotId = Convert.ToInt64(claimRow["MaterialLotId"]);

                    StockLotKey lot = _balance.ResolveLot(partNo, lotNo, false);
                    if (lot == null || lot.MaterialLotId != materialLotId)
                        throw new InvalidOperationException("LOT không khớp MaterialLotId của pallet/carton đã claim.");

                    decimal wipAvailable = _wipBalance.GetWipAvailableQuantity(lot, sourceSlotId);
                    if (wipAvailable < receiveQty)
                        throw new InvalidOperationException("WIP tại Slot nguồn " + sourceSlotId
                            + " chỉ còn " + wipAvailable.ToString("N3") + ", không đủ nhận " + receiveQty.ToString("N3") + ".");

                    // Canonical ledger MOVE only; no legacy slot side-write.
                    long inventoryTransactionId = _balance.Post(new StockLedgerEntry
                    {
                        MovementType = "MOVE",
                        Lot = lot,
                        Quantity = receiveQty,
                        FromSlotId = sourceSlotId,
                        FromStockState = "WIP",
                        ToSlotId = targetSlotId,
                        ToStockState = "AVAILABLE",
                        ReferenceType = "PROD_OUT_RECEIPT",
                        ReferenceNo = receiptId.ToString(),
                        IdempotencyKey = "PROD-OUT-RECEIPT-" + receiptId.ToString(),
                        ActorCode = actorCode.Trim(),
                        OccurredAtUtc = DateTime.UtcNow
                    });

                    _db.ExecuteStoredProcedureNonQuery(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_ReceiptComplete",
                        new SqlParameter("@ReceiptId", SqlDbType.BigInt) { Value = receiptId },
                        new SqlParameter("@InventoryTransactionId", SqlDbType.BigInt) { Value = inventoryTransactionId },
                        new SqlParameter("@ActorCode", SqlDbType.NVarChar, 100) { Value = actorCode.Trim() });

                    _uow.Commit();

                    claimRow["ReceiptStatus"] = "POSTED";
                    claimRow["InventoryTransactionId"] = inventoryTransactionId;
                    claimRow["AlreadyPosted"] = false;
                    return claim;
                }
                catch
                {
                    _uow.Rollback();
                    throw;
                }
            }
        }

        /// <summary>Danh sách thùng của phiếu (quét QR phiếu hoặc QR một Pallet thuộc phiếu).</summary>
        public DataTable GetCartons(string voucherOrPalletQr)
        {
            using (ActiveSiteStore.UseSite(_siteCode, "WAREHOUSE.RECEIPT"))
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.RECEIPT", "VIEW", "SITE", _siteCode, _siteCode);
                _uow.Begin();
                try
                {
                    DataTable table = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_VoucherCartons",
                        new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                        new SqlParameter("@QrPayload", SqlDbType.NVarChar, 120) { Value = voucherOrPalletQr.Trim() });
                    _uow.Commit();
                    return table;
                }
                catch
                {
                    _uow.Rollback();
                    throw;
                }
            }
        }

        /// <summary>Phiếu chỉ in một loại tem: từ một QR suy ra cặp QR phiếu + thùng.</summary>
        public DataTable ResolveScan(string qr)
        {
            using (ActiveSiteStore.UseSite(_siteCode, "WAREHOUSE.RECEIPT"))
            {
                AuthorizationGuard.DemandActionAndScope("WAREHOUSE.RECEIPT", "VIEW", "SITE", _siteCode, _siteCode);
                _uow.Begin();
                try
                {
                    DataTable table = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_ResolveScan",
                        new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                        new SqlParameter("@Qr", SqlDbType.NVarChar, 120) { Value = qr.Trim() });
                    _uow.Commit();
                    return table;
                }
                catch { _uow.Rollback(); throw; }
            }
        }

        public void Dispose()
        {
            _uow.Dispose();
        }
    }
}
