using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class FgCombinePlanContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void ShortageDoesNotThrowAndPartialCartonsAreTakenFirst()
    {
        string sql = Read("291_MES_FgCombinePlanAndPartialPrint.sql");
        Assert.DoesNotContain("THROW 61953", sql, StringComparison.Ordinal);
        Assert.Contains("'SHORT'", sql, StringComparison.Ordinal);
        Assert.Contains("ResultStatus", sql, StringComparison.Ordinal);
        Assert.Contains("ORDER BY CASE WHEN b.IsPartial=1 THEN 0 ELSE 1 END", sql, StringComparison.Ordinal);
        Assert.Contains("MES.usp_FVN_Delivery_FgCombinePlan", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void PlanAndRecordShareOnePickProcedure()
    {
        string sql = Read("291_MES_FgCombinePlanAndPartialPrint.sql");
        Assert.True(sql.Split(new[] { "EXEC MES.usp_FVN_FgCombine_Pick" }, StringSplitOptions.None).Length - 1 >= 2,
            "Kế hoạch và ghi nhận phải gọi cùng một thủ tục chọn thùng.");
        Assert.Contains("EXEC MES.usp_FVN_FgHU_SplitMulti", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("InventoryTransaction", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void PresenterMergesThroughHuOperationsAfterPrechecks()
    {
        string presenter = Read("PhieuPresenter.session-view.source.cs");
        int plan = presenter.IndexOf("FgDeliveryHuMergeService.LoadPicks(", StringComparison.Ordinal);
        int check = presenter.IndexOf("FgDeliveryHuPlanner.Problem(", StringComparison.Ordinal);
        int confirm = presenter.IndexOf("_v.Confirm(\"Ghép bằng chứng từ HU chung", StringComparison.Ordinal);
        int execute = presenter.IndexOf("FgDeliveryHuMergeService.ExecuteLine(", StringComparison.Ordinal);
        Assert.True(plan > 0 && check > plan && confirm > check && execute > confirm,
            "Thứ tự: lập kế hoạch → kiểm điều kiện → xác nhận → ghi chứng từ HU.");
        Assert.DoesNotContain("FgCartonService.RecordLotCombine(", presenter, StringComparison.Ordinal);
        Assert.DoesNotContain("CreateReport(\"GHEPLOT\"", presenter, StringComparison.Ordinal);
    }

    [Fact]
    public void RollbackRestoresTheMigration290Procedure()
    {
        string rollback = Read("291_ROLLBACK.sql");
        Assert.Contains("ALTER PROCEDURE MES.usp_FVN_Delivery_RecordFgLotCombine", rollback, StringComparison.Ordinal);
        Assert.Contains("THROW 61953", rollback, StringComparison.Ordinal);
    }
}
