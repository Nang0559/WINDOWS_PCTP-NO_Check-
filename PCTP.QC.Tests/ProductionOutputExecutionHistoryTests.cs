using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ProductionOutputExecutionHistoryTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void RepositoryListsEveryFinalOutputExecutionAndHandoverState()
    {
        string repository = Read("ProductionExecutionRepository.lot-purpose.source.cs");
        Assert.Contains("ListFinalOutputExecutions(long productionLotId)", repository, StringComparison.Ordinal);
        Assert.Contains("d.HandedOverAtUtc,d.HandedOverBy", repository, StringComparison.Ordinal);
        Assert.Contains("e.GoodQty>0", repository, StringComparison.Ordinal);
        Assert.Contains("ORDER BY e.OperationExecutionId DESC", repository, StringComparison.Ordinal);
        int start = repository.IndexOf("ListFinalOutputExecutions(long productionLotId)", StringComparison.Ordinal);
        int end = repository.IndexOf("GetOutputCustomerCandidates", start, StringComparison.Ordinal);
        string method = repository.Substring(start, end - start);
        Assert.DoesNotContain("TOP (1)", method, StringComparison.Ordinal);
    }

    [Fact]
    public void ServiceScopesOutputHistoryToProductionLotSite()
    {
        string service = Read("ProductionExecutionService.source.cs");
        Assert.Contains("ListFinalOutputExecutions(long productionLotId)", service, StringComparison.Ordinal);
        Assert.Contains("DemandProductionScope(\"VIEW\", _repository.GetLotSiteCode(productionLotId), null)", service, StringComparison.Ordinal);
        Assert.Contains("_repository.ListFinalOutputExecutions(productionLotId)", service, StringComparison.Ordinal);
    }

    [Fact]
    public void ProductionOrderCanReopenAnyPriorOutputHandover()
    {
        string form = Read("FormDieuHanhSanXuat.source.cs");
        Assert.Contains("_service.ListFinalOutputExecutions(productionLotId)", form, StringComparison.Ordinal);
        Assert.Contains("new FormProductionOutputExecutionPicker(executions)", form, StringComparison.Ordinal);
        Assert.Contains("ShowDistribution(executionId, productionLotId, goodQty)", form, StringComparison.Ordinal);

        string picker = Read("FormProductionOutputExecutionPicker.source.cs");
        Assert.Contains("HandedOverAtUtc", picker, StringComparison.Ordinal);
        Assert.Contains("HandedOverBy", picker, StringComparison.Ordinal);
        Assert.Contains("Mở lần đã chọn", picker, StringComparison.Ordinal);
    }
}
