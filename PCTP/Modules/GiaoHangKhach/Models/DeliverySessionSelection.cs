using System;

namespace PCTP.Modules.GiaoHangKhach.Models
{
    public sealed class DeliverySessionSelection
    {
        public Guid DeliverySessionId { get; private set; }
        public string SiteCode { get; private set; }
        public string CustomerNo { get; private set; }
        public DateTime SessionDate { get; private set; }
        public string DeliveryMode { get; private set; }

        public DeliverySessionSelection(Guid id, string siteCode, string customerNo, DateTime date, string mode)
        {
            if (id == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(id));
            if (string.IsNullOrWhiteSpace(siteCode) || string.IsNullOrWhiteSpace(customerNo))
                throw new ArgumentException("SiteCode/CustomerNo không hợp lệ.");
            string normalized = (mode ?? string.Empty).Trim().ToUpperInvariant();
            if (normalized != "MP" && normalized != "SP") throw new ArgumentException("DeliveryMode không hợp lệ.", nameof(mode));
            DeliverySessionId = id;
            SiteCode = siteCode.Trim();
            CustomerNo = customerNo.Trim();
            SessionDate = date.Date;
            DeliveryMode = normalized;
        }
    }
}
