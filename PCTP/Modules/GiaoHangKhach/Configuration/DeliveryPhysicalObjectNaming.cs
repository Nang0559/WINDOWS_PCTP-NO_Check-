using System;
using System.Collections.Generic;
using System.Text;

namespace PCTP.Modules.GiaoHangKhach.Configuration
{
    /// <summary>
    /// Delivery Adapter naming convention. Physical table names belong to the adapter,
    /// not to the business customer profile: when a profile leaves a core table name empty
    /// the adapter derives a deterministic, collision-safe name from the customer number.
    /// A name explicitly written in the profile (legacy customers) always wins.
    ///
    /// Only the core MP set is derived. SP / Giao DB / OrderTable names are never derived
    /// because their presence switches behavior (CoConfigSP, CoConfigGiaoDB, LoadTuBangRieng).
    /// Pure logic, no SQL and no JSON dependency, so it is unit-testable.
    /// </summary>
    public static class DeliveryPhysicalObjectNaming
    {
        public const string TmpTableKey = "TmpTable";
        public const string IfsTableKey = "IfsTable";
        public const string DocQrTableKey = "DocQRTable";
        public const string ViewTablePrefixKey = "ViewTablePrefix";

        private const int MaxCustomerLength = 64;

        private static readonly string[] Keys =
        {
            TmpTableKey, IfsTableKey, DocQrTableKey, ViewTablePrefixKey
        };

        private static readonly string[] Prefixes =
        {
            "TMPPHIEUGIAOHANG", "IFSPHIEUGIAOHANG", "DOCQRCODE", "TMPPHIEUGIAOHANGView"
        };

        /// <summary>Profile keys whose value the adapter may derive.</summary>
        public static IList<string> ManagedKeys
        {
            get { return new List<string>(Keys).AsReadOnly(); }
        }

        /// <summary>
        /// Upper-case identifier-safe suffix. If any character had to be replaced
        /// (for example "HVN-PGH"), an FNV-1a hash of the original is appended so that
        /// "A-B" and "A_B" can never map to the same physical table.
        /// </summary>
        public static string Suffix(string customerNo)
        {
            string trimmed = (customerNo ?? string.Empty).Trim();
            if (trimmed.Length == 0)
                throw new ArgumentException("CustomerNo không được để trống.", "customerNo");
            if (trimmed.Length > MaxCustomerLength)
                throw new ArgumentException("CustomerNo quá dài để suy ra tên bảng.", "customerNo");

            string upper = trimmed.ToUpperInvariant();
            var sb = new StringBuilder(upper.Length + 9);
            bool replaced = false;
            for (int i = 0; i < upper.Length; i++)
            {
                char ch = upper[i];
                bool ok = (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_';
                if (ok) sb.Append(ch);
                else { sb.Append('_'); replaced = true; }
            }
            if (replaced) sb.Append('_').Append(Fnv1a(upper).ToString("X8"));
            return sb.ToString();
        }

        public static string Derive(string key, string customerNo)
        {
            for (int i = 0; i < Keys.Length; i++)
                if (string.Equals(Keys[i], key, StringComparison.Ordinal))
                    return Prefixes[i] + "_" + Suffix(customerNo);
            throw new ArgumentException("Key không thuộc bộ tên bảng adapter: " + key, "key");
        }

        /// <summary>
        /// Fills missing/blank managed keys in <paramref name="values"/> (keyed by profile key).
        /// Returns the keys that were derived, in a stable order. Existing non-blank values are untouched.
        /// </summary>
        public static IList<string> FillMissing(IDictionary<string, string> values, string customerNo)
        {
            if (values == null) throw new ArgumentNullException("values");
            var filled = new List<string>();
            for (int i = 0; i < Keys.Length; i++)
            {
                string current;
                if (values.TryGetValue(Keys[i], out current) && !string.IsNullOrWhiteSpace(current))
                    continue;
                values[Keys[i]] = Derive(Keys[i], customerNo);
                filled.Add(Keys[i]);
            }
            return filled;
        }

        private static uint Fnv1a(string text)
        {
            unchecked
            {
                uint hash = 2166136261;
                for (int i = 0; i < text.Length; i++)
                {
                    hash ^= text[i];
                    hash *= 16777619;
                }
                return hash;
            }
        }
    }
}
