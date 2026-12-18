using System;
using PCTP.Modules.NhapKho.ComponentReceiving;
using System.Data;

namespace PCTP.Modules.MesPlanning
{
    public enum ComponentIssueScanStatus
    {
        /// <summary>Hợp lệ, xuất đủ số lượng trên tem.</summary>
        Ok,
        /// <summary>Hợp lệ nhưng chỉ xuất một phần (phiếu chỉ cần ít hơn tồn LOT, hoặc tem đã xuất một phần trước đó).</summary>
        Warn,
        /// <summary>Tem bị từ chối; không bao giờ được xuất.</summary>
        Err,
        /// <summary>Tem đã nằm trong hàng chờ; không thêm lần nữa.</summary>
        Duplicate
    }

    public sealed class ComponentIssueScanResult
    {
        public ComponentIssueScanStatus Status;
        public string LotNo = string.Empty;
        public string PartNo = string.Empty;
        public string PartDescription = string.Empty;
        public decimal LabelQty;
        public decimal AvailableQty;
        public decimal PlanQty;
        public long DemandLineId;
        public long MaterialLotId;
        public int FromSlotId;
        public long HandlingUnitId;
        public string HandlingUnitQrPayload = string.Empty;
        public string ContainerCode = string.Empty;
        public string FromSlotDisplay = string.Empty;
        public string CartonMaterialState = string.Empty;
        public decimal WipRemainingQty;
        public decimal PartRemainingQty;
        public string Message = string.Empty;

        public bool IsAccepted { get { return Status == ComponentIssueScanStatus.Ok || Status == ComponentIssueScanStatus.Warn; } }
    }

    /// <summary>
    /// Kiểm tra MỘT lần quét QR thùng khi xuất linh kiện PART → WIP theo phiếu yêu cầu (màn hình Xuất linh kiện sản xuất).
    /// Thứ tự kiểm tra: định dạng QR → tem trùng trong hàng chờ → LOT có trong MES → mã linh kiện thuộc phiếu →
    /// LOT còn tồn khả dụng ở kho PART → dòng phiếu còn phải cấp (đã trừ các tem trong hàng chờ).
    /// Không truy cập CSDL: dữ liệu LOT do người gọi cung cấp (<c>getScannedLot</c>), nên kiểm thử được mà không cần SQL.
    /// </summary>
    public static class ComponentIssueScanValidator
    {
        public const int MaxLotLength = 120;

        /// <summary>QR linh kiện theo các dạng được đăng ký hoặc LOT trần (tem in tay). Trả chuỗi rỗng nếu QR sai định dạng.</summary>
        public static string ParseLotNo(string raw)
        {
            string lot, error; int tem;
            return ComponentLabelQr.TryParse(raw, false, out lot, out tem, out error) ? lot : string.Empty;
        }

        /// <summary>Khoá một tem để kiểm tra quét trùng: <c>LOT|TEM</c> với tem mới (nhiều tem chung một LOT), <c>LOT</c> với tem cũ. Rỗng nếu QR sai.</summary>
        public static string ParseScanKey(string raw)
        {
            string lot, error; int tem;
            return ComponentLabelQr.TryParse(raw, false, out lot, out tem, out error) ? ComponentLabelQr.ScanKey(lot, tem) : string.Empty;
        }

        /// <param name="rawScan">Chuỗi máy quét đọc được.</param>
        /// <param name="requestNo">Số phiếu yêu cầu (chỉ dùng cho thông báo).</param>
        /// <param name="demandLines">Dòng phiếu: ComponentPartNo, ComponentDemandLineId, OutstandingQty.</param>
        /// <param name="getScannedLot">Dữ liệu LOT trong MES: PartNo, PartDescription, LabelQty, AreaCode, StockState, AvailableQty, SlotId, MaterialLotId.</param>
        /// <param name="queuedSeqOfLot">Số thứ tự dòng hàng chờ đang giữ LOT này (0 nếu chưa có).</param>
        /// <param name="queuedQtyOfLine">Tổng SL đang chờ xuất của dòng phiếu.</param>
        public static ComponentIssueScanResult Evaluate(string rawScan, string requestNo, DataTable demandLines,
            Func<string, DataTable> getScannedLot, Func<string, int> queuedSeqOfLot, Func<long, decimal> queuedQtyOfLine)
        {
            if (getScannedLot == null) throw new ArgumentNullException("getScannedLot");
            if (queuedSeqOfLot == null) throw new ArgumentNullException("queuedSeqOfLot");
            if (queuedQtyOfLine == null) throw new ArgumentNullException("queuedQtyOfLine");

            string raw = (rawScan ?? string.Empty).Trim();
            string lotNo = ParseLotNo(raw);
            string scanKey = ParseScanKey(raw);
            if (lotNo.Length == 0 || lotNo.Length > MaxLotLength)
                return Fail(raw.Length > 40 ? raw.Substring(0, 40) + "…" : raw, null, null, 0M,
                    "QR không hợp lệ (cần dạng " + PCTP.Shared.QrKindRegistry.FormatHint(PCTP.Shared.QrKind.Component) + " hoặc LOT trần, LOT tối đa " + MaxLotLength + " ký tự).");

            int dup = queuedSeqOfLot(scanKey);
            if (dup > 0)
                return new ComponentIssueScanResult
                {
                    Status = ComponentIssueScanStatus.Duplicate, LotNo = lotNo,
                    Message = "Tem " + scanKey.Replace("|", " #") + " đã quét ở dòng #" + dup + " (không quét trùng một tem)."
                };

            DataTable info = getScannedLot(lotNo);
            if (info == null || info.Rows.Count == 0)
                return Fail(lotNo, null, null, 0M, "không có trong MES. Kiểm tra tem hoặc nhập kho PART trước.");

            DataRow head = info.Rows[0];
            string partNo = Text(head, "PartNo");
            string desc = Text(head, "PartDescription");
            decimal labelQty = Dec(head, "LabelQty");

            DataRow demand = FindDemand(demandLines, partNo);
            if (demand == null)
                return Fail(lotNo, partNo, desc, labelQty, "linh kiện " + partNo + " KHÔNG thuộc phiếu " + requestNo + ".");

            DataRow partStock = null;
            foreach (DataRow r in info.Rows)
            {
                if (Text(r, "AreaCode") == "PART" && Text(r, "StockState") == "AVAILABLE"
                    && Dec(r, "AvailableQty") > 0M && r.Table.Columns.Contains("SlotId") && r["SlotId"] != DBNull.Value)
                { partStock = r; break; }
            }
            if (partStock == null)
                return Fail(lotNo, partNo, desc, labelQty,
                    "chưa có tồn khả dụng ở kho PART (chưa nhập kho PART, đã xuất hết hoặc đang bị giữ/khóa).");

            long demandLineId = Lng(demand, "ComponentDemandLineId");
            decimal remaining = Dec(demand, "OutstandingQty") - queuedQtyOfLine(demandLineId);
            if (remaining <= 0M)
                return Fail(lotNo, partNo, desc, labelQty, "dòng " + partNo + " của phiếu đã đủ số lượng (kể cả các tem đang trong hàng chờ).");

            decimal available = Dec(partStock, "AvailableQty");
            decimal planQty = Math.Min(remaining, available);
            var result = new ComponentIssueScanResult
            {
                Status = ComponentIssueScanStatus.Ok, LotNo = lotNo, PartNo = partNo, PartDescription = desc,
                LabelQty = labelQty, AvailableQty = available, PlanQty = planQty, DemandLineId = demandLineId,
                MaterialLotId = Lng(partStock, "MaterialLotId"), FromSlotId = Convert.ToInt32(partStock["SlotId"]),
                Message = "Hợp lệ. Còn phải cấp sau tem này: " + (remaining - planQty).ToString("N3") + "."
            };
            if (planQty < available)
            {
                result.Status = ComponentIssueScanStatus.Warn;
                result.Message = "Chỉ xuất " + planQty.ToString("N3") + "/" + available.ToString("N3")
                    + " của LOT (đủ số phiếu cần); phần còn lại ở lại PART.";
            }
            else if (labelQty > 0M && available < labelQty)
            {
                result.Status = ComponentIssueScanStatus.Warn;
                result.Message = "Tồn LOT " + available.ToString("N3") + " nhỏ hơn SL trên tem " + labelQty.ToString("N3")
                    + " (tem đã xuất một phần trước đó). " + result.Message;
            }
            return result;
        }

        private static ComponentIssueScanResult Fail(string lotNo, string partNo, string desc, decimal labelQty, string message)
        {
            return new ComponentIssueScanResult
            {
                Status = ComponentIssueScanStatus.Err, LotNo = lotNo ?? string.Empty, PartNo = partNo ?? string.Empty,
                PartDescription = desc ?? string.Empty, LabelQty = labelQty, Message = message
            };
        }

        private static DataRow FindDemand(DataTable lines, string partNo)
        {
            if (lines == null) return null;
            foreach (DataRow r in lines.Rows)
                if (string.Equals(Text(r, "ComponentPartNo"), partNo, StringComparison.OrdinalIgnoreCase)) return r;
            return null;
        }

        private static string Text(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]);
        }

        private static decimal Dec(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0M : Convert.ToDecimal(row[name]);
        }

        private static long Lng(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? 0L : Convert.ToInt64(row[name]);
        }
    }
}
