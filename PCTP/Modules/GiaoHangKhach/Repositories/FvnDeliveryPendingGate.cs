using System;
using System.Data;
using System.Data.SqlClient;
using PCTP.Modules.GiaoHangKhach.Contracts.Delivery;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Shared.Common;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>
    /// Closes the canonical MES delivery staging lines created by migration 112/114.
    /// Runs only inside DeliveryStockCommandHandler's transaction and archives to
    /// FVN_LUUPHIEUGIAOHANG. Unlike DeliveryTmpPendingGate, it does not touch legacy
    /// TMPPHIEUGIAOHANG/LUUPHIEUGIAOHANG or delete QR rows.
    /// </summary>
    public sealed class FvnDeliveryPendingGate : SqlRepositoryBase, IDeliveryPendingGate
    {
        private readonly ISiteContext _site;

        protected override string AmbientSiteCode => _site.SiteCode;

        public FvnDeliveryPendingGate(PhieuSqlExecutor db, IUnitOfWork uow, ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
        }

        public int ClosePending(DeliveryStockCommand command)
        {
            if (command == null) throw new ArgumentNullException(nameof(command));
            if (!HasTransaction)
                throw new InvalidOperationException("FvnDeliveryPendingGate must run inside the delivery command transaction.");
            if (string.IsNullOrWhiteSpace(_site.SiteCode))
                throw new InvalidOperationException("SiteCode is required; delivery close is fail-closed.");

            int closed = 0;
            foreach (int stt in command.PendingStt)
            {
                DataTable rows = LoadData(
                    @"SELECT TOP (1) TmpLineId,STT,CUA,TRUYEN,MAHANG,TENHANG,LOT,DV,SOLUONG,
                             NGAYGIAO,GIOGIAO,STATUS,TTPHIEU,NHAMAY,GIOGIAOFCC,GEAR,HOP,
                             STATUSDOC,Note,PO_NO,PO_ITEM,PartNo
                      FROM dbo.FVN_DeliveryTmpLine WITH (UPDLOCK,HOLDLOCK)
                      WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer
                        AND STT=@stt AND STATUSDOC=N'OK' AND NULLIF(LOT,N'') IS NOT NULL
                        AND NULLIF(PartNo,N'') IS NOT NULL AND ISNULL(STATUS,N'NG')<>N'OK'",
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                    new SqlParameter("@kind", SqlDbType.VarChar, 20) { Value = command.DeliveryKind },
                    new SqlParameter("@customer", SqlDbType.NVarChar, 30) { Value = command.CustomerCode },
                    new SqlParameter("@stt", SqlDbType.Int) { Value = stt });

                if (rows.Rows.Count != 1)
                    break;

                DataRow row = rows.Rows[0];
                object deliveryId = ExecuteScalar(
                    @"INSERT dbo.FVN_LUUPHIEUGIAOHANG
                        (SiteCode,STT,CUA,TRUYEN,MAHANG,TENHANG,LOT,DV,SOLUONG,NGAYGIAO,GIOGIAO,
                         STATUS,TTPHIEU,NHAMAY,GIOGIAOFCC,GearYMVN,HOP,STATUSDOC,Note,PO_NO,PO_ITEM,
                         PartNo,CustomerCode,SourceDocumentNo)
                      OUTPUT INSERTED.DeliveryRowId
                      VALUES
                        (@site,@stt,@cua,@truyen,@mahang,@tenhang,@lot,@dv,@qty,@ngay,@gio,
                         N'OK',@ttphieu,@nm,@giofcc,@gear,@hop,N'OK',@note,@pono,@poitem,
                         @part,@customer,@reference);",
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                    new SqlParameter("@stt", SqlDbType.SmallInt) { Value = Convert.ToInt16(row["STT"]) },
                    Param("@cua", 100, row["CUA"]), Param("@truyen", 100, row["TRUYEN"]),
                    Param("@mahang", 100, row["MAHANG"]), Param("@tenhang", 120, row["TENHANG"]),
                    Param("@lot", 500, row["LOT"]), Param("@dv", 100, row["DV"]),
                    new SqlParameter("@qty", SqlDbType.Int) { Value = Convert.ToInt32(row["SOLUONG"]) },
                    new SqlParameter("@ngay", SqlDbType.SmallDateTime) { Value = row["NGAYGIAO"] == DBNull.Value ? (object)DBNull.Value : Convert.ToDateTime(row["NGAYGIAO"]) },
                    Param("@gio", 100, row["GIOGIAO"]), Param("@ttphieu", 100, row["TTPHIEU"]),
                    Param("@nm", 120, row["NHAMAY"]), Param("@giofcc", 100, row["GIOGIAOFCC"]),
                    Param("@gear", 100, row["GEAR"]), new SqlParameter("@hop", SqlDbType.Int) { Value = row["HOP"] == DBNull.Value ? (object)DBNull.Value : Convert.ToInt32(row["HOP"]) },
                    Param("@note", 500, row["Note"]), Param("@pono", 400, row["PO_NO"]), Param("@poitem", 400, row["PO_ITEM"]),
                    Param("@part", 100, row["PartNo"]), Param("@customer", 60, command.CustomerCode),
                    Param("@reference", 100, command.DeliveryReference));

                if (deliveryId == null || deliveryId == DBNull.Value)
                    throw new InvalidOperationException("FVN delivery archive did not return DeliveryRowId.");
                long id = Convert.ToInt64(deliveryId);

                int changed = ExecuteNonQuery(
                    @"UPDATE dbo.FVN_DeliveryTmpLine
                      SET STATUS=N'OK',STATUSDOC=N'OK'
                      WHERE TmpLineId=@id AND SiteCode=@site AND ISNULL(STATUS,N'NG')<>N'OK'",
                    new SqlParameter("@id", SqlDbType.BigInt) { Value = Convert.ToInt64(row["TmpLineId"]) },
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode });
                if (changed != 1)
                    throw new InvalidOperationException("Delivery staging line changed during confirmation; rollback.");

                int ledgerChanged = ExecuteNonQuery(
                    @"UPDATE dbo.FVN_DeliveryCommandLedger
                      SET DeliveryRowId=@delivery
                      WHERE SiteCode=@site AND BusinessKey=@key AND DeliveryRowId IS NULL",
                    new SqlParameter("@delivery", SqlDbType.BigInt) { Value = id },
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                    new SqlParameter("@key", SqlDbType.NVarChar, 200) { Value = command.BusinessKey });
                if (ledgerChanged != 1)
                    throw new InvalidOperationException("Delivery ledger row is missing or already linked; rollback.");

                int qrLinked = ExecuteNonQuery(
                    @"UPDATE dbo.FVN_DeliveryCommandQr
                      SET DeliveryRowId=@delivery
                      WHERE SiteCode=@site AND LedgerId=(SELECT Id FROM dbo.FVN_DeliveryCommandLedger WHERE SiteCode=@site AND BusinessKey=@key)
                        AND DeliveryRowId IS NULL",
                    new SqlParameter("@delivery", SqlDbType.BigInt) { Value = id },
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                    new SqlParameter("@key", SqlDbType.NVarChar, 200) { Value = command.BusinessKey });
                if (qrLinked == 0)
                    throw new InvalidOperationException("No claimed QR was linked to the delivery archive; rollback.");

                closed++;
            }
            return closed;
        }

        private static SqlParameter Param(string name, int size, object value)
            => new SqlParameter(name, SqlDbType.NVarChar, size) { Value = value == null ? DBNull.Value : value };
    }
}
