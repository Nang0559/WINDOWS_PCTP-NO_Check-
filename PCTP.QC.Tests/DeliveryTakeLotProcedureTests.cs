using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class DeliveryTakeLotProcedureTests
{
    private static string Read(string name)
        => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration112_takelot_is_site_scoped_and_part_code_gated()
    {
        string sql = Read("112_MES_DeliveryTmpLineAndTakeLot.source.sql");
        Assert.Contains("MigrationVersion='110'", sql);
        Assert.Contains("MES.fn_FVN_DeliveryPartCheck", sql);
        Assert.Contains("CheckStatus='MATCH'", sql);
        Assert.Contains("SiteCode=@site", sql);
        Assert.Contains("PartNoFcc IS NULL", sql);
        Assert.Contains("PartNo=@chosenPart", sql);
        Assert.Contains("UPDLOCK,HOLDLOCK", sql);
        Assert.Contains("@matchedParts>1", sql);
    }

    [Fact]
    public void Migration112_takelot_has_no_legacy_or_dynamic_table_names_from_callers()
    {
        string sql = Read("112_MES_DeliveryTmpLineAndTakeLot.source.sql");
        Assert.DoesNotContain("@DOCQRTABLE", sql);
        Assert.DoesNotContain("@TMPTABLE", sql);
        Assert.DoesNotContain("tbl_QR_ComparePart", sql);
        Assert.DoesNotContain("TOP 1", sql);
        Assert.DoesNotContain("UPDATE dbo.FVN_STOCKTP", sql);
        Assert.DoesNotContain("FVN_SlotLot SET", sql);
    }
}
