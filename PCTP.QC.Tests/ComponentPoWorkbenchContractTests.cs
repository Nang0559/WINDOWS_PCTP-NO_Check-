using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentPoWorkbenchContractTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void PoDetailHasLinesReceivedLotsAndWorkflowHistoryTabs()
    {
        string form = Read("FormKhoLinhKien.source.cs");
        Assert.Contains("Mở hồ sơ PO (8 khu vực)", form, StringComparison.Ordinal);
        Assert.Contains("OpenSelectedPoDetail", form, StringComparison.Ordinal);
        string detail = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("Thông tin PO / dòng hàng", detail, StringComparison.Ordinal);
        Assert.Contains("Nhận hàng thực tế (luồng QR chuẩn)", detail, StringComparison.Ordinal);
        Assert.Contains("Lịch sử PO", detail, StringComparison.Ordinal);
        Assert.Contains("ReceivedHuQr", detail, StringComparison.Ordinal);
        Assert.Contains("PrintStatus", detail, StringComparison.Ordinal);
    }

    [Fact]
    public void SelectedPoCanOpenItsOwnReceiptScreenAndRefreshTheSameOrder()
    {
        string form = Read("FormKhoLinhKien.source.cs");
        Assert.Contains("Mở PO đang chọn → Nhận hàng", form, StringComparison.Ordinal);
        Assert.Contains("OpenSelectedPoForReceiving", form, StringComparison.Ordinal);
        Assert.Contains("OpenPoDetail(row, true)", form, StringComparison.Ordinal);
        Assert.Contains("ComponentPoStatus.Released", form, StringComparison.Ordinal);
        Assert.Contains("LoadPoOrders();", form, StringComparison.Ordinal);
    }

    [Fact]
    public void ReceiptAndHuReadModelIsScopedToTheSelectedPo()
    {
        string source = Read("ComponentPoStatus.source.cs");
        Assert.Contains("DataTable ListLotReceipts(long purchaseOrderId)", source, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_ComponentReceiptLine", source, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_HandlingUnit h", source, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_HandlingUnitLifecycle", source, StringComparison.Ordinal);
        Assert.Contains("LEFT JOIN MES.FVN_HandlingUnitLabelPrint", source, StringComparison.Ordinal);
        Assert.Contains("DemandOrderScope(purchaseOrderId, \"VIEW\")", source, StringComparison.Ordinal);
    }

    [Fact]
    public void PoHistoryCombinesWorkflowReceiptAndHuPrintEvents()
    {
        string source = Read("ComponentPoStatus.source.cs");
        Assert.Contains("UNION ALL", source, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnitLabelPrint", source, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_ComponentReceiptLine", source, StringComparison.Ordinal);
        Assert.Contains("N'IN TEM HU'", source, StringComparison.Ordinal);
        Assert.Contains("N'NHẬN HÀNG'", source, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_ComponentPoDeliveryScheduleEvent", source, StringComparison.Ordinal);
        Assert.Contains("N'LỊCH GIAO '", source, StringComparison.Ordinal);
        Assert.Contains("N'; Vị trí='", source, StringComparison.Ordinal);
        Assert.Contains("N'; Location IFS='", source, StringComparison.Ordinal);
        Assert.Contains("InventoryTransactionId", source, StringComparison.Ordinal);
    }

    [Fact]
    public void LotReceiptPackSpecUsesSupplierFromPurchaseOrderHeader()
    {
        string source = Read("ComponentPoStatus.source.cs");
        Assert.Contains("JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId=l.PurchaseOrderId", source, StringComparison.Ordinal);
        Assert.Contains("s.SupplierCode IN (ISNULL(po.SupplierCode,N''),N'')", source, StringComparison.Ordinal);
        Assert.DoesNotContain("s.SupplierCode IN (h.SupplierCode,N'')", source, StringComparison.Ordinal);
        Assert.DoesNotContain("s.SupplierCode=h.SupplierCode", source, StringComparison.Ordinal);
        Assert.Contains("s.SupplierCode IN (ISNULL(po.SupplierCode,N''),N'')", source, StringComparison.Ordinal);
        Assert.Contains("l.PartNo,l.PartDescription,l.UnitCode,po.SupplierCode", source, StringComparison.Ordinal);
    }

    [Fact]
    public void DedicatedPoDetailExposesAllEightBusinessAreasAndHuQrPrintActions()
    {
        string form = Read("FormComponentPurchaseOrderDetail.source.cs");
        foreach (string tab in new[]
        {
            "Thông tin PO / dòng hàng", "Phát hành & in tem PO (16/A4)", "Kế hoạch nhận hàng",
            "Nhận hàng thực tế (luồng QR chuẩn)", "Tem đã phát hành / số tem HU",
            "Vòng đời HU", "Đối soát nhập kho (chỉ đọc)", "Lịch sử PO"
        })
            Assert.Contains(tab, form, StringComparison.Ordinal);
        Assert.Contains("ReceivedHuQr|QR HU đã nhận|280", form, StringComparison.Ordinal);
        Assert.Contains("PlannedHuQty", form, StringComparison.Ordinal);
        Assert.Contains("UnprintedHuCount", form, StringComparison.Ordinal);
        Assert.Contains("AddPage(\"Đối soát nhập kho (chỉ đọc)\", BuildStockPage())", form, StringComparison.Ordinal);
        Assert.Contains("BuildStockPage()", form, StringComparison.Ordinal);
        Assert.Contains("OpenSlotMapping()", form, StringComparison.Ordinal);
        Assert.Contains("new FormSlotMesLocation(_site)", form, StringComparison.Ordinal);
        Assert.Contains("không ghi sổ lần hai", form, StringComparison.OrdinalIgnoreCase);
        Assert.Contains("TargetSlotDisplay|Kho / Khu vực / Slot nhận|300", form, StringComparison.Ordinal);
        Assert.Contains("new FormComponentHuLabelReprint(new[]{_site},qr.Trim())", form, StringComparison.Ordinal);
        Assert.Contains("new FormTachTemLinhKien(service,_site,qr)", form, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitOperationService.ValidateComponentMergeSelection", form, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitOperationService.DraftMerge(", form, StringComparison.Ordinal);
        Assert.Contains("ComponentTemLabelPrinter.PrintAndPostDraft", form, StringComparison.Ordinal);
        Assert.Contains("GHÉP CÁC HU ĐÃ CHỌN", form, StringComparison.Ordinal);
        Assert.Contains("IN BỘ TEM HU GỬI NHÀ CUNG CẤP (16 TEM/A4)", form, StringComparison.Ordinal);
        Assert.Contains("PlannedHuQr", form, StringComparison.Ordinal);
        Assert.Contains("ComponentPoLabelFlow.PrintSupplierSet", form, StringComparison.Ordinal);
    }

    [Fact]
    public void TabsUseDistinctOperationalReadModelsAndExposeDeliveryAlerts()
    {
        string form = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("_planGrid.DataSource=BuildPlanRows(_lines,_schedules)", form, StringComparison.Ordinal);
        Assert.Contains("_receiptGrid.DataSource=ReceiptRows(_lots)", form, StringComparison.Ordinal);
        Assert.Contains("_huGrid.DataSource=ComponentPoTemRows.Sort(BuildHuRows(_lots)", form, StringComparison.Ordinal);
        Assert.Contains("_stockGrid.DataSource=StockRows(_lots)", form, StringComparison.Ordinal);
        Assert.Contains("StockPostingStatus", form, StringComparison.Ordinal);
        Assert.Contains("PendingStockRows(_lots)", form, StringComparison.Ordinal);
        Assert.Contains("DeliveryScheduleNo", form, StringComparison.Ordinal);
        Assert.Contains("UnscheduledReceiptQty", form, StringComparison.Ordinal);
        Assert.Contains("NextDeliveryDate", form, StringComparison.Ordinal);
        Assert.Contains("PackFillStatus", form, StringComparison.Ordinal);
        Assert.Contains("IN TEM HU ĐANG CHỌN", form, StringComparison.Ordinal);
    }

    [Fact]
    public void StockTabDoesNotReopenReceivingAndOnlyReconcilesAlreadyPostedInventory()
    {
        string form = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("AddPage(\"Đối soát nhập kho (chỉ đọc)\", BuildStockPage())", form, StringComparison.Ordinal);
        Assert.DoesNotContain("BuildActionPage(_stockGrid", form, StringComparison.Ordinal);
        Assert.Contains("Tab 3 đã ghi nhận phiếu nhận + giao dịch tồn kho + Slot PART trong cùng transaction", form, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_SlotMesLocation_Assign", Read("SlotMesLocationRepository.source.cs"), StringComparison.Ordinal);
    }

    [Fact]
    public void PoHistorySupportsSearchAutoFilterAndRefreshWithoutChangingSourceEvents()
    {
        string form = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("BuildHistoryPage()", form, StringComparison.Ordinal);
        Assert.Contains("_historyView.OptionsFind.AlwaysVisible = true", form, StringComparison.Ordinal);
        Assert.Contains("_historyView.OptionsView.ShowAutoFilterRow = true", form, StringComparison.Ordinal);
        Assert.Contains("ClearColumnsFilter()", form, StringComparison.Ordinal);
        string source = Read("ComponentPoStatus.source.cs");
        Assert.Contains("LỊCH GIAO ", source, StringComparison.Ordinal);
        Assert.Contains("NHẬN HÀNG", source, StringComparison.Ordinal);
        Assert.Contains("HU ", source, StringComparison.Ordinal);
    }

    [Fact]
    public void HuPreIssueRunsAtPoReleaseEvenWhenComponentLotsAlreadyExist()
    {
        string migration = Read("327_MES_ComponentPoHuLifecycleAndReleaseTrigger.sql");
        int lotTriggerStart = migration.IndexOf("CREATE TRIGGER MES.tr_FVN_ComponentLot_PreIssueHU", StringComparison.Ordinal);
        int poTriggerStart = migration.IndexOf("CREATE TRIGGER MES.tr_FVN_ComponentPO_PreIssueHU", StringComparison.Ordinal);
        int readModelStart = migration.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentPO_HuLifecycle", StringComparison.Ordinal);
        Assert.True(lotTriggerStart >= 0 && poTriggerStart > lotTriggerStart && readModelStart > poTriggerStart);
        string lotTrigger = migration.Substring(lotTriggerStart, poTriggerStart - lotTriggerStart);
        string poTrigger = migration.Substring(poTriggerStart, readModelStart - poTriggerStart);
        Assert.Contains("po.Status IN('RELEASED','PARTIALLY_RECEIVED')", lotTrigger, StringComparison.Ordinal);
        Assert.DoesNotContain("po.Status IN('RELEASED','PARTIALLY_RECEIVED','RECEIVED')", lotTrigger, StringComparison.Ordinal);
        Assert.DoesNotContain("po.Status IN('VALIDATED','RELEASED'", lotTrigger, StringComparison.Ordinal);
        Assert.Contains("AFTER UPDATE", poTrigger, StringComparison.Ordinal);
        Assert.Contains("IF NOT UPDATE(Status) RETURN", poTrigger, StringComparison.Ordinal);
        Assert.Contains("c.Status IN('ISSUED','PARTIALLY_RECEIVED')", poTrigger, StringComparison.Ordinal);
        Assert.Contains("i.Status='RELEASED'", poTrigger, StringComparison.Ordinal);
        Assert.DoesNotContain("i.Status IN('RELEASED','PARTIALLY_RECEIVED','RECEIVED')", poTrigger, StringComparison.Ordinal);
        Assert.Contains("NOT EXISTS", lotTrigger, StringComparison.Ordinal);
        Assert.Contains("rl.InventoryTransactionId IS NOT NULL", lotTrigger, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentLot_EnsurePreIssueHU", poTrigger, StringComparison.Ordinal);
    }

    [Fact]
    public void PerHuLifecycleReadModelFollowsSupplierQrThroughReceiptSplitAndLaterHuOperations()
    {
        string migration = Read("327_MES_ComponentPoHuLifecycleAndReleaseTrigger.sql");
        Assert.Contains("MES.usp_FVN_ComponentPO_HuLifecycle", migration, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_ComponentReceiptHandlingUnitAllocation", migration, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnitOperationLine", migration, StringComparison.Ordinal);
        Assert.Contains("RECEIPT_SPLIT", migration, StringComparison.Ordinal);
        Assert.Contains("HU_SPLIT", migration, StringComparison.Ordinal);
        Assert.Contains("HU_MERGE", migration, StringComparison.Ordinal);
        Assert.Contains("#HuOrigin", migration, StringComparison.Ordinal);
        Assert.Contains("SupplierOriginalQr", migration, StringComparison.Ordinal);
        Assert.Contains("Result set 3: many-to-many mapping", migration, StringComparison.Ordinal);
        Assert.Contains("SupplierOriginalQrCount", migration, StringComparison.Ordinal);
        Assert.Contains("SupplierOriginalQrList", migration, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnitLifecycleEvent", migration, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnitLabelPrint", migration, StringComparison.Ordinal);
        Assert.Contains("MES.vw_FVN_ComponentSupplierReplacementLink", migration, StringComparison.Ordinal);
        Assert.Contains("Thông tin cấp LOT, chưa có phân bổ vật lý theo HU", migration, StringComparison.Ordinal);
        Assert.Contains("InventoryTransactionId", migration, StringComparison.Ordinal);
        Assert.Contains("LabelPrintId=", migration, StringComparison.Ordinal);
        Assert.Contains("LocationDisplay", migration, StringComparison.Ordinal);
    }

    [Fact]
    public void PoHistoryOpensReadOnlyPerHuLifecycleAndPrintHistory()
    {
        string poForm = Read("FormComponentPurchaseOrderDetail.source.cs");
        string lifecycleForm = Read("FormComponentHuLifecycle.source.cs");
        string service = Read("ComponentPoStatus.source.cs");
        Assert.Contains("VÒNG ĐỜI TỪNG TEM HU", poForm, StringComparison.Ordinal);
        Assert.Contains("_po.ListHuLifecycle(_id)", poForm, StringComparison.Ordinal);
        Assert.Contains("new FormComponentHuLifecycle(_poNo,lifecycle)", poForm, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_ComponentPO_HuLifecycle", service, StringComparison.Ordinal);
        Assert.Contains("result.Tables.Count != 3", service, StringComparison.Ordinal);
        Assert.Contains("HuOrigins", service, StringComparison.Ordinal);
        Assert.Contains("DataSet ListHuLifecycle(long purchaseOrderId)", service, StringComparison.Ordinal);
        Assert.Contains("SupplierOriginalQr", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("SupplierOriginalQr", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("CurrentQrPayload", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("_huOrigins = data.Tables[2]", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("rootQrs", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitId", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("FilterEventsForSelectedSupplierLabel()", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("[RelatedQrPayload] IN (", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("OpenSelectedPrintHistory", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("new FormHandlingUnitLabelHistory(qr.Trim())", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("LỊCH SỬ IN TEM HU ĐANG CHỌN", lifecycleForm, StringComparison.Ordinal);
        Assert.Contains("FormHandlingUnitLabelHistory", lifecycleForm, StringComparison.Ordinal);
        Assert.DoesNotContain("CommandType.StoredProcedure", lifecycleForm, StringComparison.Ordinal);
    }

    [Fact]
    public void FullAndFinalReceiptReuseThePrintedSupplierHuLabelWithoutAnotherOriginalPrint()
    {
        string migration = Read("331_MES_ComponentReceiptReuseSupplierHuPrint.sql");
        int partial = migration.IndexOf("IF @RemainingAfter>0", StringComparison.Ordinal);
        int fullFinal = migration.IndexOf("FULL / FINAL receipt must consume", partial, StringComparison.Ordinal);
        int allocation = migration.IndexOf("INSERT MES.FVN_ComponentReceiptHandlingUnitAllocation", fullFinal, StringComparison.Ordinal);
        Assert.True(partial >= 0 && fullFinal > partial && allocation > fullFinal);
        string partialBlock = migration.Substring(partial, fullFinal - partial);
        string fullFinalBlock = migration.Substring(fullFinal, allocation - fullFinal);
        Assert.Contains("usp_FVN_HandlingUnit_LabelPrintRequest", partialBlock, StringComparison.Ordinal);
        Assert.Contains("@PrintPurpose='ORIGINAL'", partialBlock, StringComparison.Ordinal);
        Assert.Contains("LabelSubjectType='HU'", fullFinalBlock, StringComparison.Ordinal);
        Assert.Contains("LabelSubjectId=@SourceHuId", fullFinalBlock, StringComparison.Ordinal);
        Assert.Contains("QrPayloadSnapshot=@Qr", fullFinalBlock, StringComparison.Ordinal);
        Assert.Contains("LabelTemplateCode=N'COMPONENT_CARTON'", fullFinalBlock, StringComparison.Ordinal);
        Assert.Contains("PrintStatus='PRINTED'", fullFinalBlock, StringComparison.Ordinal);
        Assert.DoesNotContain("usp_FVN_HandlingUnit_LabelPrintRequest", fullFinalBlock, StringComparison.Ordinal);
        Assert.Contains("Không tìm thấy bản in tem nhà cung cấp đã xác nhận PRINTED", fullFinalBlock, StringComparison.Ordinal);
        Assert.Contains("LabelPrintId", migration.Substring(allocation), StringComparison.Ordinal);
        string scanForm = Read("FormKiemKeHangVeScan.source.cs");
        Assert.Contains("if (string.Equals(status, \"PRINTED\", StringComparison.OrdinalIgnoreCase))", scanForm, StringComparison.Ordinal);
        Assert.Contains("return true;", scanForm.Substring(scanForm.IndexOf("private bool PrintPendingReceiptLabel", StringComparison.Ordinal)), StringComparison.Ordinal);
    }

    [Fact]
    public void TerminalHuCannotBeReprintedOrReceiveANewQrLabel()
    {
        string migration = Read("330_MES_HuTerminalLabelPrintGuard.sql");
        Assert.Contains("tr_FVN_HULabelPrint_TerminalGuard", migration, StringComparison.Ordinal);
        Assert.Contains("AFTER INSERT", migration, StringComparison.Ordinal);
        Assert.Contains("p.LabelSubjectType='HU'", migration, StringComparison.Ordinal);
        Assert.Contains("l.LifecycleState IN('VOID','RETIRED','CONSUMED','SHIPPED')", migration, StringComparison.Ordinal);
        Assert.Contains("không được in hoặc in lại QR cũ", migration, StringComparison.Ordinal);
        Assert.DoesNotContain("'HOLD'", migration, StringComparison.Ordinal);
    }

    [Fact]
    public void CancelledOrEarlyClosedPoVoidsOnlyUnreceivedSupplierHuAndBlocksNewReceipts()
    {
        string migration = Read("329_MES_ComponentPoTerminalHuLifecycle.sql");
        Assert.Contains("tr_FVN_ComponentReceiptLine_PoOpenGuard", migration, StringComparison.Ordinal);
        Assert.Contains("po.Status IN('CLOSED','CANCELLED')", migration, StringComparison.Ordinal);
        Assert.Contains("po.Status NOT IN('RELEASED','PARTIALLY_RECEIVED','RECEIVED','CLOSED','CANCELLED')", migration, StringComparison.Ordinal);
        Assert.Contains("d.ComponentReceiptLineId IS NULL", migration, StringComparison.Ordinal);
        Assert.Contains("d.ReceivedQty", migration, StringComparison.Ordinal);
        Assert.Contains("d.QrPayload", migration, StringComparison.Ordinal);
        Assert.Contains("d.ReceivedHandlingUnitId", migration, StringComparison.Ordinal);
        Assert.Contains("po.Status='RECEIVED'", migration, StringComparison.Ordinal);
        Assert.Contains("a.ReceivedHandlingUnitId=i.ReceivedHandlingUnitId", migration, StringComparison.Ordinal);
        Assert.Contains("a.LabelPrintId=i.ReceivedLabelPrintId", migration, StringComparison.Ordinal);
        Assert.Contains("tr_FVN_ComponentPO_VoidUnreceivedHU", migration, StringComparison.Ordinal);
        Assert.Contains("i.Status IN('CANCELLED','CLOSED')", migration, StringComparison.Ordinal);
        Assert.Contains("life.LifecycleState='AWAITING_RECEIPT'", migration, StringComparison.Ordinal);
        Assert.Contains("@ToState='VOID'", migration, StringComparison.Ordinal);
        Assert.Contains("@EventType='VOIDED'", migration, StringComparison.Ordinal);
        Assert.Contains("@SourceDocumentType=N'COMPONENT_PO_TERMINAL'", migration, StringComparison.Ordinal);
        string lifecycle = Read("297_MES_HandlingUnitMultiLotAndLifecycleRules.sql");
        Assert.Contains("('AWAITING_RECEIPT','VOID','VOIDED')", lifecycle, StringComparison.Ordinal);
    }

    [Fact]
    public void LegacyUnknownDispositionRemainsRestrictedToKnownLegacyPrints()
    {
        string migration = Read("328_MES_HuLabelLegacyDisposition.sql");
        Assert.Contains("LegacySourceType IS NOT NULL", migration, StringComparison.Ordinal);
        Assert.Contains("PreviousLabelDisposition='LEGACY_UNKNOWN'", migration, StringComparison.Ordinal);
        Assert.Contains("CK_FVN_HULabelPrint_Reason", migration, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='296'", migration, StringComparison.Ordinal);
        Assert.Contains("LEGACY_UNKNOWN chỉ được dùng khi thay thế một bản in legacy đã xác định", Read("296_MES_SharedLabelPrintIdentity.sql"), StringComparison.Ordinal);
        Assert.Contains("LEGACY_UNKNOWN", Read("ComponentTemLabelPrinter.source.cs"), StringComparison.Ordinal);
    }

    [Fact]
    public void ComponentHuReprintUsesVietnameseLookupCodesAndNeverFreeTextReason()
    {
        string printer = Read("ComponentTemLabelPrinter.source.cs");
        Assert.Contains("new LookUpEdit", printer, StringComparison.Ordinal);
        Assert.Contains("Giải thích tiếng Việt", printer, StringComparison.Ordinal);
        Assert.Contains("Tem bị rách, hỏng hoặc bong tróc", printer, StringComparison.Ordinal);
        Assert.Contains("Mã QR không thể quét hoặc đọc được", printer, StringComparison.Ordinal);
        Assert.Contains("lookup.EditValue = null;", printer, StringComparison.Ordinal);
        Assert.Contains("Đã bóc tem cũ khỏi thùng", printer, StringComparison.Ordinal);
        Assert.Contains("SelectReprintReason(owner", printer, StringComparison.Ordinal);
        Assert.Contains("SelectPreviousLabelDisposition(owner, allowLegacyUnknown)", printer, StringComparison.Ordinal);
        Assert.Contains("replacesLegacy", printer, StringComparison.Ordinal);
        Assert.DoesNotContain("Mã lý do cho tem đã in: DAMAGED", printer, StringComparison.Ordinal);
        string poLabels = Read("ComponentPoLabelPrint.source.cs");
        Assert.Contains("ComponentTemLabelPrinter.SelectPreviousLabelDisposition", poLabels, StringComparison.Ordinal);
        Assert.Contains("ComponentTemLabelPrinter.SelectPreviousLabelDisposition(owner, allowLegacyUnknown)", poLabels, StringComparison.Ordinal);
        Assert.Contains("LatestSuccessfulPrintIsLegacy", poLabels, StringComparison.Ordinal);
    }

    [Fact]
    public void ReceivingScansOneSupplierIssuedHuPerCartonAndDoesNotSplitOneQrIntoMultipleBoxes()
    {
        string form = Read("FormKiemKeHangVeScan.source.cs");
        Assert.Contains("Quét QR HU đã cấp khi phát hành PO", form, StringComparison.Ordinal);
        Assert.Contains("Mỗi QR HU là một thùng đã cấp cho nhà cung cấp", form, StringComparison.Ordinal);
        Assert.Contains("QR này đại diện một HU", form, StringComparison.Ordinal);
        Assert.Contains("quét lại đúng QR tem nguồn", form, StringComparison.Ordinal);
    }

    [Fact]
    public void DeliveryPlanTabSupportsMultipleAuditedWavesAndReceiptAllocation()
    {
        string migration = Read("326_MES_ComponentPoDeliverySchedules.sql");
        Assert.Contains("FVN_ComponentPoDeliverySchedule", migration, StringComparison.Ordinal);
        Assert.Contains("FVN_ComponentPoDeliveryScheduleReceiptAllocation", migration, StringComparison.Ordinal);
        Assert.Contains("FVN_ComponentPoDeliveryScheduleEvent", migration, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentPoDeliverySchedule_Save", migration, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentPoDeliverySchedule_Cancel", migration, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentReceipt_PostScheduled", migration, StringComparison.Ordinal);
        Assert.Contains("@DeliveryScheduleId", migration, StringComparison.Ordinal);
        Assert.Contains("không được đổi lịch khi quét lại", migration, StringComparison.Ordinal);
        Assert.Contains("po.SiteCode=@SiteCode", migration, StringComparison.Ordinal);
        Assert.Contains("l.SiteCode=@SiteCode", migration, StringComparison.Ordinal);

        string form = Read("FormComponentPurchaseOrderDetail.source.cs");
        Assert.Contains("BuildPlanPage()", form, StringComparison.Ordinal);
        Assert.Contains("THÊM ĐỢT GIAO", form, StringComparison.Ordinal);
        Assert.Contains("SỬA ĐỢT GIAO", form, StringComparison.Ordinal);
        Assert.Contains("HỦY ĐỢT GIAO", form, StringComparison.Ordinal);
        Assert.Contains("UnscheduledReceiptQty", form, StringComparison.Ordinal);
        Assert.Contains("NextDeliveryDate", form, StringComparison.Ordinal);
    }

    [Fact]
    public void ReceivingScanRequiresCorrectDeliveryWaveAndPostsItsIdWithTheHu()
    {
        string form = Read("FormKiemKeHangVeScan.source.cs");
        Assert.Contains("Chọn đúng đợt giao cho dòng PO của QR đang quét", form, StringComparison.Ordinal);
        Assert.Contains("Không chọn lịch khác mã hàng", form, StringComparison.Ordinal);
        Assert.Contains("DeliveryScheduleId = _pendingDeliveryScheduleId", form, StringComparison.Ordinal);
        Assert.Contains("PO chưa có lịch giao nhiều đợt", form, StringComparison.Ordinal);

        string repository = Read("ComponentReceivingRepository.source.cs");
        Assert.Contains("MES.usp_FVN_ComponentReceipt_PostScheduled", repository, StringComparison.Ordinal);
        Assert.Contains("@DeliveryScheduleId", repository, StringComparison.Ordinal);
    }

    [Fact]
    public void ComponentConsoleOpensDedicatedPoDetailOnButtonOrDoubleClick()
    {
        string form = Read("FormKhoLinhKien.source.cs");
        Assert.Contains("Mở hồ sơ PO (8 khu vực)", form, StringComparison.Ordinal);
        Assert.Contains("_poView.DoubleClick += (s, e) => OpenSelectedPoDetail", form, StringComparison.Ordinal);
        Assert.Contains("new FormComponentPurchaseOrderDetail(_po", form, StringComparison.Ordinal);
    }

    [Fact]
    public void StandalonePurchaseOrderScreenCanOpenSameEightAreaPoDetail()
    {
        string actions = Read("ComponentPoWorkflowActions.source.cs");
        Assert.Contains("Mở hồ sơ PO (8 khu vực)", actions, StringComparison.Ordinal);
        Assert.Contains("FormComponentPurchaseOrderDetail", actions, StringComparison.Ordinal);
    }
}
