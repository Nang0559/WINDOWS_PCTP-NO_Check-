using System;
using System.Data;
using System.IO;
using PCTP.Modules.MesPlanning;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class ProductionFlowStageSummaryTests
{
    private static DataTable Rows()
    {
        var table = new DataTable();
        table.Columns.Add("PlanStatus", typeof(string));
        table.Columns.Add("FlowStage", typeof(string));
        table.Columns.Add("DemandStatus", typeof(string));
        table.Columns.Add("OutstandingComponentQty", typeof(decimal));
        return table;
    }

    [Fact]
    public void NonFirmRowIsShownAndCountedInPlanRegardlessOfSqlStage()
    {
        var table = Rows();
        table.Rows.Add("VALIDATED", "COMPONENTS", DBNull.Value, 0m);

        var counts = ProductionFlowStageSummary.Count(table);

        Assert.Equal("PLAN", table.Rows[0]["FlowStage"]);
        Assert.Equal(1, counts.Plan);
        Assert.Equal(0, counts.Components);
    }

    [Fact]
    public void ComponentKpiCountsRowsWithoutDemandAndSeparatesReadiness()
    {
        var table = Rows();
        table.Rows.Add("FIRM", "COMPONENTS", DBNull.Value, 0m);
        table.Rows.Add("FIRM", "COMPONENTS", "OPEN", 4m);
        table.Rows.Add("FIRM", "COMPONENTS", "OPEN", 0m);

        var counts = ProductionFlowStageSummary.Count(table);

        Assert.Equal(3, counts.Components);
        Assert.Equal(1, counts.ComponentsWithoutDemand);
        Assert.Equal(1, counts.ComponentsShort);
        Assert.Equal(1, counts.ComponentsFull);
    }

    [Fact]
    public void FiveStageTotalsMatchRowsAfterNormalization()
    {
        var table = Rows();
        table.Rows.Add("IMPORTED", "COMPONENTS", DBNull.Value, 0m);
        table.Rows.Add("FIRM", "COMPONENTS", "OPEN", 1m);
        table.Rows.Add("FIRM", "ORDER", "READY", 0m);
        table.Rows.Add("FIRM", "PRODUCTION", "ISSUED", 0m);
        table.Rows.Add("FIRM", "DONE", "CLOSED", 0m);

        var counts = ProductionFlowStageSummary.Count(table);

        Assert.Equal(1, counts.Plan);
        Assert.Equal(1, counts.Components);
        Assert.Equal(1, counts.Order);
        Assert.Equal(1, counts.Production);
        Assert.Equal(1, counts.Done);
    }

    [Fact]
    public void ControlTowerProvidesPreFirmRouteAndKeepsTaskGridLocalized()
    {
        string source = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FormMesProductionControlTower.source.cs"));

        Assert.Contains("FvnGridLocalizer.Attach(new GridView())", source);
        Assert.Contains("ĐIỀU HÀNH DÒNG", source);
        Assert.Contains("CHỌN DÒNG FIRM", source);
        Assert.Contains("mở KẾ HOẠCH để kiểm tra/xác nhận FIRM", source);
        Assert.Contains("ProductionFlowStageSummary.Normalize(table)", source);
    }
}
