using System;

namespace PCTP.Modules.GiaoHangKhach.Models
{
    /// <summary>Canonical, server-persisted delivery session key.</summary>
    public sealed class DeliverySessionContext
    {
        public Guid DeliverySessionId { get; private set; }
        public string SiteCode { get; private set; }
        public string CustomerNo { get; private set; }
        public string DeliveryKind { get; private set; }
        public DateTime SessionDate { get; private set; }

        public DeliverySessionContext(Guid deliverySessionId, string siteCode,
            string customerNo, string deliveryKind, DateTime sessionDate)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode bắt buộc.", nameof(siteCode));
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo bắt buộc.", nameof(customerNo));
            if (string.IsNullOrWhiteSpace(deliveryKind)) throw new ArgumentException("DeliveryKind bắt buộc.", nameof(deliveryKind));
            DeliverySessionId = deliverySessionId;
            SiteCode = siteCode.Trim();
            CustomerNo = customerNo.Trim();
            DeliveryKind = deliveryKind.Trim().ToUpperInvariant();
            SessionDate = sessionDate.Date;
        }
    }
}
