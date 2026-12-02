using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class CustomerDeliveryProfileAdministrationContractTests
    {
        private static string Read(string file) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

        [Fact]
        public void Migration_148_provides_dynamic_customer_map_crud_and_audit_without_customer_seeds()
        {
            string sql = Read("148_MES_CustomerAndDeliveryProfileAdministration.sql");
            Assert.Contains("ALTER PROCEDURE MES.usp_FVN_CustomerMap_Save", sql);
            Assert.Contains("MES.usp_FVN_CustomerMap_Delete", sql);
            Assert.Contains("MES.FVN_CustomerMapAudit", sql);
            Assert.Contains("UX_FVN_CustomerMap_Site_ConfigKey_Active", sql);
            Assert.Contains("VALUES('148'", sql);
            foreach (string legacyCustomerNo in new[] { "100001", "100002", "100003" })
                Assert.DoesNotContain(legacyCustomerNo, sql);
        }

        [Fact]
        public void Profile_mapping_worksheet_is_not_limited_to_three_legacy_customers()
        {
            string worksheet = Read("142_ProfileMapping_Worksheet.sql");
            foreach (string legacyCustomerNo in new[] { "100001", "100002", "100003" })
                Assert.DoesNotContain(legacyCustomerNo, worksheet);
            Assert.DoesNotContain("N'HVN'", worksheet);
            Assert.DoesNotContain("N'YMVN'", worksheet);
            Assert.DoesNotContain("N'HONDA TRADING'", worksheet);
            Assert.Contains("FROM MES.FVN_CustomerMap", worksheet);
        }

        [Fact]
        public void Existing_customer_map_screen_opens_dynamic_typed_profile_manager_and_deactivates_safely()
        {
            string customerForm = Read("FormCustomerIfsMap.source.cs");
            Assert.Contains("Delivery Profile…", customerForm);
            Assert.Contains("new FormDeliveryCustomerProfile", customerForm);
            Assert.Contains("_repository.DeleteCustomerMap", customerForm);
            Assert.Contains("SaveCustomerMap(_site, customerNo, configKey, displayName, true)", customerForm);
            Assert.Contains("đang ngưng tại Site", customerForm);
            Assert.Contains("ExistsInIfs", customerForm);
            Assert.DoesNotContain("Hãy khai báo và kích hoạt khách hàng tại Site trước khi cấu hình Delivery Profile.", customerForm);
            foreach (string legacyCustomerNo in new[] { "100001", "100002", "100003" })
                Assert.DoesNotContain(legacyCustomerNo, customerForm);
        }

        [Fact]
        public void Typed_profile_form_exposes_add_edit_and_logical_delete()
        {
            string profileForm = Read("FormDeliveryCustomerProfile.source.cs");
            Assert.Contains("Button(\"THÊM\"", profileForm);
            Assert.Contains("Button(\"SỬA\"", profileForm);
            Assert.Contains("Button(\"XÓA / NGƯNG\"", profileForm);
            Assert.Contains("SaveDeliveryCustomerProfile", profileForm);
            Assert.Contains("DeleteDeliveryCustomerProfile", profileForm);
        }

        [Fact]
        public void Repository_calls_the_approved_site_scoped_sql_procedures()
        {
            string repository = Read("IfsMapCenterRepository.source.cs");
            Assert.Contains("MES.usp_FVN_CustomerMap_Delete", repository);
            Assert.Contains("MES.usp_FVN_DeliveryCustomerProfile_Save", repository);
            Assert.Contains("MES.usp_FVN_DeliveryCustomerProfile_Delete", repository);
            Assert.Contains("DemandActionAndScope(HubFunctionCode, \"EDIT\", \"SITE\", site, site)", repository);
        }
        [Fact]
        public void Migration_149_stores_customer_delivery_configuration_as_data_and_audits_changes()
        {
            string sql = Read("149_MES_DynamicCustomerDeliveryConfiguration.sql");
            Assert.Contains("DeliveryConfigJson", sql);
            Assert.Contains("MES.usp_FVN_DeliveryCustomerConfig_Save", sql);
            Assert.Contains("MES.usp_FVN_DeliveryCustomerConfig_Resolve", sql);
            Assert.Contains("MES.usp_FVN_DeliveryCustomerConfig_ResolveAny", sql);
            Assert.Contains("MES.FVN_DeliveryCustomerConfigAudit", sql);
            Assert.Contains("OPENJSON", sql);
            foreach (string legacyCustomerNo in new[] { "100001", "100002", "100003" })
                Assert.DoesNotContain(legacyCustomerNo, sql);
        }

        [Fact]
        public void Dynamic_customer_configuration_is_editable_from_the_profile_screen()
        {
            string profileForm = Read("FormDeliveryCustomerProfile.source.cs");
            string repository = Read("IfsMapCenterRepository.source.cs");
            Assert.Contains("CẤU HÌNH ĐỘNG JSON", profileForm);
            Assert.Contains("GetDeliveryCustomerConfigJson", repository);
            Assert.Contains("SaveDeliveryCustomerConfigJson", repository);
            Assert.Contains("MES.usp_FVN_DeliveryCustomerConfig_Save", repository);
        }

        [Fact]
        public void TABLE_ORDER_profile_can_provision_and_validate_its_source_table()
        {
            string profileForm = Read("FormDeliveryCustomerProfile.source.cs");
            string migration = Read("152_MES_DeliveryOrderSourceTableProvisioning.sql");
            Assert.Contains("KIỂM TRA / DỰNG OBJECT", profileForm);
            Assert.Contains("MES.usp_FVN_DeliveryProfile_ProvisionConfiguredObjects", profileForm);
            Assert.Contains("TABLE_ORDER", migration);
            Assert.Contains("CREATE TABLE dbo.", migration);
            Assert.Contains("Oder_no", migration);
            Assert.Contains("NgayGiao", migration);
            Assert.Contains("Part_no", migration);
            Assert.Contains("Slgiao", migration);
            Assert.Contains("chưa có dữ liệu PO", profileForm);
        }

        [Fact]
        public void Profile_provisioning_covers_all_configured_object_types_with_approved_templates()
        {
            string profileForm = Read("FormDeliveryCustomerProfile.source.cs");
            string migration = Read("153_MES_DeliveryProfileObjectProvisioning.sql");
            string resolver = Read("CustomerDeliveryProfileResolver.source.cs");
            Assert.Contains("KIỂM TRA / DỰNG OBJECT", profileForm);
            Assert.Contains("TmpTableSP", migration);
            Assert.Contains("TmpTableGiaoDB", migration);
            Assert.Contains("IfsTableSP", migration);
            Assert.Contains("DocQRTableGiaoDB", migration);
            Assert.Contains("MES.usp_FVN_DeliveryOrderSource_EnsureTable", migration);
            Assert.Contains("CREATE TABLE", migration);
            Assert.Contains("FVN_IFSPHIEUGIAOHANG", migration);
            Assert.Contains("ViewTablePrefix", migration);
            Assert.Contains("DEPRECATED", migration);
            Assert.Contains("ValidateOptionalIdentifier(options.ViewTablePrefix", resolver);
            Assert.Contains("Không tạo bảng hostname", migration);
            Assert.Contains("PROFILE_PREFLIGHT", resolver);
            Assert.Contains("@Provision", resolver);
            Assert.Contains("tự dựng bảng theo đúng cấu hình profile", resolver);
            Assert.Contains("IsMissingProfileObject", resolver);
        }

        [Fact]
        public void Delivery_profile_preflight_uses_OPENJSON_key_lookup_and_has_deployed_hotfix()
        {
            string migration153 = Read("153_MES_DeliveryProfileObjectProvisioning.sql");
            string migration157 = Read("157_MES_DeliveryProfileProvisioningJsonPathFix.sql");
            Assert.Contains("OPENJSON(@Delivery)", migration153);
            Assert.DoesNotContain("JSON_VALUE(@Delivery,N'$.'+v.ConfigKey)", migration153);
            Assert.Contains("j.[key]=v.ConfigKey", migration153);
            Assert.Contains("MigrationVersion='153'", migration157);
            Assert.Contains("OPENJSON(@Delivery)", migration157);
            Assert.DoesNotContain("JSON_VALUE(@Delivery,N'$.'+v.ConfigKey)", migration157);
            Assert.Contains("MigrationVersion='157'", migration157);
        }

        [Fact]
        public void Delivery_entry_points_resolve_customer_profiles_from_SQL_not_a_compiled_registry()
        {
            string config = Read("CustomerTableConfig.source.cs");
            string factory = Read("GiaoHangKhachFactory.source.cs");
            string navigator = Read("WarehouseProcessNavigator.customer-picker.source.cs");
            string shell = Read("Main_APP.customer-picker.source.cs");
            string picker = Read("FormDeliveryCustomerPicker.source.cs");
            Assert.DoesNotContain("_configs", config);
            Assert.DoesNotContain("HondaVietnam", config);
            Assert.DoesNotContain("YamahaVietnam", config);
            Assert.DoesNotContain("Customer100003", config);
            Assert.Contains("ResolveAny", config);
            Assert.Contains("ResolveAny", factory);
            Assert.DoesNotContain("CustomerTableConfig.GetForDelivery", factory);
            Assert.Contains("FormDeliveryCustomerPicker", navigator);
            Assert.Contains("OpenGiaoHangCustomerPicker", shell);
            foreach (string legacyCustomerNo in new[] { "100001", "100002", "100003" })
                Assert.DoesNotContain(legacyCustomerNo, shell);
            Assert.Contains("GetActiveCustomers", picker);
        }

        [Fact]
        public void Table_order_special_customer_rules_use_profile_customer_table_and_dock()
        {
            string tableOrder = Read("TableOrderRepo.dynamic-customer.source.cs");
            Assert.DoesNotContain("YmvnCustomerNo", tableOrder);
            Assert.DoesNotContain("Purchase_Order_YMVN", tableOrder);
            Assert.DoesNotContain("VSP1", tableOrder);
            Assert.DoesNotContain("GearYMVN", tableOrder);
            Assert.Contains("GetConfiguredOrderTable", tableOrder);
            Assert.Contains("GetConfiguredCustomerNo", tableOrder);
            Assert.Contains("GetConfiguredSpDockCode", tableOrder);
        }

        [Fact]
        public void Legacy_delivery_form_no_longer_embeds_customer_order_table_or_dock_values()
        {
            string legacyForm = Read("LegacyGIAOHANGYMN.dynamic-customer.source.cs");
            Assert.DoesNotContain("100002", legacyForm);
            Assert.DoesNotContain("Purchase_Order_YMVN", legacyForm);
            Assert.DoesNotContain("VSP1", legacyForm);
            Assert.Contains("CustomerTableConfig.GetForDelivery", legacyForm);
            Assert.Contains("_customerNoSql", legacyForm);
            Assert.Contains("_orderTable", legacyForm);
            Assert.Contains("_dockCodeSql", legacyForm);
            Assert.Contains("CurrentTmpTable", legacyForm);
            Assert.Contains("CurrentDocQrTable", legacyForm);
        }

        [Fact]
        public void Legacy_DOCQR_form_resolves_customer_and_qr_table_from_profile()
        {
            string docQr = Read("LegacyYMVNDOCQRCODE.dynamic-customer.source.cs");
            Assert.DoesNotContain("100002", docQr);
            Assert.DoesNotContain("100001", docQr);
            Assert.DoesNotContain("100003", docQr);
            Assert.Contains("CustomerTableConfig.GetForDelivery", docQr);
            Assert.Contains("_docQrTable", docQr);
            Assert.Contains("new GIAOHANGYMN(_customerNo)", docQr);
        }

    }
}
