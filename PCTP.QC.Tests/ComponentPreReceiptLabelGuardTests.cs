using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ComponentPreReceiptLabelGuardTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void MigrationRequiresReceiptWorkflowAndKeepsSqlServer2016Syntax()
    {
        string sql = Read("320_MES_ComponentLabelsOnlyAfterReceipt.sql");
        Assert.Contains("MigrationVersion='063'", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='295'", sql, StringComparison.Ordinal);
        Assert.Contains("MigrationVersion='303'", sql, StringComparison.Ordinal);
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_HandlingUnit_EnsureLabelIdentity", sql, StringComparison.Ordinal);
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_ComponentPO_PalletBuild", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE FROM", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void EnsureLabelIdentityCannotCreateAComponentHuDuringPrint()
    {
        string sql = Read("320_MES_ComponentLabelsOnlyAfterReceipt.sql");
        int start = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_HandlingUnit_EnsureLabelIdentity", StringComparison.Ordinal);
        int end = sql.IndexOf("\nGO", start, StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        string body = sql.Substring(start, end - start);
        Assert.Contains("61812", body, StringComparison.Ordinal);
        Assert.Contains("61815", body, StringComparison.Ordinal);
        Assert.Contains("@Lifecycle IS NULL OR @Lifecycle='AWAITING_RECEIPT'", body, StringComparison.Ordinal);
        Assert.DoesNotContain("INSERT MES.FVN_HandlingUnit", body, StringComparison.Ordinal);
        Assert.DoesNotContain("INSERT MES.FVN_HandlingUnitLifecycle", body, StringComparison.Ordinal);
    }

    [Fact]
    public void LegacyPalletBuilderFailsClosedInsteadOfGroupingPoIssuedLots()
    {
        string sql = Read("320_MES_ComponentLabelsOnlyAfterReceipt.sql");
        int start = sql.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentPO_PalletBuild", StringComparison.Ordinal);
        int end = sql.IndexOf("\nGO", start, StringComparison.Ordinal);
        Assert.True(start >= 0 && end > start);
        string body = sql.Substring(start, end - start);
        Assert.Contains("61822", body, StringComparison.Ordinal);
        Assert.DoesNotContain("INSERT MES.FVN_ComponentPallet", body, StringComparison.Ordinal);
        Assert.DoesNotContain("UPDATE MES.FVN_ComponentLot", body, StringComparison.Ordinal);
    }

    [Fact]
    public void ClientRoutesSupplierLabelsToPreIssuedHuAndKeepsLegacyPalletGuard()
    {
        string carton = Read("ComponentPoLabelPrint.source.cs");
        Assert.Contains("public static string PrintSupplierSet", carton, StringComparison.Ordinal);
        Assert.Contains("SupplierSetStep()", carton, StringComparison.Ordinal);
        Assert.Contains("ComponentPoLabelFlow.PrintSupplierSet(owner, id, poNo)", carton, StringComparison.Ordinal);
        Assert.Contains("HandlingUnitLabelService.EnsureLabelIdentityForPrint(qr)", carton, StringComparison.Ordinal);
        Assert.Contains("16 tem/trang", carton, StringComparison.Ordinal);

        string pallet = Read("320_MES_ComponentLabelsOnlyAfterReceipt.sql");
        int palletStart = pallet.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentPO_PalletBuild", StringComparison.Ordinal);
        int palletEnd = pallet.IndexOf("\nGO", palletStart, StringComparison.Ordinal);
        Assert.True(palletStart >= 0 && palletEnd > palletStart);
        pallet = pallet.Substring(palletStart, palletEnd - palletStart);
        Assert.Contains("61822", pallet, StringComparison.Ordinal);
        Assert.DoesNotContain("INSERT MES.FVN_ComponentPallet", pallet, StringComparison.Ordinal);
        Assert.Contains("Đã khóa tạo/in tem pallet từ PO trước khi nhận hàng", pallet, StringComparison.Ordinal);
    }

    [Fact]
    public void ReceivedHuStillHasDedicatedPrintAndReprintScreen()
    {
        string form = Read("FormComponentHuLabelReprint.source.cs");
        Assert.Contains("GetHandlingUnitLabels", form, StringComparison.Ordinal);
        Assert.Contains("ComponentTemLabelPrinter.PrintCartons", form, StringComparison.Ordinal);
        Assert.Contains("FormHandlingUnitLabelHistory", form, StringComparison.Ordinal);
    }
}
