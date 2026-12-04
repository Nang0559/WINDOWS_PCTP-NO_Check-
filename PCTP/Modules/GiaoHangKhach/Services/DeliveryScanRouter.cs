using PCTP.Modules.GiaoHangKhach.Configuration;
using System;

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
            if (spec == null || !spec.HasFormats)
            {
                result.Error = "Khách hàng chưa khai báo định dạng tem (Delivery.Labels).";
                return result;
            }
            ParsedLabel label;
            string error;
            if (!spec.TryParse(text, out label, out error)) { result.Error = error; return result; }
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
