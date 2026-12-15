using System;
using System.Data;
using PCTP.Modules.NhapKho.ComponentReceiving;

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
        public bool IsAccepted { get { return Status == CorqScanStatus.Ok || Status == CorqScanStatus.Warn; } }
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
            Func<string, DataTable> getScannedLot, Func<string, int> queuedSeqOfScan, decimal queuedQty)
        {
            if (getScannedLot == null) throw new ArgumentNullException("getScannedLot");
            if (queuedSeqOfScan == null) throw new ArgumentNullException("queuedSeqOfScan");

            string raw = (rawScan ?? string.Empty).Trim();
            string lotNo, error; int tem;
            if (!ComponentLabelQr.TryParse(raw, false, out lotNo, out tem, out error))
                return Fail(raw.Length > 40 ? raw.Substring(0, 40) + "…" : raw, string.Empty, error);
            string scanKey = ComponentLabelQr.ScanKey(lotNo, tem);

            int dup = queuedSeqOfScan(scanKey);
            if (dup > 0)
                return new CorqScanResult { Status = CorqScanStatus.Duplicate, ScanKey = scanKey, LotNo = lotNo,
                    Message = "Tem " + scanKey.Replace("|", " #") + " đã quét ở dòng #" + dup + "." };

            DataTable info = getScannedLot(lotNo);
            if (info == null || info.Rows.Count == 0)
                return Fail(lotNo, scanKey, "LOT không có trong MES.");

            string partNo = Text(info.Rows[0], "PartNo");
            if (!string.Equals(partNo, requestPartNo, StringComparison.OrdinalIgnoreCase))
                return Fail(lotNo, scanKey, "LOT thuộc mã " + partNo + ", request cần mã " + requestPartNo + ".");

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
                Message = "Hợp lệ. Còn phải xuất sau tem này: " + (remaining - plan).ToString("N3") + "."
            };
            if (plan < available)
            {
                result.Status = CorqScanStatus.Warn;
                result.Message = "Chỉ xuất " + plan.ToString("N3") + "/" + available.ToString("N3") + " của LOT; phần còn lại ở lại PART.";
            }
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
