using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach.Contracts.Delivery;

namespace PCTP.Modules.GiaoHangKhach
{
    /// <summary>
    /// Builds an immutable stock command from canonical FVN delivery staging.
    /// Read-only: stock is changed only by DeliveryStockCommandHandler/IStockMovementService.
    /// QR keys are canonical QR row ids (QrRowId), not decoded QR text.
    /// </summary>
    public sealed class FvnDeliveryStockCommandFactory
    {
        private readonly string _siteCode;
        private readonly string _connectionString;

        public FvnDeliveryStockCommandFactory(string siteCode, string connectionString = null)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode is required.", nameof(siteCode));
            _siteCode = siteCode.Trim();
            _connectionString = connectionString ?? SQLPROVIDER.GetConfiguredConnection();
            if (string.IsNullOrWhiteSpace(_connectionString))
                throw new InvalidOperationException("Missing configured SQL connection string.");
        }

        public DeliveryStockCommand Build(string customerNo, string deliveryKind, string qrStream, string performedBy)
        {
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo is required.", nameof(customerNo));
            if (deliveryKind != "NORMAL" && deliveryKind != "SP" && deliveryKind != "DB" && deliveryKind != "CUSTOMER")
                throw new ArgumentException("DeliveryKind must be NORMAL, SP, DB or CUSTOMER.", nameof(deliveryKind));
            if (qrStream != "MAIN" && qrStream != "DB")
                throw new ArgumentException("QrStream must be MAIN or DB.", nameof(qrStream));
            if (string.IsNullOrWhiteSpace(performedBy)) throw new ArgumentException("PerformedBy is required.", nameof(performedBy));

            DataTable lines = Query(
                @"SELECT TmpLineId,STT,MAHANG,PartNo,TENHANG,GEAR,SOLUONG,LOT,PO_NO,PO_ITEM
                  FROM dbo.FVN_DeliveryTmpLine
                  WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer
                    AND STATUSDOC=N'OK' AND ISNULL(STATUS,N'NG')<>N'OK'
                    AND NULLIF(LOT,N'') IS NOT NULL AND NULLIF(PartNo,N'') IS NOT NULL
                  ORDER BY STT",
                P("@site", 30, _siteCode), P("@kind", 20, deliveryKind), P("@customer", 30, customerNo.Trim()));
            if (lines.Rows.Count == 0)
                throw new InvalidOperationException("Không có dòng staging đã claim QR/ghép LOT để xác nhận giao hàng.");

            string qrTable = qrStream == "DB" ? "FVN_DocQrCodeDb" : "FVN_DocQrCode";
            var parts = new Dictionary<string, PartBuild>(StringComparer.OrdinalIgnoreCase);
            var pendingStt = new List<int>();
            var fingerprint = new StringBuilder();
            int stagedTotal = 0;

            foreach (DataRow line in lines.Rows)
            {
                int stt = Convert.ToInt32(line["STT"]);
                int qty = Convert.ToInt32(line["SOLUONG"]);
                string customerPart = Convert.ToString(line["MAHANG"]).Trim();
                string partNo = Convert.ToString(line["PartNo"]).Trim();
                string lotPayload = Convert.ToString(line["LOT"]);
                if (stt <= 0 || qty <= 0 || customerPart.Length == 0 || partNo.Length == 0)
                    throw new InvalidOperationException("Staging row contains invalid STT/quantity/customer part/factory PartNo.");

                List<LotToken> lotTokens = ParseLotPayload(lotPayload);
                if (lotTokens.Sum(x => x.Quantity) != qty)
                    throw new InvalidOperationException("STT=" + stt + ": LOT payload total differs from SOLUONG.");

                DataTable qrRows = Query(
                    "SELECT QrRowId,ISNULL(SLTEMFCC,0) AS QrQty,PartNoFcc FROM dbo." + qrTable +
                    " WHERE SiteCode=@site AND MAHANGHVN=@customerPart AND STTBAN=@stt AND KETQUA=N'DG' AND PartNoFcc=@part ORDER BY QrRowId",
                    P("@site", 30, _siteCode), P("@customerPart", 100, customerPart),
                    new SqlParameter("@stt", SqlDbType.Int) { Value = stt }, P("@part", 100, partNo));
                int qrTotal = 0;
                foreach (DataRow qr in qrRows.Rows)
                {
                    int qrQty = Convert.ToInt32(qr["QrQty"]);
                    long qrId = Convert.ToInt64(qr["QrRowId"]);
                    if (qrQty <= 0) throw new InvalidOperationException("QR row " + qrId + " has non-positive FCC quantity.");
                    qrTotal = checked(qrTotal + qrQty);
                    fingerprint.Append("|QR:").Append(qrId.ToString(CultureInfo.InvariantCulture));
                }
                if (qrRows.Rows.Count == 0 || qrTotal != qty)
                    throw new InvalidOperationException("STT=" + stt + ": claimed QR quantity does not equal delivery quantity.");

                PartBuild part;
                if (!parts.TryGetValue(partNo, out part))
                {
                    part = new PartBuild(partNo, Convert.ToString(line["TENHANG"]), Convert.ToString(line["GEAR"]));
                    parts.Add(partNo, part);
                }
                else
                {
                    part.MergeDescription(Convert.ToString(line["TENHANG"]), Convert.ToString(line["GEAR"]));
                }
                foreach (DataRow qr in qrRows.Rows)
                    part.QrKeys.Add(qrStream + ":" + Convert.ToInt64(qr["QrRowId"]).ToString(CultureInfo.InvariantCulture));

                foreach (LotToken token in lotTokens)
                {
                    DataTable slotLots = LoadSlotLots(partNo, token.LotNo);
                    int remaining = token.Quantity;
                    foreach (DataRow slotLot in slotLots.Rows)
                    {
                        int available = slotLot["Quantity"] == DBNull.Value ? 0 : Convert.ToInt32(slotLot["Quantity"]);
                        if (available <= 0) continue;
                        int take = Math.Min(remaining, available);
                        string actualLot = Convert.ToString(slotLot["LotNo"]).Trim();
                        int slotLotId = Convert.ToInt32(slotLot["SlotLotId"]);
                        part.AddSlice(actualLot, slotLotId, take);
                        remaining -= take;
                        if (remaining == 0) break;
                    }
                    if (remaining > 0)
                        throw new InvalidOperationException("PART " + partNo + " LOT " + token.LotNo +
                            ": SlotLot projection cannot allocate " + token.Quantity + " (short " + remaining + ").");
                    fingerprint.Append("|LINE:").Append(line["TmpLineId"]).Append(':')
                        .Append(stt).Append(':').Append(partNo).Append(':').Append(token.LotNo).Append(':').Append(token.Quantity);
                }

                pendingStt.Add(stt);
                stagedTotal = checked(stagedTotal + qty);
            }

            var allocations = new List<DeliveryPartAllocation>();
            foreach (PartBuild part in parts.Values.OrderBy(x => x.PartNo, StringComparer.OrdinalIgnoreCase))
            {
                if (part.QrKeys.Count == 0)
                    throw new InvalidOperationException("PART " + part.PartNo + " has no QR claim keys.");
                var lotAllocations = new List<DeliveryLotAllocation>();
                int fifo = 0;
                foreach (Slice slice in part.Slices.Values
                    .OrderBy(x => PCTP.Common.LotCodeHelper.GetSearchKey(x.LotNo), StringComparer.OrdinalIgnoreCase)
                    .ThenBy(x => x.LotNo, StringComparer.OrdinalIgnoreCase)
                    .ThenBy(x => x.SlotLotId))
                {
                    lotAllocations.Add(new DeliveryLotAllocation(slice.LotNo, slice.LotNo, slice.SlotLotId, slice.Quantity, fifo++));
                }
                allocations.Add(new DeliveryPartAllocation(part.PartNo, part.Model, part.Gear, lotAllocations, part.QrKeys));
            }

            string digest = Sha256(_siteCode + "|" + deliveryKind + "|" + qrStream + "|" + customerNo.Trim() + fingerprint);
            string businessKey = "FVN-DELIVERY-" + digest;
            string reference = "FVN/" + deliveryKind + "/" + customerNo.Trim() + "/" + digest.Substring(0, 24);
            var command = new DeliveryStockCommand(businessKey, customerNo.Trim(), reference, performedBy.Trim(),
                DateTime.UtcNow, allocations, pendingStt.Distinct().OrderBy(x => x).ToList(), deliveryKind, qrStream);
            if (command.TotalQuantity != stagedTotal)
                throw new InvalidOperationException("Command quantity does not equal canonical staging quantity.");
            return command;
        }

        private DataTable LoadSlotLots(string partNo, string lotNo)
        {
            DataTable exact = Query(
                @"SELECT SlotLotId,SlotId,LotNo,Quantity FROM dbo.FVN_SlotLot
                  WHERE SiteCode=@site AND ItemCode=@part AND LotNo=@lot AND Quantity>0
                  ORDER BY SlotId,SlotLotId",
                P("@site", 30, _siteCode), P("@part", 100, partNo), P("@lot", 400, lotNo));
            if (exact.Rows.Count > 0) return exact;

            DataTable prefix = Query(
                @"SELECT SlotLotId,SlotId,LotNo,Quantity FROM dbo.FVN_SlotLot
                  WHERE SiteCode=@site AND ItemCode=@part AND LEFT(LotNo,CASE WHEN LEN(@lot)>=20 THEN 20 ELSE 13 END)
                    =LEFT(@lot,CASE WHEN LEN(@lot)>=20 THEN 20 ELSE 13 END) AND Quantity>0
                  ORDER BY SlotId,SlotLotId",
                P("@site", 30, _siteCode), P("@part", 100, partNo), P("@lot", 400, lotNo));
            var distinctLots = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow row in prefix.Rows)
                distinctLots.Add(Convert.ToString(row["LotNo"]).Trim());
            if (distinctLots.Count > 1)
                throw new InvalidOperationException("LOT key " + lotNo + " matches multiple physical LOT values; do not guess.");
            return prefix;
        }

        private DataTable Query(string sql, params SqlParameter[] parameters)
        {
            using (var cn = new SqlConnection(_connectionString))
            using (var cmd = new SqlCommand(sql, cn) { CommandTimeout = 60 })
            {
                foreach (SqlParameter parameter in parameters) cmd.Parameters.Add(parameter);
                var table = new DataTable();
                new SqlDataAdapter(cmd).Fill(table);
                return table;
            }
        }

        private static SqlParameter P(string name, int size, string value)
            => new SqlParameter(name, SqlDbType.NVarChar, size) { Value = (object)value ?? DBNull.Value };

        private static List<LotToken> ParseLotPayload(string payload)
        {
            var result = new List<LotToken>();
            foreach (string raw in (payload ?? string.Empty).Split(','))
            {
                string token = raw.Trim();
                if (token.Length == 0) continue;
                int dash = token.LastIndexOf('-');
                if (dash <= 0 || dash == token.Length - 1)
                    throw new InvalidOperationException("LOT token must use LOT-quantity format: " + token);
                string lot = token.Substring(0, dash).Trim();
                int qty;
                if (lot.Length == 0 || !int.TryParse(token.Substring(dash + 1).Trim(), NumberStyles.Integer,
                    CultureInfo.InvariantCulture, out qty) || qty <= 0)
                    throw new InvalidOperationException("Invalid LOT quantity token: " + token);
                result.Add(new LotToken(lot, qty));
            }
            if (result.Count == 0) throw new InvalidOperationException("LOT payload is empty.");
            return result;
        }

        private static string Sha256(string value)
        {
            using (SHA256 sha = SHA256.Create())
                return BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(value))).Replace("-", string.Empty);
        }

        private sealed class LotToken
        {
            public string LotNo { get; private set; }
            public int Quantity { get; private set; }
            public LotToken(string lotNo, int quantity) { LotNo = lotNo; Quantity = quantity; }
        }

        private sealed class PartBuild
        {
            public string PartNo { get; private set; }
            public string Model { get; private set; }
            public string Gear { get; private set; }
            public HashSet<string> QrKeys { get; } = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            public Dictionary<string, Slice> Slices { get; } = new Dictionary<string, Slice>(StringComparer.OrdinalIgnoreCase);

            public PartBuild(string partNo, string model, string gear)
            {
                PartNo = partNo;
                Model = model ?? string.Empty;
                Gear = gear ?? string.Empty;
            }

            public void MergeDescription(string model, string gear)
            {
                if (!string.Equals(Model, model ?? string.Empty, StringComparison.OrdinalIgnoreCase)) Model = string.Empty;
                if (!string.Equals(Gear, gear ?? string.Empty, StringComparison.OrdinalIgnoreCase)) Gear = string.Empty;
            }

            public void AddSlice(string lotNo, int slotLotId, int quantity)
            {
                string key = lotNo + "\u001f" + slotLotId.ToString(CultureInfo.InvariantCulture);
                Slice existing;
                if (Slices.TryGetValue(key, out existing))
                    existing.Quantity = checked(existing.Quantity + quantity);
                else
                    Slices.Add(key, new Slice(lotNo, slotLotId, quantity));
            }
        }

        private sealed class Slice
        {
            public string LotNo { get; private set; }
            public int SlotLotId { get; private set; }
            public int Quantity { get; set; }
            public Slice(string lotNo, int slotLotId, int quantity)
            { LotNo = lotNo; SlotLotId = slotLotId; Quantity = quantity; }
        }
    }
}
