using System;

namespace PCTP.Modules.GiaoHangKhach.Models
{
    /// <summary>Canonical, server-persisted delivery session key.</summary>
    public sealed class DeliverySessionContext
    {
        public Guid DeliverySessionId { get; private set; }
        public string SiteCode { get; private set; }
        public string CustomerNo { get; private set; }
        public string DeliveryMode { get; private set; }
        public DateTime SessionDate { get; private set; }

        public DeliverySessionContext(Guid deliverySessionId, string siteCode,
            string customerNo, string deliveryMode, DateTime sessionDate)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(deliverySessionId));
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode bắt buộc.", nameof(siteCode));
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("CustomerNo bắt buộc.", nameof(customerNo));
            if (string.IsNullOrWhiteSpace(deliveryMode)) throw new ArgumentException("DeliveryMode bắt buộc.", nameof(deliveryMode));
            var normalizedMode = deliveryMode.Trim().ToUpperInvariant();
            if (normalizedMode != "MP" && normalizedMode != "SP")
                throw new ArgumentException("DeliveryMode chỉ nhận MP hoặc SP.", nameof(deliveryMode));
            DeliverySessionId = deliverySessionId;
            SiteCode = siteCode.Trim();
            CustomerNo = customerNo.Trim();
            DeliveryMode = normalizedMode;
            SessionDate = sessionDate.Date;
        }
    }
}
