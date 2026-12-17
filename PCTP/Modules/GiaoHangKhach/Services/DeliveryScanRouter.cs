using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.NhapKho.ComponentReceiving;
using System;
using PCTP.Shared;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public enum DeliveryScanKind { Unknown, Fcc, Customer }

    public sealed class DeliveryScanClassification
    {
        public DeliveryScanKind Kind { get; set; }
        public string Raw { get; set; }
        public string FormatName { get; set; }
        public string Error { get; set; }
    }

    /// <summary>
    /// Một ô quét duy nhất: tự phân biệt tem FCC / tem khách theo Role khai báo trong Delivery.Labels,
    /// không phụ thuộc thứ tự quét hay ô nhập. Không phụ thuộc SQL/UI nên test độc lập được.
    /// </summary>
    public static class DeliveryScanRouter
    {
        public static DeliveryScanClassification Classify(CustomerLabelSpec spec, string raw)
        {
            string text = (raw ?? string.Empty).Trim();
            var result = new DeliveryScanClassification { Kind = DeliveryScanKind.Unknown, Raw = text };
            if (text.Length == 0) { result.Error = "Mã QR rỗng."; return result; }
            // HU nhiều LOT dùng QR định danh MES, không phải chuỗi tem động FCC.
            // SQL sẽ xác minh QR, Site, PartNo, trạng thái và tổng số lượng trong HU.
            if (QrKindRegistry.Is(text, QrKind.FinishedGood))
            {
                if (text.StartsWith("FVN-HU:", StringComparison.OrdinalIgnoreCase))
                {
                    Guid huUid;
                    if (text.Length != 43 || !Guid.TryParseExact(text.Substring(7), "D", out huUid) || huUid == Guid.Empty)
                    {
                        result.Error = "QR Handling Unit FVN-HU không đúng định dạng."; return result;
                    }
                }
                else
                {
                    QrKind k; string lot; int tem;
                    if (!QrKindRegistry.TryParseTem(text, out k, out lot, out tem) || tem <= 0)
                    {
                        result.Error = "QR thành phẩm FVNFG không đúng định dạng FVNFG|LOT|SỐ_TEM."; return result;
                    }
                }
                result.Kind = DeliveryScanKind.Fcc;
                result.FormatName = "MES-HU";
                return result;
            }
            if (spec == null || !spec.HasFormats)
            {
                result.Error = "Khách hàng chưa khai báo định dạng tem (Delivery.Labels).";
                return result;
            }
            ParsedLabel label;
            string error;
            if (!spec.TryParse(text, out label, out error))
            {
                // Tem linh kiện (FVN1|LOT|Tem) chỉ có LOT và số tem, không có mã hàng / số lượng nên không thể là tem FCC.
                // Báo đúng nguyên nhân thay vì "không khớp định dạng nào" để người quét không đoán mò.
                string componentLot; int componentTem; string ignored;
                if (QrKindRegistry.Is(text, QrKind.Component)
                    && ComponentLabelQr.TryParse(text, true, out componentLot, out componentTem, out ignored))
                {
                    result.Error = "Đây là tem linh kiện (LOT " + componentLot + (componentTem > 0 ? ", tem " + componentTem : "")
                        + "), không phải tem FCC hoặc tem khách hàng nên không dùng để quét giao hàng.\n"
                        + "Hãy quét tem FCC / tem khách theo định dạng khách hàng đã khai báo; hàng nhận từ 20-PART theo đơn có thể giao bằng \"Cập nhật kho\" theo LOT.";
                    return result;
                }
                result.Error = error;
                return result;
            }
            result.FormatName = label.FormatName;
            if (label.IsRole(LabelRole.Fcc)) result.Kind = DeliveryScanKind.Fcc;
            else if (label.IsRole(LabelRole.Customer)) result.Kind = DeliveryScanKind.Customer;
            else result.Error = "Tem '" + label.FormatName + "' có Role không hợp lệ: " + label.Role;
            return result;
        }
    }

    /// <summary>
    /// Giữ tem FCC / tem khách đang chờ cặp. Quét theo thứ tự nào cũng được; đủ hai tem thì báo sẵn sàng.
    /// Quét lại cùng loại tem thì thay tem chờ cũ (người dùng quét nhầm tem).
    /// </summary>
    public sealed class DeliveryScanPairBuffer
    {
        public string Fcc { get; private set; }
        public string Customer { get; private set; }
        public bool IsComplete { get { return !string.IsNullOrEmpty(Fcc) && !string.IsNullOrEmpty(Customer); } }

        /// <summary>true nếu tem này thay thế một tem cùng loại đang chờ.</summary>
        public bool Offer(DeliveryScanKind kind, string raw)
        {
            bool replaced;
            switch (kind)
            {
                case DeliveryScanKind.Fcc:
                    replaced = !string.IsNullOrEmpty(Fcc) && !string.Equals(Fcc, raw, StringComparison.Ordinal);
                    Fcc = raw; return replaced;
                case DeliveryScanKind.Customer:
                    replaced = !string.IsNullOrEmpty(Customer) && !string.Equals(Customer, raw, StringComparison.Ordinal);
                    Customer = raw; return replaced;
                default:
                    throw new ArgumentException("Loại tem không xác định.", "kind");
            }
        }

        /// <summary>Cặp bị từ chối: bỏ tem khách, giữ tem FCC để bắn lại tem khách đúng.</summary>
        public void RejectCustomer() { Customer = null; }

        public void Clear() { Fcc = null; Customer = null; }
    }
}
