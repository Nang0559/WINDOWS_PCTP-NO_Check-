using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class SharedLabelPrintIdentityContractTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void MigrationExtendsOneJournalWithoutChangingAnyExistingQrIdentity()
    {
        string sql = Read("296_MES_SharedLabelPrintIdentity.sql");
        Assert.Contains("MES.FVN_HandlingUnitLabelPrint", sql, StringComparison.Ordinal);
        Assert.Contains("LabelSubjectType", sql, StringComparison.Ordinal);
        Assert.Contains("COMPONENT_PALLET", sql, StringComparison.Ordinal);
        Assert.Contains("PRODUCTION_ORDER_LABEL", sql, StringComparison.Ordinal);
        Assert.Contains("FG_OUTPUT_PALLET", sql, StringComparison.Ordinal);
        Assert.Contains("PrintQrPayload", sql, StringComparison.Ordinal);
        Assert.Contains("PrintQrPayloadHash", sql, StringComparison.Ordinal);
        Assert.Contains("UX_FVN_FgLotCombine_PrintQrPayloadHash", sql, StringComparison.Ordinal);
        Assert.Contains("LEGACY_REPRINT_FROM", sql, StringComparison.Ordinal);
        Assert.Contains("LegacySourceType<>'LEGACY_REPRINT_FROM'", sql, StringComparison.Ordinal);
        Assert.Contains("59657", sql, StringComparison.Ordinal);
        Assert.Contains("59658", sql, StringComparison.Ordinal);
        Assert.Contains("FG_OUTPUT_CARTON_STATUS", sql, StringComparison.Ordinal);
        Assert.Contains("FG_OUTPUT_PALLET_STATUS", sql, StringComparison.Ordinal);
        Assert.Contains("COMPONENT_LOT_COMBINE_ISSUED", sql, StringComparison.Ordinal);
        Assert.Contains("FG_LOT_COMBINE_LEGACY", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_LabelPrint_RegisterLegacyComponentCombine", sql, StringComparison.Ordinal);
        Assert.Contains("COMPONENT_LOT_COMBINE", sql, StringComparison.Ordinal);
        Assert.Contains("FG_LOT_COMBINE", sql, StringComparison.Ordinal);
        Assert.Contains("h.QrPayload=i.QrPayloadSnapshot", sql, StringComparison.Ordinal);
        Assert.Contains("sp_getapplock", sql, StringComparison.Ordinal);
        Assert.Contains("59629", sql, StringComparison.Ordinal);
        Assert.Contains("59628", sql, StringComparison.Ordinal);
        Assert.Contains("PrintStatus IN('PRINTED','FAILED')", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE FROM MES.FVN_ComponentLotLabelHistory", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE FROM MES.FVN_ComponentPalletLabelHistory", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE FROM MES.FVN_ProductionOrderLabelHistory", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void MigrationPreservesLegacyPrintEvidenceAndTagsUnknownTemplateVersions()
    {
        string sql = Read("296_MES_SharedLabelPrintIdentity.sql");
        Assert.Contains("COMPONENT_LOT_HISTORY", sql, StringComparison.Ordinal);
        Assert.Contains("COMPONENT_PALLET_HISTORY", sql, StringComparison.Ordinal);
        Assert.Contains("PRODUCTION_ORDER_LABEL_HISTORY", sql, StringComparison.Ordinal);
        Assert.Contains("LEGACY-UNKNOWN", sql, StringComparison.Ordinal);
        Assert.Contains("LegacySourceType", sql, StringComparison.Ordinal);
        Assert.Contains("LegacySourceId", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_LabelPrint_HistoryByQr", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void SharedClientSupportsHuAndNonHuSubjectRequestsAndHistory()
    {
        string service = Read("HandlingUnitLabelService.source.cs");
        Assert.Contains("RequestLabelPrint(", service, StringComparison.Ordinal);
        Assert.Contains("RequestLabelPrintForSubject(", service, StringComparison.Ordinal);
        Assert.Contains("LabelPrintHistoryForSubject(", service, StringComparison.Ordinal);
        Assert.Contains("LabelPrintHistoryByQr(", service, StringComparison.Ordinal);
        Assert.Contains("NeedsReprint", service, StringComparison.Ordinal);
        Assert.Contains("RegisterLegacyPrintedComponentCombine", service, StringComparison.Ordinal);
        Assert.Contains("CompleteLabelPrint(", service, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_LabelPrint_Request", service, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_LabelPrint_History", service, StringComparison.Ordinal);
    }

    [Fact]
    public void ComponentPalletAndProductionOrderPrintsUseTheSameJournal()
    {
        string component = Read("ComponentPoLabelPrint.source.cs");
        Assert.Contains("HandlingUnitLabelService.RequestLabelPrint(", component, StringComparison.Ordinal);
        Assert.Contains("FvnLabelCatalog.CartonCode", component, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitLabelService.CompleteLabelPrint(", component, StringComparison.Ordinal);
        Assert.DoesNotContain("service.LogPrinted(id, reprint", component, StringComparison.Ordinal);

        string production = Read("ProductionOrderLabelPrint.source.cs");
        Assert.Contains("RequestLabelPrintForSubject", production, StringComparison.Ordinal);
        Assert.Contains("PRODUCTION_ORDER_LABEL", production, StringComparison.Ordinal);
        Assert.Contains("CompleteLabelPrint", production, StringComparison.Ordinal);
        Assert.DoesNotContain("service.LogPrinted(id, reprint", production, StringComparison.Ordinal);
    }

    [Fact]
    public void ReprintRequiresAReplacementWhenAConfirmedPriorPrintExists()
    {
        string sql = Read("296_MES_SharedLabelPrintIdentity.sql");
        Assert.Contains("@ReplacesLabelPrintId IS NULL", sql, StringComparison.Ordinal);
        Assert.Contains("PrintStatus='PRINTED'", sql, StringComparison.Ordinal);
        Assert.Contains("LEGACY_UNKNOWN", sql, StringComparison.Ordinal);
        Assert.Contains("LegacySourceType", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void ComponentCombineAndHuCartonPrintsUseTheSameJournal()
    {
        string printer = Read("ComponentTemLabelPrinter.source.cs");
        Assert.Contains("[Obsolete", printer, StringComparison.Ordinal);
        Assert.Contains("PrintCombines", printer, StringComparison.Ordinal);
        Assert.Contains("NotSupportedException", printer, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitLabelService.RequestLabelPrint(", printer, StringComparison.Ordinal);
        Assert.Contains("RequestLabelPrint(", printer, StringComparison.Ordinal);
        Assert.Contains("CompleteLabelPrint", printer, StringComparison.Ordinal);
        Assert.DoesNotContain("RegisterLegacyPrintedComponentCombine", printer, StringComparison.Ordinal);
        Assert.Contains("forceReprint", printer, StringComparison.Ordinal);
    }

    [Fact]
    public void SharedHistoryCanBeOpenedFromTheFgHuPackingScreen()
    {
        string form = Read("FormHandlingUnitPacking.source.cs");
        Assert.Contains("FormHandlingUnitLabelHistory", form, StringComparison.Ordinal);
        Assert.Contains("ShowLabelHistory", form, StringComparison.Ordinal);
    }

    [Fact]
    public void HistoryScreenSearchesAcrossIdentityTypesByTheOriginalQr()
    {
        string form = Read("FormHandlingUnitLabelHistory.source.cs");
        Assert.Contains("LabelPrintHistoryByQr", form, StringComparison.Ordinal);
        Assert.Contains("LabelSubjectType", form, StringComparison.Ordinal);
        Assert.Contains("LabelSubjectId", form, StringComparison.Ordinal);
        Assert.DoesNotContain("RequestLabelPrint", form, StringComparison.Ordinal);
    }

    [Fact]
    public void FgLotCombineUsesItsExistingPrintedQrAsAnImmutableAlias()
    {
        string presenter = Read("PhieuPresenter.labels.source.cs");
        string merge = Read("FgDeliveryHuMergeService.source.cs");
        Assert.Contains("FgDeliveryHuMergeService.ExecuteLine", presenter, StringComparison.Ordinal);
        Assert.DoesNotContain("SetLotCombinePrintQr", presenter, StringComparison.Ordinal);
        Assert.DoesNotContain("FG_LOT_COMBINE", presenter, StringComparison.Ordinal);

        int draft = merge.IndexOf("HandlingUnitOperationService.DraftMerge(", StringComparison.Ordinal);
        int labelData = merge.IndexOf("HuLabelData.ForCartons(site, merge.OutputQrs)", draft, StringComparison.Ordinal);
        int print = merge.IndexOf("HuOperationPrintFlow.PrintAndPost(site, merge, template, labelData", labelData, StringComparison.Ordinal);
        int record = merge.IndexOf("MES.usp_FVN_Delivery_RecordHuMerge", print, StringComparison.Ordinal);
        Assert.True(draft >= 0 && labelData > draft && print > labelData && record > print);
    }

    [Fact]
    public void FgOutputCartonUsesTheSharedEditableReportCatalogAndAuditedLayoutVersion()
    {
        string catalog = Read("FvnLabelCatalog.source.cs");
        Assert.Contains("FVN_CARTON", catalog, StringComparison.Ordinal);
        Assert.Contains("FVN_PALLET", catalog, StringComparison.Ordinal);
        Assert.Contains("new FvnLabelReport()", catalog, StringComparison.Ordinal);

        string form = Read("FormProductionOutputDistribution.labels.source.cs");
        Assert.Contains("LabelReportService.CreateReport(FvnLabelCatalog.CartonCode, labels)", form, StringComparison.Ordinal);
        Assert.Contains("LabelLayoutStore.GetVersion(FvnLabelCatalog.CartonCode)", form, StringComparison.Ordinal);
        Assert.Contains("RequestLabelPrint(", form, StringComparison.Ordinal);
        Assert.Contains("CompleteLabelPrint", form, StringComparison.Ordinal);
        Assert.Contains("LabelReportService.CreateReport(FvnLabelCatalog.Carton, table)", Read("FormHandlingUnitPacking.source.cs"), StringComparison.Ordinal);
        Assert.Contains("PreviewAndAuditPalletVouchers", form, StringComparison.Ordinal);
        Assert.Contains("FG_OUTPUT_PALLET", form, StringComparison.Ordinal);
    }
}
