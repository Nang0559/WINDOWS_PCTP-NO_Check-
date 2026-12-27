using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class HandlingUnitMultiLotCoreContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n");

    [Fact]
    public void MultiLotIsGatedAndDefaultsToBlock()
    {
        string sql = Read("308_MES_HandlingUnitMultiLotCore.sql");
        Assert.Contains("VALUES('MULTILOT_HU_MODE','BLOCK'", sql, StringComparison.Ordinal);
        // Trigger vẫn từ chối >1 dòng nội dung trừ khi cờ = ALLOW; vẫn một PartNo / HU và RETIRED bị khóa.
        Assert.Contains("<>''ALLOW''", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 59714", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 59713", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 59712", sql, StringComparison.Ordinal);
        Assert.DoesNotContain("CREATE OR ALTER", TestSourceText.SqlCode(sql), StringComparison.Ordinal);
    }

    [Fact]
    public void UniquenessMovesFromHuToHuPlusLotWithoutTouchingForeignKeys()
    {
        string sql = Read("308_MES_HandlingUnitMultiLotCore.sql");
        Assert.Contains("DROP CONSTRAINT UQ_FVN_HandlingUnitContent_OneLot", sql, StringComparison.Ordinal);
        Assert.Contains("UQ_FVN_HandlingUnitContent_HuLot UNIQUE(HandlingUnitId,MaterialLotId)", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 60805", sql, StringComparison.Ordinal); // FK tham chiếu UQ cũ => dừng, không gỡ bừa
    }

    [Fact]
    public void AddLineReadsTheRequestedLotRowInsteadOfTheLastScalarRow()
    {
        string sql = Read("308_MES_HandlingUnitMultiLotCore.sql");
        Assert.Contains("ON c.HandlingUnitId=h.HandlingUnitId AND c.MaterialLotId=@MaterialLotId", sql, StringComparison.Ordinal);
        Assert.Contains("IF @HuLot IS NULL THROW 60028", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void ModeCanOnlyBeAllowedAfterPhase1ActiveAndEveryReaderIsReady()
    {
        string sql = Read("308_MES_HandlingUnitMultiLotCore.sql");
        Assert.Contains("PhaseStatus='ACTIVE'", sql, StringComparison.Ordinal);
        Assert.Contains("Status IN('GUARDED','REVIEW')", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 60842", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 60843", sql, StringComparison.Ordinal);
        // Sáu thủ tục bị 307 chặn phải nằm trong sổ ở trạng thái GUARDED cho tới khi được nâng cấp thật.
        foreach (string proc in new[] { "usp_FVN_ComponentIssue_PostHandlingUnit", "usp_FVN_ProductionMaterial_ConsumeHandlingUnit",
            "usp_FVN_HandlingUnit_WipOpeningBalance", "usp_FVN_ComponentNgReturn_ReceiveWip",
            "usp_FVN_ComponentReplacement_IssueHandlingUnit", "usp_FVN_WhVoucher_PostCarton" })
            Assert.Matches(new Regex(@"MES\." + proc + @"'\s*,\s*'A'\s*,\s*'GUARDED'"), sql);
    }

    [Fact]
    public void OutputLotMustBelongToTheSourcesSoTheDocumentCanBalancePerLot()
    {
        string sql = Read("308_MES_HandlingUnitMultiLotCore.sql");
        Assert.Contains("THROW 60822", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 60811", sql, StringComparison.Ordinal);   // cần ALLOW
        Assert.Contains("THROW 60819", sql, StringComparison.Ordinal);   // chỉ HU CREATED
    }

    [Fact]
    public void ServiceHasNoMultiLotFlagAndIssuesOneV3LabelWithEveryLot()
    {
        string cs = Read("HandlingUnitOperationService.source.cs");
        Assert.DoesNotContain("IsMultiLotEnabled", cs, StringComparison.Ordinal);
        Assert.DoesNotContain("IsComponentMultiLotEnabled", cs, StringComparison.Ordinal);
        Assert.DoesNotContain("FVN_QrPrefix", cs, StringComparison.Ordinal);
        Assert.Contains("DraftSplitByLot", cs, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_HandlingUnitOperation_AddOutputLot", cs, StringComparison.Ordinal);
        // Một QR v3 chứa đủ mọi LOT được phát hành TRƯỚC khi tạo HU; không dựng QR trong SQL.
        Assert.Contains("FvnLabelIssuer.Issue(", cs, StringComparison.Ordinal);
        Assert.Contains("\"@LabelId\"", cs, StringComparison.Ordinal);
        Assert.Contains("IssueLabel(ctx, operationId, lineNo, list)", cs, StringComparison.Ordinal);
        Assert.Contains("src.IsMultiLot", cs, StringComparison.Ordinal);
    }
}
