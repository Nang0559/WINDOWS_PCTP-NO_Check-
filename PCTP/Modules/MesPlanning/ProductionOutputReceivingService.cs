using System;
using System.Data;
using System.Data.SqlClient;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Stock;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.KhoCore.Application.Services;
using PCTP.Modules.KhoVatLy.Repositories;
using PCTP.Shared.Common;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Posts a production output receipt through KhoCore and completes the receipt record
    /// in the same UnitOfWork transaction. The caller never writes InventoryBalance/Transaction.
    /// </summary>
    public sealed class ProductionOutputReceivingService : IDisposable
    {
        private readonly string _siteCode;
        private readonly PhieuSqlExecutor _db;
        private readonly UnitOfWork _uow;
        private readonly IStockMovementService _stockMovement;

        public ProductionOutputReceivingService(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode))
                throw new ArgumentException("SiteCode is required.", nameof(siteCode));
            _siteCode = siteCode.Trim().ToUpperInvariant();

            var provider = new SQLPROVIDER();
            _db = new PhieuSqlExecutor(provider);
            _uow = new UnitOfWork(provider);

            var balance = new MesStockBalanceRepository(_db, _uow, AppSettingsSiteContext.Default);
            var slots = new BulkStockSlotRepository(_db, _uow);
            _stockMovement = new StockMovementService(balance, slots, null, _uow);
        }

        public DataTable Receive(string voucherOrPalletQr, string cartonQr, decimal receiveQty,
            string actorCode, string idempotencyKey)
        {
            if (receiveQty <= 0 || receiveQty != decimal.Truncate(receiveQty) || receiveQty > int.MaxValue)
                throw new ArgumentOutOfRangeException(nameof(receiveQty), "Số lượng nhận phải là số nguyên dương trong giới hạn hỗ trợ.");
            if (string.IsNullOrWhiteSpace(voucherOrPalletQr) || string.IsNullOrWhiteSpace(cartonQr))
                throw new ArgumentException("Cần quét QR phiếu/Pallet và QR thùng.");
            if (string.IsNullOrWhiteSpace(idempotencyKey))
                throw new ArgumentException("IdempotencyKey là bắt buộc.", nameof(idempotencyKey));

            using (ActiveSiteStore.UseSite(_siteCode, "WAREHOUSE.RECEIPT"))
            {
                _uow.Begin();
                try
                {
                    DataTable claim = _db.ExecuteStoredProcedure(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_ReceiptClaim",
                        new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = _siteCode },
                        new SqlParameter("@VoucherOrPalletQr", SqlDbType.NVarChar, 120) { Value = voucherOrPalletQr.Trim() },
                        new SqlParameter("@CartonQr", SqlDbType.NVarChar, 120) { Value = cartonQr.Trim() },
                        new SqlParameter("@ReceiveQty", SqlDbType.Decimal) { Precision = 19, Scale = 6, Value = receiveQty },
                        new SqlParameter("@ActorCode", SqlDbType.NVarChar, 100) { Value = actorCode ?? string.Empty },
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

                    var movement = _stockMovement.Receive(new StockMovementRequest
                    {
                        MovementType = StockMovementRequest.Types.ReceiveFromWip,
                        SourceSlotId = sourceSlotId,
                        TargetSlotId = targetSlotId,
                        ItemCode = partNo,
                        LotNo = lotNo,
                        Quantity = Convert.ToInt32(receiveQty),
                        ReferenceType = "PROD_OUT_RECEIPT",
                        ReferenceId = receiptId.ToString(),
                        // The HU QR was validated by ReceiptClaim and is stored via CartonId.
                        // Do not feed it to the one-time movement QR guard: one sealed carton may be received in several partial receipts.
                        PerformedBy = actorCode
                    });

                    if (movement == null || !movement.Success || !movement.InventoryTransactionId.HasValue)
                        throw new InvalidOperationException(movement == null
                            ? "KhoCore không trả kết quả MOVE."
                            : movement.Message ?? "Không ghi được MOVE từ WIP sang FG.");

                    _db.ExecuteStoredProcedureNonQuery(_uow.Connection, _uow.Transaction,
                        "MES.usp_FVN_ProductionOutput_ReceiptComplete",
                        new SqlParameter("@ReceiptId", SqlDbType.BigInt) { Value = receiptId },
                        new SqlParameter("@InventoryTransactionId", SqlDbType.BigInt) { Value = movement.InventoryTransactionId.Value },
                        new SqlParameter("@ActorCode", SqlDbType.NVarChar, 100) { Value = actorCode ?? string.Empty });

                    _uow.Commit();

                    claimRow["ReceiptStatus"] = "POSTED";
                    claimRow["InventoryTransactionId"] = movement.InventoryTransactionId.Value;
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

        public void Dispose()
        {
            _uow.Dispose();
        }
    }
}
