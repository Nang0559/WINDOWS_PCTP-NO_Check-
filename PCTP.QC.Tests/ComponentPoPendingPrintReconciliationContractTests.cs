using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentPoPendingPrintReconciliationContractTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void PoBatchReconcilesOnlyItsOwnPendingHuRequestWithAnExplicitPhysicalAttestation()
    {
        string source = Read("ComponentPoLabelPrint.source.cs");
        Assert.Contains("ReconcilePendingPoRequests(owner, labels, purchaseOrderId, poNo)", source, StringComparison.Ordinal);
        Assert.Contains("COMPONENT-PO-", source, StringComparison.Ordinal);
        Assert.Contains("LabelSubjectType", source, StringComparison.Ordinal);
        Assert.Contains("QrPayloadSnapshot", source, StringComparison.Ordinal);
        Assert.Contains("DialogResult.Yes", source, StringComparison.Ordinal);
        Assert.Contains("DialogResult.No", source, StringComparison.Ordinal);
        Assert.Contains("DialogResult.Cancel", source, StringComparison.Ordinal);
        Assert.Contains("CompleteLabelPrint(labelPrintId, \"PRINTED\"", source, StringComparison.Ordinal);
        Assert.Contains("CompleteLabelPrint(labelPrintId, \"FAILED\"", source, StringComparison.Ordinal);
        Assert.Contains("giữ nguyên REQUESTED", source, StringComparison.Ordinal);
        Assert.Contains("ResumeRequestIds", source, StringComparison.Ordinal);
        Assert.Contains("printIds.Add(resumedPrintId)", source, StringComparison.Ordinal);
        Assert.Contains("HasPreviousPrintAttempt", source, StringComparison.Ordinal);
        Assert.Contains("LatestSuccessfulPrintId(qr)", source, StringComparison.Ordinal);
    }

    [Fact]
    public void SharedSqlGuardStillBlocksUnresolvedRequestsAndCompletionIsOneWay()
    {
        string migration = Read("296_MES_SharedLabelPrintIdentity.sql");
        Assert.Contains("PrintStatus='REQUESTED'", migration, StringComparison.Ordinal);
        Assert.Contains("THROW 59628", migration, StringComparison.Ordinal);
        string workflow = Read("294_MES_HandlingUnitLabelPrintWorkflow.sql");
        Assert.Contains("@PrintStatus NOT IN('PRINTED','FAILED','CANCELLED')", workflow, StringComparison.Ordinal);
        Assert.Contains("IF @CurrentStatus<> 'REQUESTED'", workflow, StringComparison.Ordinal);
        Assert.Contains("UPDATE MES.FVN_HandlingUnitLabelPrint", workflow, StringComparison.Ordinal);
    }

    [Fact]
    public void PendingPrintDiagnosticIsReadOnlyAndScopedToPurchaseOrderAndHuIdentity()
    {
        string diagnostic = Read("ComponentPoLabelPrintPending_READONLY.sql");
        Assert.Contains("MES.FVN_ComponentPurchaseOrder", diagnostic, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_ComponentLot", diagnostic, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnit", diagnostic, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_LabelIdentity", diagnostic, StringComparison.Ordinal);
        Assert.Contains("MES.FVN_HandlingUnitLabelPrint", diagnostic, StringComparison.Ordinal);
        Assert.Contains("p.PrintStatus='REQUESTED'", diagnostic, StringComparison.Ordinal);
        Assert.DoesNotContain("UPDATE MES.", diagnostic, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("INSERT MES.", diagnostic, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE MES.", diagnostic, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("ALTER ", diagnostic, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("EXEC MES.", diagnostic, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Receipt414And423ContractsRemainUnchangedAndPrintedIsStillMandatory()
    {
        string migration414 = Read("414_MES_ReceiptAllocationKeepTemNo.sql");
        string migration423 = Read("423_MES_ReceiptRequirePrintedTem.sql");
        Assert.Contains("SourceTemNo", migration414, StringComparison.Ordinal);
        Assert.Contains("RemainderTemNo", migration414, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='414'", migration423, StringComparison.Ordinal);
        Assert.Contains("PrintStatus=''PRINTED''", migration423, StringComparison.Ordinal);
        Assert.Contains("423_BEGIN", migration423, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_ComponentLot_ReceiveHandlingUnit", migration423, StringComparison.Ordinal);
    }
}
