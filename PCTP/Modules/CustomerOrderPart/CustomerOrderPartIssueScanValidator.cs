using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using PCTP.Modules.NhapKho.ComponentReceiving;
using PCTP.Shared.Labels;

namespace PCTP.Modules.CustomerOrderPart
{
    public enum CorqScanStatus { Ok, Warn, Err, Duplicate }

    public sealed class CorqScanResult
    {
        public CorqScanStatus Status;
        public string ScanKey = string.Empty;
        public string LotNo = string.Empty;
        public string PartNo = string.Empty;
        public decimal AvailableQty;
        public decimal PlanQty;
        public long MaterialLotId;
        public int FromSlotId;
        public string Message = string.Empty;
        public IList<CorqScanAllocation> Allocations = new List<CorqScanAllocation>();
        public bool IsAccepted { get { return Status == CorqScanStatus.Ok || Status == CorqScanStatus.Warn; } }
    }

    public sealed class CorqScanAllocation
    {
        public string LotNo;
        public long MaterialLotId;
        public int FromSlotId;
        public decimal Quantity;
        public decimal AvailableQty;
    }

    /// <summary>
    /// Kiểm tra MỘT lần quét tem khi xuất PART → FG theo đơn khách (CORQ).
    /// Thứ tự: định dạng QR → tem trùng trong hàng chờ → LOT có trong MES → đúng mã tồn của request →
    /// LOT còn tồn khả dụng ở khu PART → request còn phải xuất (đã trừ hàng chờ).
    /// FIFO và số lượng cuối cùng do MES.usp_FVN_CustomerOrderPartRequest_Issue quyết định; lớp này chỉ chặn sớm.
    /// Không truy cập CSDL: dữ liệu LOT do người gọi cung cấp.
    /// </summary>
    public static class CustomerOrderPartIssueScanValidator
    {
        public static CorqScanResult Evaluate(string rawScan, string requestPartNo, decimal requestRemainingQty,
            Func<string, DataTable> getScannedLot, Func<string, int> queuedSeqOfScan, decimal queuedQty,
            Func<string, DataTable> resolveFvnHandlingUnit = null)
        {
            if (getScannedLot == null) throw new ArgumentNullException("getScannedLot");
            if (queuedSeqOfScan == null) throw new ArgumentNullException("queuedSeqOfScan");

            string raw = (rawScan ?? string.Empty).Trim();
            string lotNo = null, error = null, scanKey;
            int tem;
            DataTable info;
            long? handlingUnitId = null;
            string referenceId, referenceCategory;
            FvnLabelSnapshot decoded = null;
            bool isReference = FvnLabelCodec.TryParseReference(raw, out referenceId, out referenceCategory);
            bool isFvnPayload = raw.StartsWith(FvnLabelCodec.Prefix, StringComparison.Ordinal) ||
                                raw.StartsWith(FvnLabelCodec.CompactComponentPrefix, StringComparison.Ordinal) ||
                                isReference;
            if (isFvnPayload)
            {
                if (isReference && !string.Equals(referenceCategory, FvnLabelCodec.CategoryComponent, StringComparison.Ordinal))
                    return Fail(raw, string.Empty, "CORQ chỉ nhận tem HU linh kiện, không nhận tem WIP/FG.");
                if (!isReference && !FvnLabelCodec.TryDecode(raw, out decoded, out error))
                    return Fail(raw.Length > 40 ? raw.Substring(0, 40) + "…" : raw, string.Empty, error);
                if (!isReference && !string.Equals(decoded.LabelCategory, FvnLabelCodec.CategoryComponent, StringComparison.Ordinal))
                    return Fail(raw, string.Empty, "CORQ chỉ nhận tem HU linh kiện.");
                if (resolveFvnHandlingUnit == null)
                    return Fail(raw, string.Empty, "Chưa cấu hình truy vấn HU/LabelId cho QR FVN v3.");
                info = resolveFvnHandlingUnit(raw);
                if (info == null || info.Rows.Count == 0)
                    return Fail(raw, string.Empty, "Không tìm thấy HU/LabelId và nội dung LOT tại Site hiện tại.");
                if (info.Columns.Contains("HandlingUnitId") && info.Rows[0]["HandlingUnitId"] != DBNull.Value)
                    handlingUnitId = Convert.ToInt64(info.Rows[0]["HandlingUnitId"]);
                string canonicalQr = Text(info.Rows[0], "QrPayload");
                scanKey = handlingUnitId.HasValue ? "HU:" + handlingUnitId.Value : "HUQR:" + canonicalQr;
                lotNo = string.Join(", ", info.Rows.Cast<DataRow>().Select(r => Text(r, "LotNo")).Where(x => x.Length > 0).Distinct(StringComparer.OrdinalIgnoreCase));
            }
            else
            {
                if (!ComponentLabelQr.TryParse(raw, false, out lotNo, out tem, out error))
                    return Fail(raw.Length > 40 ? raw.Substring(0, 40) + "…" : raw, string.Empty, error);
                scanKey = ComponentLabelQr.ScanKey(lotNo, tem);
                info = getScannedLot(lotNo);
            }

            int dup = queuedSeqOfScan(scanKey);
            if (dup > 0)
                return new CorqScanResult { Status = CorqScanStatus.Duplicate, ScanKey = scanKey, LotNo = lotNo,
                    Message = "Tem " + scanKey.Replace("|", " #") + " đã quét ở dòng #" + dup + "." };

            if (info == null || info.Rows.Count == 0)
                return Fail(lotNo, scanKey, "LOT không có trong MES.");

            string partNo = Text(info.Rows[0], "PartNo");
            if (info.Rows.Cast<DataRow>().Any(r => !string.Equals(Text(r, "PartNo"), requestPartNo, StringComparison.OrdinalIgnoreCase)))
                return Fail(lotNo, scanKey, "LOT thuộc mã " + partNo + ", request cần mã " + requestPartNo + ".");

            if (isFvnPayload)
                return EvaluateFvnContents(info, requestPartNo, requestRemainingQty, queuedQty, scanKey, lotNo);

            DataRow stock = null;
            foreach (DataRow r in info.Rows)
            {
                if (Text(r, "AreaCode") == "PART" && Text(r, "StockState") == "AVAILABLE" && Dec(r, "AvailableQty") > 0M
                    && r.Table.Columns.Contains("SlotId") && r["SlotId"] != DBNull.Value) { stock = r; break; }
            }
            if (stock == null)
                return Fail(lotNo, scanKey, "LOT chưa có tồn khả dụng ở khu 20-PART (chưa nhập, đã xuất hết hoặc đang bị giữ).");

            decimal remaining = requestRemainingQty - queuedQty;
            if (remaining <= 0M)
                return Fail(lotNo, scanKey, "Request đã đủ số lượng (kể cả các tem đang chờ xác nhận).");

            decimal available = Dec(stock, "AvailableQty");
            // Kho chiếu slot theo số nguyên (migration 270/275): chỉ xuất phần nguyên, phần lẻ ở lại PART.
            decimal plan = Math.Floor(Math.Min(remaining, available));
            if (plan <= 0M)
                return Fail(lotNo, scanKey, "Chỉ còn phần lẻ (khả dụng " + available.ToString("N3") + ", còn phải xuất " + remaining.ToString("N3")
                    + "); kho xuất theo số nguyên nên không xuất được tem này.");
            var result = new CorqScanResult
            {
                Status = CorqScanStatus.Ok, ScanKey = scanKey, LotNo = lotNo, PartNo = partNo,
                AvailableQty = available, PlanQty = plan,
                MaterialLotId = Convert.ToInt64(stock["MaterialLotId"]), FromSlotId = Convert.ToInt32(stock["SlotId"]),
                Allocations = new List<CorqScanAllocation>
                {
                    new CorqScanAllocation { LotNo = lotNo, MaterialLotId = Convert.ToInt64(stock["MaterialLotId"]),
                        FromSlotId = Convert.ToInt32(stock["SlotId"]), Quantity = plan, AvailableQty = available }
                },
                Message = "Hợp lệ. Còn phải xuất sau tem này: " + (remaining - plan).ToString("N3") + "."
            };
            if (plan < available)
            {
                result.Status = CorqScanStatus.Warn;
                result.Message = "Chỉ xuất " + plan.ToString("N3") + "/" + available.ToString("N3") + " của LOT; phần còn lại ở lại PART.";
            }
            return result;
        }

        private static CorqScanResult EvaluateFvnContents(DataTable info, string requestPartNo, decimal requestRemainingQty,
            decimal queuedQty, string scanKey, string lotSummary)
        {
            decimal remaining = requestRemainingQty - queuedQty;
            if (remaining <= 0m) return Fail(lotSummary, scanKey, "Request đã đủ số lượng (kể cả các tem đang chờ xác nhận).");
            if (!info.Columns.Contains("ContentQty")) return Fail(lotSummary, scanKey, "Dữ liệu HU thiếu số lượng snapshot theo LOT.");

            var allocations = new List<CorqScanAllocation>();
            decimal availableTotal = 0m;
            foreach (var lotRows in info.Rows.Cast<DataRow>().GroupBy(r => Convert.ToInt64(r["MaterialLotId"])))
            {
                DataRow content = lotRows.First();
                string lotNo = Text(content, "LotNo");
                decimal contentQty = Dec(content, "ContentQty");
                DataRow stock = lotRows.Where(r => Text(r, "AreaCode") == "PART" && Text(r, "StockState") == "AVAILABLE"
                        && Dec(r, "AvailableQty") > 0m && r["SlotId"] != DBNull.Value)
                    .OrderByDescending(r => Dec(r, "AvailableQty")).FirstOrDefault();
                if (stock == null)
                    return Fail(lotNo, scanKey, "LOT " + lotNo + " trong HU không còn tồn khả dụng tại khu PART.");
                decimal available = Math.Min(contentQty, Dec(stock, "AvailableQty"));
                availableTotal += available;
                decimal take = Math.Floor(Math.Min(remaining, available));
                if (take > 0m)
                {
                    allocations.Add(new CorqScanAllocation
                    {
                        LotNo = lotNo,
                        MaterialLotId = Convert.ToInt64(stock["MaterialLotId"]),
                        FromSlotId = Convert.ToInt32(stock["SlotId"]),
                        Quantity = take,
                        AvailableQty = available
                    });
                    remaining -= take;
                }
                if (remaining <= 0m) break;
            }
            if (allocations.Count == 0)
                return Fail(lotSummary, scanKey, "Không còn số lượng nguyên khả dụng để xuất từ các LOT trong HU.");
            decimal planTotal = allocations.Sum(a => a.Quantity);
            var result = new CorqScanResult
            {
                Status = planTotal < availableTotal ? CorqScanStatus.Warn : CorqScanStatus.Ok,
                ScanKey = scanKey,
                LotNo = string.Join(", ", allocations.Select(a => a.LotNo)),
                PartNo = requestPartNo,
                AvailableQty = availableTotal,
                PlanQty = planTotal,
                MaterialLotId = allocations[0].MaterialLotId,
                FromSlotId = allocations[0].FromSlotId,
                Allocations = allocations,
                Message = "HU có " + info.Rows.Cast<DataRow>().Select(r => Text(r, "LotNo")).Distinct(StringComparer.OrdinalIgnoreCase).Count()
                    + " LOT; đã lập xuất " + planTotal.ToString("N3") + " từ " + allocations.Count + " LOT."
            };
            return result;
        }

        private static CorqScanResult Fail(string lotNo, string scanKey, string message)
        {
            return new CorqScanResult { Status = CorqScanStatus.Err, LotNo = lotNo ?? string.Empty, ScanKey = scanKey ?? string.Empty, Message = message };
        }
        private static string Text(DataRow row, string name)
        { return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]); }
        private static decimal Dec(DataRow row, string name)
        { return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0M : Convert.ToDecimal(row[name]); }
    }
}
