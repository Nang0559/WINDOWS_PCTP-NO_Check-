using PCTP.Modules.GiaoHangKhach.Configuration;
using System;
using System.Globalization;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Kết quả đối chiếu cặp tem FCC + tem khách.</summary>
    public sealed class DeliveryLabelPairResult
    {
        public ParsedLabel Fcc { get; set; }
        public ParsedLabel Customer { get; set; }
        /// <summary>LOT chuẩn hóa lấy từ tem FCC (rỗng nếu Pairing=PO_PART và tem FCC không có LOT).</summary>
        public string LotNo { get; set; }
        public int? Qty { get; set; }
    }

    /// <summary>
    /// Đối chiếu tem FCC với tem khách chỉ dựa trên Delivery.Labels (định nghĩa tem động theo khách):
    /// không biết tem trông thế nào, chỉ làm việc với các trường chuẩn LotNo / PartNo / Qty / OrderNo
    /// và Role / Pairing do profile khai báo. Không phụ thuộc SQL/UI nên test độc lập được.
    /// </summary>
    public static class DeliveryLabelPairComparer
    {
        public static bool TryCompare(CustomerLabelSpec spec, string fccRaw, string customerRaw,
            Func<string, string> normalizeLot, out DeliveryLabelPairResult result, out string error)
        {
            result = null;
            error = null;
            if (spec == null || !spec.HasFormats)
            {
                error = "Khách hàng chưa khai báo định dạng tem (Delivery.Labels).";
                return false;
            }
            if (string.IsNullOrWhiteSpace(fccRaw)) { error = "Chưa quét tem FCC."; return false; }
            if (string.IsNullOrWhiteSpace(customerRaw)) { error = "Chưa quét tem khách hàng."; return false; }

            ParsedLabel fcc, customer;
            string parseError;
            if (!spec.TryParse(fccRaw.Trim(), out fcc, out parseError))
            {
                error = "Tem FCC: " + parseError;
                return false;
            }
            if (!fcc.IsRole(LabelRole.Fcc))
            {
                error = "Ô FCC đang nhận tem không phải FCC (Format '" + fcc.FormatName + "' có Role=" + fcc.Role + ").";
                return false;
            }
            if (!spec.TryParse(customerRaw.Trim(), out customer, out parseError))
            {
                error = "Tem khách: " + parseError;
                return false;
            }
            if (!customer.IsRole(LabelRole.Customer))
            {
                error = "Ô tem khách đang nhận tem không phải CUSTOMER (Format '" + customer.FormatName + "' có Role=" + customer.Role + ").";
                return false;
            }

            string pairing = customer.EffectivePairing;
            if (pairing != LabelPairing.PoPart && pairing != LabelPairing.Lot)
            {
                error = "Pairing khách hàng không được hỗ trợ: " + pairing;
                return false;
            }

            Func<string, string> norm = normalizeLot ?? (x => (x ?? string.Empty).Trim().ToUpperInvariant());
            int fccQty = 0, customerQty = 0;
            bool hasFccQty = fcc.Has(LabelKey.Qty) && fcc.TryGetInt(LabelKey.Qty, out fccQty) && fccQty > 0;
            bool hasCustomerQty = customer.Has(LabelKey.Qty) && customer.TryGetInt(LabelKey.Qty, out customerQty) && customerQty > 0;
            if (fcc.Has(LabelKey.Qty) && !hasFccQty) { error = "Qty trên tem FCC không hợp lệ."; return false; }
            if (customer.Has(LabelKey.Qty) && !hasCustomerQty) { error = "Qty trên tem khách không hợp lệ."; return false; }

            string lot = string.Empty;
            if (fcc.Has(LabelKey.LotNo))
            {
                string rawLot = fcc.Get(LabelKey.LotNo);
                if (rawLot.IndexOf(',') >= 0)
                {
                    error = "Tem FCC chứa nhiều LOT; LOT ghép phải được tách thành các lần scan.";
                    return false;
                }
                lot = norm(rawLot);
            }

            if (pairing == LabelPairing.Lot)
            {
                if (lot.Length == 0) { error = "Pairing=LOT nhưng tem FCC thiếu LotNo."; return false; }
                if (customer.Has(LabelKey.LotNo))
                {
                    string customerLot = norm(customer.Get(LabelKey.LotNo));
                    if (!string.Equals(lot, customerLot, StringComparison.OrdinalIgnoreCase))
                    {
                        error = "LOT tem FCC [" + lot + "] khác LOT tem khách [" + customerLot + "].";
                        return false;
                    }
                }
                if (hasFccQty && hasCustomerQty && fccQty != customerQty)
                {
                    error = "Số lượng tem FCC (" + fccQty.ToString(CultureInfo.InvariantCulture)
                        + ") khác số lượng tem khách (" + customerQty.ToString(CultureInfo.InvariantCulture) + ").";
                    return false;
                }
            }
            else
            {
                if (!customer.Has(LabelKey.OrderNo)) { error = "Pairing=PO_PART nhưng tem khách thiếu OrderNo."; return false; }
                // Qty trên tem PO có thể là tổng số đặt hàng, chỉ chặn trên: carton FCC không được lớn hơn.
                if (hasFccQty && hasCustomerQty && fccQty > customerQty)
                {
                    error = "Số lượng tem FCC (" + fccQty.ToString(CultureInfo.InvariantCulture)
                        + ") lớn hơn Qty PO trên tem khách (" + customerQty.ToString(CultureInfo.InvariantCulture) + ").";
                    return false;
                }
            }

            result = new DeliveryLabelPairResult
            {
                Fcc = fcc,
                Customer = customer,
                LotNo = lot,
                Qty = hasFccQty ? (int?)fccQty : (hasCustomerQty ? (int?)customerQty : null)
            };
            return true;
        }
    }
}
