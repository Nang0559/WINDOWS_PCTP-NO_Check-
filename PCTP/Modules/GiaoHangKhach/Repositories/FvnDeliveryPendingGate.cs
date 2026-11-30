using System;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using PCTP.Modules.GiaoHangKhach.Contracts.Delivery;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Shared.Common;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    /// <summary>
    /// Closes the canonical MES delivery staging lines created by migration 112/114.
    /// Runs only inside DeliveryStockCommandHandler's transaction and archives to
    /// FVN_LUUPHIEUGIAOHANG. Unlike DeliveryTmpPendingGate, it does not touch legacy
    /// TMPPHIEUGIAOHANG/LUUPHIEUGIAOHANG. Claimed QR payloads are archived before removal from the active stream.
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

            ValidateCommandMatchesStaging(command);
            object ledgerValue = ExecuteScalar(
                "SELECT Id FROM dbo.FVN_DeliveryCommandLedger WITH (UPDLOCK,HOLDLOCK) WHERE SiteCode=@site AND BusinessKey=@key",
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                new SqlParameter("@key", SqlDbType.NVarChar, 200) { Value = command.BusinessKey });
            if (ledgerValue == null || ledgerValue == DBNull.Value)
                throw new InvalidOperationException("Delivery command ledger row is missing; rollback.");
            int ledgerId = Convert.ToInt32(ledgerValue);
            string qrTable = command.QrStream == "DB" ? "FVN_DocQrCodeDb" : "FVN_DocQrCode";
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
                string lotPayload = Convert.ToString(row["LOT"]);
                if (lotPayload.Length > 500)
                    throw new InvalidOperationException("Delivery LOT payload exceeds FVN_LUUPHIEUGIAOHANG.LOT capacity; rollback without truncation.");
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

                int linkedDelivery = ExecuteNonQuery(
                    @"INSERT dbo.FVN_DeliveryCommandDeliveryRow(SiteCode,LedgerId,DeliveryRowId)
                      VALUES(@site,@ledger,@delivery)",
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                    new SqlParameter("@ledger", SqlDbType.Int) { Value = ledgerId },
                    new SqlParameter("@delivery", SqlDbType.BigInt) { Value = id });
                if (linkedDelivery != 1)
                    throw new InvalidOperationException("Delivery command-to-row link was not created; rollback.");

                int qrLinked = ExecuteNonQuery(
                    @"UPDATE c SET DeliveryRowId=@delivery
                      FROM dbo.FVN_DeliveryCommandQr c
                      WHERE c.SiteCode=@site AND c.LedgerId=@ledger AND c.DeliveryRowId IS NULL
                        AND EXISTS
                        (
                            SELECT 1 FROM dbo." + qrTable + @" q
                            WHERE q.SiteCode=c.SiteCode
                              AND q.QrRowId=TRY_CONVERT(bigint,SUBSTRING(c.QrKey,CHARINDEX(N':',c.QrKey)+1,450))
                              AND LEFT(c.QrKey,LEN(@stream)+1)=CONVERT(nvarchar(10),@stream)+N':'
                              AND q.STTBAN=@stt AND q.MAHANGFCC=@customerPart
                              AND q.PartNoFcc=c.PartNo AND q.KETQUA=N'DG'
                        )",
                    new SqlParameter("@delivery", SqlDbType.BigInt) { Value = id },
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                    new SqlParameter("@ledger", SqlDbType.Int) { Value = ledgerId },
                    new SqlParameter("@stream", SqlDbType.VarChar, 10) { Value = command.QrStream },
                    new SqlParameter("@stt", SqlDbType.Int) { Value = stt },
                    new SqlParameter("@customerPart", SqlDbType.NVarChar, 100) { Value = Convert.ToString(row["MAHANG"]) });
                if (qrLinked == 0)
                    throw new InvalidOperationException("No claimed QR for STT=" + stt + " was linked to its delivery row; rollback.");

                closed++;
            }
            if (closed != command.PendingStt.Count)
                throw new InvalidOperationException("Not all canonical delivery lines were archived; rollback.");

            if (command.PendingStt.Count == 1)
            {
                int headerLink = ExecuteNonQuery(
                    @"UPDATE dbo.FVN_DeliveryCommandLedger
                      SET DeliveryRowId=(SELECT DeliveryRowId FROM dbo.FVN_DeliveryCommandDeliveryRow WHERE SiteCode=@site AND LedgerId=@ledger)
                      WHERE SiteCode=@site AND Id=@ledger AND DeliveryRowId IS NULL",
                    new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                    new SqlParameter("@ledger", SqlDbType.Int) { Value = ledgerId });
                if (headerLink != 1)
                    throw new InvalidOperationException("Single-row delivery ledger link failed; rollback.");
            }

            ArchiveAndRemoveClaimedQr(command, ledgerId, qrTable);
            return closed;
        }

        private void ArchiveAndRemoveClaimedQr(DeliveryStockCommand command, int ledgerId, string qrTable)
        {
            var qrIds = command.Parts.SelectMany(p => p.QrKeys)
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .Select(x =>
                {
                    long id;
                    string prefix = command.QrStream + ":";
                    if (x == null || !x.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)
                        || !long.TryParse(x.Substring(prefix.Length), out id) || id <= 0)
                        throw new InvalidOperationException("Canonical QR claim key must be stream-prefixed QrRowId.");
                    return id;
                }).ToList();
            if (qrIds.Count == 0)
                throw new InvalidOperationException("Delivery command has no QR rows to archive.");

            var names = new System.Collections.Generic.List<string>();
            var parameters = new System.Collections.Generic.List<SqlParameter>
            {
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                new SqlParameter("@ledger", SqlDbType.Int) { Value = ledgerId },
                new SqlParameter("@stream", SqlDbType.VarChar, 10) { Value = command.QrStream },
                new SqlParameter("@expected", SqlDbType.Int) { Value = qrIds.Count }
            };
            for (int i = 0; i < qrIds.Count; i++)
            {
                string name = "@qr" + i;
                names.Add(name);
                parameters.Add(new SqlParameter(name, SqlDbType.BigInt) { Value = qrIds[i] });
            }
            string idFilter = string.Join(",", names);
            string source = "dbo." + qrTable;
            object archivedValue = ExecuteScalar(
                @"DECLARE @n int;
                  INSERT dbo.FVN_DeliveryQrArchive
                    (SiteCode,QrStream,QrRowId,DeliveryRowId,LOTFCC,MAHANGFCC,SLTEMFCC,LOTHVN,MAHANGHVN,SLTEMHVN,
                     [STATUS],MAFCC,STT,KETQUA,CUA,TRUYEN,GIO,STTBAN,SUALOTHVN,SourceTgluu,FindTem,SOPHIEU,
                     PartNoFcc,PartNoHvn,SourceCreatedAtUtc)
                  SELECT @site,@stream,q.QrRowId,c.DeliveryRowId,q.LOTFCC,q.MAHANGFCC,q.SLTEMFCC,q.LOTHVN,q.MAHANGHVN,q.SLTEMHVN,
                         q.[STATUS],q.MAFCC,q.STT,q.KETQUA,q.CUA,q.TRUYEN,q.GIO,q.STTBAN,q.SUALOTHVN,
                         CONVERT(binary(8),q.TGLUU),q.FindTem,q.SOPHIEU,q.PartNoFcc,q.PartNoHvn,q.CreatedAtUtc
                  FROM " + source + @" q
                  JOIN dbo.FVN_DeliveryCommandQr c
                    ON c.SiteCode=q.SiteCode AND c.LedgerId=@ledger
                   AND c.QrKey=CONVERT(nvarchar(10),@stream)+N':' + CONVERT(nvarchar(450),q.QrRowId) AND c.PartNo=q.PartNoFcc
                   AND c.DeliveryRowId IS NOT NULL
                  WHERE q.SiteCode=@site AND q.QrRowId IN (" + idFilter + @") AND q.KETQUA=N'DG';
                  SET @n=@@ROWCOUNT;
                  IF @n<>@expected THROW 52193,N'Không lưu đủ QR vào archive; huỷ command.',1;
                  DELETE q FROM " + source + @" q
                  JOIN dbo.FVN_DeliveryCommandQr c
                    ON c.SiteCode=q.SiteCode AND c.LedgerId=@ledger
                   AND c.QrKey=CONVERT(nvarchar(10),@stream)+N':' + CONVERT(nvarchar(450),q.QrRowId) AND c.PartNo=q.PartNoFcc
                   AND c.DeliveryRowId IS NOT NULL
                  WHERE q.SiteCode=@site AND q.QrRowId IN (" + idFilter + @") AND q.KETQUA=N'DG';
                  IF @@ROWCOUNT<>@n THROW 52194,N'Xóa QR nguồn không khớp số đã archive; huỷ command.',1;
                  SELECT @n;",
                parameters.ToArray());
            if (archivedValue == null || archivedValue == DBNull.Value || Convert.ToInt32(archivedValue) != qrIds.Count)
                throw new InvalidOperationException("Not all claimed QR rows were archived and removed from the active stream; rollback.");
        }

        private void ValidateCommandMatchesStaging(DeliveryStockCommand command)
        {
            var names = new System.Collections.Generic.List<string>();
            var parameters = new System.Collections.Generic.List<SqlParameter>
            {
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = _site.SiteCode },
                new SqlParameter("@kind", SqlDbType.VarChar, 20) { Value = command.DeliveryKind },
                new SqlParameter("@customer", SqlDbType.NVarChar, 30) { Value = command.CustomerCode }
            };
            for (int i = 0; i < command.PendingStt.Count; i++)
            {
                string name = "@stt" + i;
                names.Add(name);
                parameters.Add(new SqlParameter(name, SqlDbType.Int) { Value = command.PendingStt[i] });
            }
            DataTable rows = LoadData(
                @"SELECT STT,PartNo,SOLUONG,LOT FROM dbo.FVN_DeliveryTmpLine WITH (UPDLOCK,HOLDLOCK)
                  WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer
                    AND STT IN (" + string.Join(",", names) + @")
                    AND STATUSDOC=N'OK' AND ISNULL(STATUS,N'NG')<>N'OK'",
                parameters.ToArray());
            if (rows.Rows.Count != command.PendingStt.Count)
                throw new InvalidOperationException("Canonical staging rows changed or are no longer pending; rollback delivery.");

            var expected = new System.Collections.Generic.List<ExpectedLot>();
            int stagedQty = 0;
            foreach (DataRow row in rows.Rows)
            {
                string partNo = Convert.ToString(row["PartNo"]).Trim();
                int quantity = Convert.ToInt32(row["SOLUONG"]);
                stagedQty = checked(stagedQty + quantity);
                if (partNo.Length == 0 || quantity <= 0)
                    throw new InvalidOperationException("Canonical staging has invalid PartNo/quantity.");
                int lotTotal = 0;
                foreach (var token in ParseLotPayload(Convert.ToString(row["LOT"])))
                {
                    lotTotal = checked(lotTotal + token.Quantity);
                    ExpectedLot existing = expected.FirstOrDefault(x =>
                        string.Equals(x.PartNo, partNo, StringComparison.OrdinalIgnoreCase) &&
                        string.Equals(x.LotNo, token.LotNo, StringComparison.OrdinalIgnoreCase));
                    if (existing == null) expected.Add(new ExpectedLot(partNo, token.LotNo, token.Quantity));
                    else existing.Quantity = checked(existing.Quantity + token.Quantity);
                }
                if (lotTotal != quantity)
                    throw new InvalidOperationException("Staging LOT quantity does not equal SOLUONG for STT=" + row["STT"] + ".");
            }

            var actual = new System.Collections.Generic.List<ExpectedLot>();
            foreach (var part in command.Parts)
                foreach (var lot in part.Lots)
                {
                    ExpectedLot existing = actual.FirstOrDefault(x =>
                        string.Equals(x.PartNo, part.PartCode, StringComparison.OrdinalIgnoreCase) &&
                        string.Equals(x.LotNo, lot.StockTpLotKey, StringComparison.OrdinalIgnoreCase));
                    if (existing == null) actual.Add(new ExpectedLot(part.PartCode, lot.StockTpLotKey, lot.Quantity));
                    else existing.Quantity = checked(existing.Quantity + lot.Quantity);
                }

            var consumedActual = new System.Collections.Generic.HashSet<ExpectedLot>();
            foreach (ExpectedLot expectedLot in expected)
            {
                var matches = actual.Where(x =>
                    string.Equals(x.PartNo, expectedLot.PartNo, StringComparison.OrdinalIgnoreCase) &&
                    PCTP.Common.LotCodeHelper.AreLotKeysEquivalent(x.LotNo, expectedLot.LotNo)).ToList();
                if (matches.Count != 1 || matches[0].Quantity != expectedLot.Quantity || !consumedActual.Add(matches[0]))
                    throw new InvalidOperationException("Command LOT/Part allocation no longer matches canonical staging; rollback.");
            }
            if (consumedActual.Count != actual.Count)
                throw new InvalidOperationException("Command contains a LOT allocation not present in canonical staging; rollback.");
            if (stagedQty != command.TotalQuantity)
                throw new InvalidOperationException("Command quantity no longer matches canonical staging; rollback.");
        }

        private static System.Collections.Generic.List<LotPayload> ParseLotPayload(string payload)
        {
            var result = new System.Collections.Generic.List<LotPayload>();
            foreach (string raw in (payload ?? string.Empty).Split(','))
            {
                string token = raw.Trim();
                if (token.Length == 0) continue;
                int dash = token.LastIndexOf('-');
                int qty;
                if (dash <= 0 || dash == token.Length - 1
                    || !int.TryParse(token.Substring(dash + 1).Trim(), out qty) || qty <= 0)
                    throw new InvalidOperationException("Invalid canonical LOT token: " + token);
                result.Add(new LotPayload(token.Substring(0, dash).Trim(), qty));
            }
            if (result.Count == 0) throw new InvalidOperationException("Canonical LOT payload is empty.");
            return result;
        }

        private static void AddQty(System.Collections.Generic.Dictionary<string, int> values, string key, int qty)
        {
            int current;
            values[key] = values.TryGetValue(key, out current) ? checked(current + qty) : qty;
        }

        private sealed class ExpectedLot
        {
            public string PartNo { get; private set; }
            public string LotNo { get; private set; }
            public int Quantity { get; set; }
            public ExpectedLot(string partNo, string lotNo, int quantity)
            { PartNo = partNo; LotNo = lotNo; Quantity = quantity; }
        }

        private sealed class LotPayload
        {
            public string LotNo { get; private set; }
            public int Quantity { get; private set; }
            public LotPayload(string lotNo, int quantity) { LotNo = lotNo; Quantity = quantity; }
        }

        private static SqlParameter Param(string name, int size, object value)
            => new SqlParameter(name, SqlDbType.NVarChar, size) { Value = value == null ? DBNull.Value : value };
    }
}
