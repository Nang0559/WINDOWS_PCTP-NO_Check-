using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Shared.Common;
using System;
using System.Collections.Generic;

namespace PCTP.Shared.Models
{
    /// <summary>
    /// Compatibility facade for existing customer callers. Customer identity and delivery
    /// behavior are resolved from Site-scoped MES customer/profile data; no customer
    /// numbers, table names, or customer-specific behavior are compiled into this class.
    /// </summary>
    public static class CustomerTableConfig
    {
        private static CustomerDeliveryProfileResolver Resolver => new CustomerDeliveryProfileResolver();
        private static string ActiveSite => AppSettingsSiteContext.Default.SiteCode;

        public static string NormalizeCustomerNo(string customerNo)
        {
            if (string.IsNullOrWhiteSpace(customerNo))
                throw new ArgumentException("CustomerNo không được để trống.", nameof(customerNo));
            return customerNo.Trim();
        }

        public static CustomerConfig Get(string customerNo)
        {
            return Resolver.ResolveIdentity(ActiveSite, NormalizeCustomerNo(customerNo));
        }

        public static CustomerConfig GetForDelivery(string customerNo)
        {
            var profile = Resolver.ResolveAny(ActiveSite, NormalizeCustomerNo(customerNo));
            ValidateDeliveryConfig(profile.Customer);
            return profile.Customer;
        }

        private static void ValidateDeliveryConfig(CustomerConfig config)
        {
            if (config == null || config.Delivery == null)
                throw new InvalidOperationException("Khách hàng chưa có cấu hình Delivery động tại Site hiện hành.");
            var delivery = config.Delivery;
            if (string.IsNullOrWhiteSpace(delivery.TmpTable))
                throw new InvalidOperationException("Delivery.TmpTable chưa được cấu hình.");
            if (string.IsNullOrWhiteSpace(delivery.IfsTable))
                throw new InvalidOperationException("Delivery.IfsTable chưa được cấu hình.");
            if (string.IsNullOrWhiteSpace(delivery.DocQRTable))
                throw new InvalidOperationException("Delivery.DocQRTable chưa được cấu hình.");
            if (string.IsNullOrWhiteSpace(delivery.ViewTablePrefix))
                throw new InvalidOperationException("Delivery.ViewTablePrefix chưa được cấu hình.");
            if (delivery.AddNmMacDinh < 0)
                throw new InvalidOperationException("Delivery.AddNmMacDinh không hợp lệ.");
        }

        public static IEnumerable<CustomerConfig> All => Resolver.GetAllCustomerConfigs(ActiveSite);

        /// <summary>Legacy ConfigKey values are now read from active Site mappings, never a fixed code list.</summary>
        public static IEnumerable<string> ConfigKeys => Resolver.GetCustomerConfigKeys(ActiveSite);

        public static bool IsConfigured(string customerNo)
        {
            if (string.IsNullOrWhiteSpace(customerNo)) return false;
            return Resolver.HasActiveDeliveryProfile(ActiveSite, customerNo.Trim());
        }

        public static CustomerConfig ResolveByNhaMay(string nhaMay)
        {
            if (string.IsNullOrWhiteSpace(nhaMay)) return null;
            foreach (var config in All)
            {
                foreach (var pattern in config.NhaMayMatchPatterns ?? new string[0])
                {
                    if (!string.IsNullOrWhiteSpace(pattern) &&
                        nhaMay.IndexOf(pattern, StringComparison.OrdinalIgnoreCase) >= 0)
                        return config;
                }
            }
            return null;
        }
    }
}
