using System;
using System.Collections.Generic;
using System.IO;
using System.Text.RegularExpressions;
using PCTP.Modules.GiaoHangKhach.Configuration;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Delivery Adapter naming convention: physical table names are adapter-owned.
    /// A profile may leave the core names blank; explicit legacy names always win.
    /// </summary>
    public sealed class DeliveryPhysicalObjectNamingTests
    {
        private static string Read(string file) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

        [Fact]
        public void Derive_uses_stable_prefix_and_customer_suffix()
        {
            Assert.Equal("TMPPHIEUGIAOHANG_100003", DeliveryPhysicalObjectNaming.Derive("TmpTable", "100003"));
            Assert.Equal("IFSPHIEUGIAOHANG_100003", DeliveryPhysicalObjectNaming.Derive("IfsTable", "100003"));
            Assert.Equal("DOCQRCODE_100003", DeliveryPhysicalObjectNaming.Derive("DocQRTable", "100003"));
            Assert.Equal("TMPPHIEUGIAOHANGView_100003", DeliveryPhysicalObjectNaming.Derive("ViewTablePrefix", "100003"));
        }

        [Fact]
        public void Suffix_trims_and_upper_cases_without_hash_when_already_safe()
        {
            Assert.Equal("HVN_PGH", DeliveryPhysicalObjectNaming.Suffix("  hvn_pgh "));
        }

        [Fact]
        public void Suffix_with_replaced_characters_is_hashed_so_lookalike_customers_never_collide()
        {
            string dashed = DeliveryPhysicalObjectNaming.Suffix("HVN-PGH");
            string underscored = DeliveryPhysicalObjectNaming.Suffix("HVN_PGH");

            Assert.Matches(@"^HVN_PGH_[0-9A-F]{8}$", dashed);
            Assert.Equal("HVN_PGH", underscored);
            Assert.NotEqual(dashed, underscored);
            Assert.Equal(dashed, DeliveryPhysicalObjectNaming.Suffix("hvn-pgh"));
        }

        [Fact]
        public void Suffix_rejects_empty_or_oversized_customer_numbers()
        {
            Assert.Throws<ArgumentException>(() => DeliveryPhysicalObjectNaming.Suffix("   "));
            Assert.Throws<ArgumentException>(() => DeliveryPhysicalObjectNaming.Suffix(null));
            Assert.Throws<ArgumentException>(() => DeliveryPhysicalObjectNaming.Suffix(new string('A', 65)));
        }

        [Fact]
        public void Derived_names_are_safe_sql_identifiers_for_unusual_customer_numbers()
        {
            foreach (string customer in new[] { "100001", "HVN-PGH", "a b", "KH/01", "ÀÂ-9" })
            {
                foreach (string key in DeliveryPhysicalObjectNaming.ManagedKeys)
                {
                    string name = DeliveryPhysicalObjectNaming.Derive(key, customer);
                    Assert.Matches(@"^[A-Za-z][A-Za-z0-9_]*$", name);
                    Assert.True(name.Length <= 128, name);
                }
            }
        }

        [Fact]
        public void FillMissing_keeps_explicit_names_and_fills_blank_or_absent_keys_in_stable_order()
        {
            var values = new Dictionary<string, string>
            {
                ["TmpTable"] = "TMPPHIEUGIAOHANG",     // legacy explicit name: must survive
                ["IfsTable"] = "   ",                   // blank: derived
                // DocQRTable and ViewTablePrefix absent: derived
            };

            IList<string> filled = DeliveryPhysicalObjectNaming.FillMissing(values, "100001");

            Assert.Equal("TMPPHIEUGIAOHANG", values["TmpTable"]);
            Assert.Equal("IFSPHIEUGIAOHANG_100001", values["IfsTable"]);
            Assert.Equal("DOCQRCODE_100001", values["DocQRTable"]);
            Assert.Equal("TMPPHIEUGIAOHANGView_100001", values["ViewTablePrefix"]);
            Assert.Equal("IfsTable,DocQRTable,ViewTablePrefix", string.Join(",", filled));
        }

        [Fact]
        public void FillMissing_is_a_no_op_when_every_managed_name_is_explicit()
        {
            var values = new Dictionary<string, string>
            {
                ["TmpTable"] = "T", ["IfsTable"] = "I", ["DocQRTable"] = "D", ["ViewTablePrefix"] = "V"
            };
            Assert.Empty(DeliveryPhysicalObjectNaming.FillMissing(values, "X1"));
            Assert.Equal("T", values["TmpTable"]);
        }

        [Fact]
        public void Only_core_names_are_derived_because_SP_GiaoDB_and_OrderTable_names_switch_behavior()
        {
            var managed = DeliveryPhysicalObjectNaming.ManagedKeys;
            Assert.Equal(4, managed.Count);
            foreach (string behaviorSwitch in new[]
            {
                "TmpTableSP", "IfsTableSP", "DocQRTableSP", "TmpTableGiaoDB", "IfsTableGiaoDB",
                "DocQRTableGiaoDB", "OrderTable", "OrderTableGiaoDacBiet", "GearHistoryColumn"
            })
                Assert.DoesNotContain(behaviorSwitch, managed);
        }

        [Fact]
        public void Resolver_and_admin_form_apply_adapter_naming_before_validation_and_provisioning()
        {
            string resolver = Read("CustomerDeliveryProfileResolver.source.cs");
            string form = Read("FormDeliveryCustomerProfile.source.cs");

            Assert.Contains("public static string NormalizeConfigJson(string json, string customerNo)", resolver);
            Assert.Contains("DeliveryPhysicalObjectNaming.FillMissing", resolver);
            // Identity path and full-profile path both normalize before deserializing/validating.
            Assert.Equal(2, resolver.Split(new[] { "json = NormalizeConfigJson(json," }, StringSplitOptions.None).Length - 1);
            int normalize = resolver.IndexOf("json = NormalizeConfigJson(json, Convert.ToString(reader[\"CustomerNo\"]))", StringComparison.Ordinal);
            int validate = normalize < 0 ? -1 : resolver.IndexOf("Validate(runtime.Delivery);", normalize, StringComparison.Ordinal);
            Assert.True(normalize >= 0 && validate > normalize,
                "Normalization must happen before Validate() in the full profile path.");

            // The admin form must provision/save the normalized JSON, never the raw editor text.
            Assert.Contains("CustomerDeliveryProfileResolver", form);
            Assert.Contains(".NormalizeConfigJson(editor.Text.Trim(), _customerNo)", form);
            Assert.Contains("SaveDeliveryCustomerConfigJson(_site, _customerNo, mode, source, configJson)", form);
            Assert.Contains("@DeliveryConfigJson\", System.Data.SqlDbType.NVarChar, -1).Value = configJson;", form);
            Assert.DoesNotContain("@DeliveryConfigJson\", System.Data.SqlDbType.NVarChar, -1).Value = editor.Text.Trim();", form);
        }
    }
}
