using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ProductionOutputHandoverBeforePackageTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void MigrationRequiresHandoverBeforePackageBuildAtDatabaseBoundary()
    {
        string sql = Read("319_MES_ProductionHandoverBeforePackageBuild.sql");
        Assert.Contains("HandedOverAtUtc", sql, StringComparison.Ordinal);
        Assert.Contains("HandedOverBy", sql, StringComparison.Ordinal);
        Assert.Contains("TR_FVN_OutputVoucher_RequireHandover", sql, StringComparison.Ordinal);
        Assert.Contains("61835", sql, StringComparison.Ordinal);
        Assert.Contains("Chưa xác nhận bàn giao thành phẩm cho kho", sql, StringComparison.Ordinal);
        Assert.Contains("61841", sql, StringComparison.Ordinal);
        Assert.Contains("Phải xác nhận bàn giao cho kho trước khi in tem", sql, StringComparison.Ordinal);
        Assert.Contains("UPDATE MES.FVN_ProductionOutputDistribution", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE FROM MES.FVN_ProductionOutput", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void HandoverIsRecordedBeforePackageBuildAndRetryRemainsIdempotent()
    {
        string form = Read("FormProductionOutputDistribution.source.cs");
        int handover = form.IndexOf("private void Handover()", StringComparison.Ordinal);
        int handoverEnd = form.IndexOf("private void CancelDistribution()", handover, StringComparison.Ordinal);
        Assert.True(handover >= 0 && handoverEnd > handover);
        string handoverBody = form.Substring(handover, handoverEnd - handover);
        Assert.Contains("SetPackageState", handoverBody, StringComparison.Ordinal);
        Assert.Contains("HasUnprintedPackages", handoverBody, StringComparison.Ordinal);
        Assert.Contains("BuildAndPreviewPackages", handoverBody, StringComparison.Ordinal);

        int save = form.IndexOf("private void SaveDistribution()", StringComparison.Ordinal);
        int saveEnd = form.IndexOf("private void LoadExistingDistribution()", save, StringComparison.Ordinal);
        Assert.True(save >= 0 && saveEnd > save);
        string saveBody = form.Substring(save, saveEnd - save);
        Assert.Contains("HandedOverCount", saveBody, StringComparison.Ordinal);
        Assert.Contains("Chưa tạo thùng/HU và chưa in tem", saveBody, StringComparison.Ordinal);
    }

    [Fact]
    public void ReadModelUsesDistributionHandoverNotExistenceOfAPrintedVoucher()
    {
        string repository = Read("ProductionOutputRepository.source.cs");
        Assert.Contains("d.HandedOverAtUtc", repository, StringComparison.Ordinal);
        Assert.Contains("HasUnprintedPackages", repository, StringComparison.Ordinal);
        Assert.Contains("v.PackageStatus<>'PRINTED'", repository, StringComparison.Ordinal);
    }

    [Fact]
    public void ProductionOrderActionExplainsTheCorrectHandoverThenPackingSequence()
    {
        string form = Read("FormDieuHanhSanXuat.source.cs");
        Assert.Contains("LỊCH SỬ / BÀN GIAO / TẠO THÙNG", form, StringComparison.Ordinal);
        Assert.Contains("chọn một lần để xem/phân chia, xác nhận bàn giao và tạo thùng HU", form, StringComparison.Ordinal);
    }
}
