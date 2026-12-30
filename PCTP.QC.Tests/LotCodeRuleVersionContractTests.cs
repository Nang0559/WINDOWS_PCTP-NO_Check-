using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class LotCodeRuleVersionContractTests
    {
        private static string Read(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing LOT rule source fixture: " + name);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Migration_keeps_internal_lot_identity_and_adds_versioned_business_code_registration()
        {
            string sql = Read("154_MES_LotCodeRuleVersionAndIssuance.sql");
            Assert.Contains("MigrationVersion='129'", sql);
            Assert.Contains("MES.FVN_LotCodeRuleVersion", sql);
            Assert.Contains("MES.FVN_LotCodeSequence", sql);
            Assert.Contains("MES.FVN_LotCodeRegistration", sql);
            Assert.Contains("MES.usp_FVN_LotCodeRule_SaveDraft", sql);
            Assert.Contains("MES.usp_FVN_LotCodeRule_Publish", sql);
            Assert.Contains("MES.usp_FVN_LotCodeRule_Preview", sql);
            Assert.Contains("MES.usp_FVN_LotCode_Register", sql);
            Assert.Contains("MES.usp_FVN_LotCode_Resolve", sql);
            Assert.Contains("MES.vw_FVN_LotCodeRegistrationAdmin", sql);
            string repo = Read("LotCodeRuleRepository.source.cs");
            Assert.Contains("MES.usp_FVN_LotCode_Resolve", repo);
            Assert.Contains("ResolveBusinessCode", repo);
            Assert.Contains("MES.tr_FVN_ProductionLot_RegisterBusinessLotCode", sql);
            Assert.Contains("MaterialLotId", sql);
            Assert.Contains("InternalLotNo", sql);
            Assert.Contains("ProductionLotCode", sql);
        }

        [Fact]
        public void Migration_154_has_corrected_sql_exec_and_machine_conversion_syntax()
        {
            string sql = Read("154_MES_LotCodeRuleVersionAndIssuance.sql");
            Assert.DoesNotContain("@ShiftCode=CASE", sql);
            Assert.Contains("@ShiftCode=@ResolvedShift", sql);
            Assert.DoesNotContain("SET @MachineCode=NULLIF(LTRIM(RTRIM(@MachineCode)),N''));", sql);
            Assert.Contains("SET @MachineNo=NULLIF(LTRIM(RTRIM(@MachineCode)),N'');", sql);
        }

        [Fact]
        public void Container_qr_is_a_unique_handling_unit_linked_to_one_canonical_lot()
        {
            string sql = Read("155_MES_HandlingUnitAndContainerQr.sql");
            Assert.Contains("MES.FVN_HandlingUnit", sql);
            Assert.Contains("MES.FVN_HandlingUnitContent", sql);
            Assert.Contains("UQ_FVN_HandlingUnit_Qr", sql);
            Assert.Contains("UQ_FVN_HandlingUnitContent_OneLot", sql);
            Assert.Contains("MES.usp_FVN_HandlingUnit_ResolveQr", sql);
            Assert.Contains("FVN-HU:", sql);
            Assert.Contains("ProductionLotCode", sql);
            string form = Read("FormHandlingUnitPacking.source.cs");
            Assert.Contains("Đóng gói LOT / phát hành QR thùng", form);
            Assert.Contains("IN TEM QR THÙNG", form);
            Assert.Contains("InternalLotNo", form);
            Assert.Contains("ProductionLotCode", form);
        }

        [Fact]
        public void Delivery_scans_container_qr_and_reserves_the_container_lot_not_fifo()
        {
            string sql = Read("156_MES_DeliveryHandlingUnitQrExactLotScan.sql");
            Assert.Contains("FVN-HU:", sql);
            Assert.Contains("@ContainerStatus<>'SEALED'", sql);
            Assert.Contains("@ContainerMaterialLotId IS NULL OR b.MaterialLotId=@ContainerMaterialLotId", sql);
            Assert.Contains("MES.FVN_HandlingUnitDeliveryClaim", sql);
            Assert.Contains("MES.usp_FVN_HandlingUnit_ReleaseDeliveryClaim", sql);
            Assert.Contains("HandlingUnitStatus='SHIPPED'", sql);
            Assert.Contains("ProductionLotCode", sql);
        }

        [Fact]
        public void Published_rule_is_versioned_and_production_lot_keeps_20_character_identity()
        {
            string sql = Read("154_MES_LotCodeRuleVersionAndIssuance.sql");
            Assert.Contains("RuleStatus='DRAFT'", sql);
            Assert.Contains("RuleStatus='PUBLISHED'", sql);
            Assert.Contains("RuleStatus='RETIRED'", sql);
            Assert.Contains("PublishedAtUtc", sql);
            Assert.Contains("RuleStatus='PUBLISHED' AND v.EffectiveFrom<=@Date", sql);
            Assert.Contains("No published rule applies", sql);
            Assert.Contains("Rollout is backward compatible", sql);
            Assert.Contains("Published rule scope", sql);
            Assert.Contains("Keep prior published versions", sql);
        }

        [Fact]
        public void UI_exposes_draft_preview_publish_retire_and_existing_lot_registration()
        {
            string form = Read("FormLotCodeRuleAdmin.source.cs");
            string menu = Read("FormIfsMapCenter.lot-rule.source.cs");
            Assert.Contains("LƯU BẢN NHÁP", form);
            Assert.Contains("XEM TRƯỚC", form);
            Assert.Contains("PHÁT HÀNH", form);
            Assert.Contains("NGỪNG HIỆU LỰC", form);
            Assert.Contains("ĐĂNG KÝ / CẤP MÃ", form);
            Assert.Contains("LOT CODE ĐÃ CẤP", form);
            Assert.Contains("LotNo nội bộ", form);
            Assert.Contains("FindMaterialLotId", form);
            Assert.Contains("QUY TẮC / PHÁT HÀNH LOT", menu);
        }

        [Fact]
        public void Production_execution_passes_lot_purpose_and_receives_the_business_code()
        {
            string sql = Read("154_MES_LotCodeRuleVersionAndIssuance.sql");
            string productionUi = Read("FormDieuHanhSanXuat.lot-purpose.source.cs");
            string executionRepository = Read("ProductionExecutionRepository.lot-purpose.source.cs");
            Assert.Contains("@LotPurposeCode varchar(3)='1'", sql);
            Assert.Contains("LotPurposeCode=@LotPurposeCode", sql);
            Assert.Contains("@ProductionLotCode ProductionLotCode", sql);
            Assert.Contains("1 - Bình thường", productionUi);
            Assert.Contains("2 - Hàng sửa", productionUi);
            Assert.Contains("3 - Hàng áp dụng đặc biệt", productionUi);
            Assert.Contains("@LotPurposeCode", executionRepository);
            Assert.Contains("ProductionLotCode", productionUi);
        }

        [Fact]
        public void Template_supports_document_segments_and_safe_sequence_scopes()
        {
            string sql = Read("154_MES_LotCodeRuleVersionAndIssuance.sql");
            foreach (string token in new[] { "{Date}", "{Shift}", "{LotSeq}", "{Machine}", "{MachineNo}", "{LotPurpose}", "{PartNo}", "{Site}" })
                Assert.Contains(token, sql);
            foreach (string reset in new[] { "DAILY", "DAILY_SHIFT", "DAILY_MACHINE", "DAILY_PART", "DAILY_PART_SHIFT", "DAILY_PART_MACHINE", "GLOBAL" })
                Assert.Contains(reset, sql);
            Assert.Contains("UPDLOCK,HOLDLOCK", sql);
            Assert.Contains("[{Shift}].", sql);
            Assert.Contains("{MachineNo}", sql);
            Assert.Contains("UQ_FVN_LotCodeReg_Code", sql);
        }

        [Fact]
        public void Migration_158_adds_validated_state_and_validation_procedure()
        {
            string sql = Read("158_MES_LotCodeRuleLifecycleHardening.sql");
            Assert.Contains("MigrationVersion='154'", sql);
            Assert.Contains("'DRAFT','VALIDATED','PUBLISHED','RETIRED'", sql);
            Assert.Contains("MES.usp_FVN_LotCodeRule_ValidateCore", sql);
            Assert.Contains("MES.usp_FVN_LotCodeRule_Validate ", sql);
            Assert.Contains("@S NOT IN('DRAFT','VALIDATED')", sql);
            Assert.Contains("EffectiveFrom is on/before the date of LOTs already issued", sql);
            Assert.Contains("Worst-case LOT code is longer than 120", sql);
            string repo = Read("LotCodeRuleRepository.source.cs");
            Assert.Contains("MES.usp_FVN_LotCodeRule_Validate", repo);
            Assert.Contains("KIỂM TRA", Read("FormLotCodeRuleAdmin.source.cs"));
        }

        [Fact]
        public void Migration_158_retires_only_the_selected_version_and_keeps_rule_enabled()
        {
            string sql = Read("158_MES_LotCodeRuleLifecycleHardening.sql");
            int start = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_LotCodeRule_Retire", StringComparison.Ordinal);
            Assert.True(start > 0);
            int end = sql.IndexOf("\nGO", start, StringComparison.Ordinal);
            string retire = sql.Substring(start, end - start);
            Assert.Contains("WHERE RuleVersionId=@RuleVersionId", retire);
            Assert.DoesNotContain("IsEnabled=0", retire);
            Assert.DoesNotContain("WHERE RuleId=", retire);
        }

        [Fact]
        public void Migration_158_uses_one_renderer_without_stray_separators()
        {
            string sql = Read("158_MES_LotCodeRuleLifecycleHardening.sql");
            Assert.Contains("MES.fn_FVN_LotCode_Normalize", sql);
            Assert.Contains("MES.fn_FVN_LotCode_Render", sql);
            Assert.Contains("REPLACE(@C,N'..',N'.')", sql);
            int reg = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_LotCode_Register", StringComparison.Ordinal);
            int prev = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_LotCodeRule_Preview", StringComparison.Ordinal);
            Assert.True(reg > 0 && prev > 0);
            Assert.Contains("MES.fn_FVN_LotCode_Render(", sql.Substring(reg));
            Assert.DoesNotContain("REPLACE(@Code,N'{Shift}'", sql.Substring(reg));
        }

        [Fact]
        public void Migration_158_records_legacy_v1_and_protects_registrations()
        {
            string sql = Read("158_MES_LotCodeRuleLifecycleHardening.sql");
            Assert.Contains("LEGACY20-", sql);
            Assert.Contains("{LegacyLotNo}", sql);
            Assert.Contains("MIGRATION-158", sql);
            Assert.Contains("MES.tr_FVN_LotCodeRegistration_Immutable", sql);
            Assert.Contains("AFTER UPDATE,DELETE", sql);
            Assert.Contains("MigrationVersion='158'", sql);
        }

        [Fact]
        public void Migration_159_scopes_rules_by_part_department_and_line_with_most_specific_winning()
        {
            string sql = Read("159_MES_LotCodeRuleDepartmentScopeAndPermission.sql");
            Assert.Contains("MigrationVersion='158'", sql);
            Assert.Contains("ADD DepartmentCode varchar(4) NULL", sql);
            Assert.Contains("ADD LotLineCode varchar(3) NULL", sql);
            Assert.Contains("r.DepartmentCode IS NULL OR r.DepartmentCode=@Dept", sql);
            Assert.Contains("r.LotLineCode IS NULL OR r.LotLineCode=@Line", sql);
            Assert.Contains("CASE WHEN r.PartNo=@Part THEN 4 ELSE 0 END", sql);
            Assert.Contains("DAILY_SHIFT_MACHINE", sql);
            Assert.Contains("MES.FVN_ProductionOrder o ON o.ProductionOrderId=pl.ProductionOrderId", sql);
            Assert.Contains("ISNULL(r.DepartmentCode,'')=ISNULL(@Dept,'')", sql);
        }

        [Fact]
        public void Migration_159_adds_own_permission_and_default_lo_drafts_never_published()
        {
            string sql = Read("159_MES_LotCodeRuleDepartmentScopeAndPermission.sql");
            Assert.Contains("'MES.LOT_CODE_RULE'", sql);
            Assert.Contains("'MES.IFS_MAP_CENTER'", sql);
            Assert.Contains("[{Shift}].{Date}.{LotSeq}.{MachineNo}.{LotPurpose}", sql);
            Assert.Contains("'DRAFT',N'[{Shift}].{Date}.{LotSeq}.{MachineNo}.{LotPurpose}'", sql);
            Assert.DoesNotContain("'PUBLISHED',N'[{Shift}]", sql);
            Assert.Contains("MigrationVersion='159'", sql);
            string repo = Read("LotCodeRuleRepository.source.cs");
            Assert.Contains("\"MES.LOT_CODE_RULE\"", repo);
            Assert.DoesNotContain("IfsMapCenterRepository.HubFunctionCode", repo);
            Assert.DoesNotContain("IfsMapCenterRepository.HubFunctionCode", Read("FormLotCodeRuleAdmin.source.cs"));
        }

        [Fact]
        public void Main_menu_opens_the_lot_rule_screen_under_system_configuration()
        {
            string menu = Read("src/Main_APP.Menu.cs");
            Assert.Contains("_menuQuanTri.Elements.Add(CreateMenuItem(\"menuLotCodeRule\"", menu);
            Assert.Contains("[\"menuLotCodeRule\"] = \"MES.LOT_CODE_RULE\"", menu);
            Assert.Contains("new PCTP.Modules.IfsSync.FormLotCodeRuleAdmin(site)", menu);
            Assert.Contains("DepartmentCode", Read("FormLotCodeRuleAdmin.source.cs"));
        }

        [Fact]
        public void Screen_registers_rules_for_site_part_department_and_line_with_a_separate_code_and_label_preview()
        {
            string form = Read("FormLotCodeRuleAdmin.source.cs");
            string repo = Read("LotCodeRuleRepository.source.cs");

            // Scope: Part / Department / Line are standard lookups fed from master data (no typing); empty = all.
            Assert.Contains("FvnPartLookupEdit _partNo", form);
            Assert.Contains("FvnDepartmentLookupEdit _department", form);
            Assert.Contains("FvnProductionLineLookupEdit _lineCode", form);
            Assert.Contains("GetScopeLookups", repo);
            Assert.Contains("MES.vw_FVN_ProductionLotDepartmentScope", repo);
            Assert.Contains("GetPartNos", repo);
            Assert.Contains("Toàn Site", form);
            Assert.Contains("RULE ÁP DỤNG", form);

            // "Which rule applies" must mirror usp_FVN_LotCode_Register: Part 4 + Department 2 + Line 1, published only.
            Assert.Contains("ResolveApplicableRule", repo);
            Assert.Contains("v.RuleStatus='PUBLISHED'", repo);
            Assert.Contains("CASE WHEN r.PartNo=@PartNo THEN 4 ELSE 0 END", repo);
            Assert.Contains("CASE WHEN r.DepartmentCode IS NOT NULL THEN 2 ELSE 0 END", repo);
            Assert.Contains("CASE WHEN r.LotLineCode IS NOT NULL THEN 1 ELSE 0 END", repo);

            // Preview has its own sample inputs, separate from "register an existing LOT"; machine comes from Department + Line.
            Assert.Contains("_pvMachine", form);
            Assert.Contains("MachineFor(", form);
            Assert.DoesNotContain("_previewSequence", form);
            Assert.Contains("XEM TEM", form);
            Assert.Contains("LabelReportService.CreateReport(PCTP.Shared.Labels.FvnLabelCatalog.CartonCode, table)", form);
            Assert.DoesNotContain("HandlingUnitLabelReport", form);
            Assert.Contains("MẪU XEM TRƯỚC", form);
            Assert.Contains("string partNo = null", repo);
        }
    }
}