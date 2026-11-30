using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source-contract guards cho migration 095 (LOT đã giao ↔ MES.FVN_MaterialLot) và việc lưu phiếu giao gọi bộ tra LOT.</summary>
public sealed class DeliveryLotMaterialLotLinkContractTests
{
    private static string Read(string relative) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, relative));
    private static string Sql() => Read("095_PCTP_DeliveryLotMaterialLotLink.sql");

    [Fact]
    public void Migration_requires_094_registers_itself_and_deletes_nothing_from_existing_tables()
    {
        var sql = Sql();
        Assert.Contains("MigrationVersion = '094'", sql);
        Assert.Contains("VALUES ('095'", sql);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DROP TABLE dbo.FVN_LUUPHIEUGIAOHANG ", sql, StringComparison.OrdinalIgnoreCase);
        // the only DELETE is on the derived detail table
        foreach (var line in sql.Split('\n'))
            if (line.TrimStart().StartsWith("DELETE", StringComparison.OrdinalIgnoreCase) && !line.TrimStart().StartsWith("DELETE d FROM dbo.FVN_LUUPHIEUGIAOHANG_Lot", StringComparison.OrdinalIgnoreCase))
                Assert.Fail("Unexpected DELETE: " + line.Trim());
    }

    [Fact]
    public void A_merged_delivery_row_gets_one_detail_row_per_lot_keyed_to_the_mes_lot_master()
    {
        var sql = Sql();
        Assert.Contains("CREATE TABLE dbo.FVN_LUUPHIEUGIAOHANG_Lot", sql);
        Assert.Contains("FOREIGN KEY (SiteCode, PartNo, MaterialLotId)", sql);
        Assert.Contains("REFERENCES MES.FVN_MaterialLot (SiteCode, PartNo, MaterialLotId)", sql);
        Assert.Contains("UNIQUE (SiteCode, DeliveryRowId, LotSeq)", sql);
        Assert.Contains("ON DELETE CASCADE", sql);
    }

    [Fact]
    public void Resolver_never_guesses_and_matches_the_application_lot_parser()
    {
        var sql = Sql();
        foreach (var status in new[] { "'RESOLVED'", "'AMBIGUOUS'", "'NOT_FOUND'", "'NO_PART'", "'BAD_TOKEN'" })
            Assert.Contains(status, sql);
        // MaterialLotId only with a unique match; header only for a row with exactly one RESOLVED lot
        Assert.Contains("WHEN ex.Cnt = 1 OR px.Cnt = 1 THEN 'RESOLVED'", sql);
        Assert.Contains("WHEN px.Cnt > 1 THEN 'AMBIGUOUS'", sql);
        Assert.Contains("HAVING COUNT(*) = 1 AND MAX(CASE WHEN Status = 'RESOLVED' THEN 1 ELSE 0 END) = 1", sql);
        // same separators and 20 / 13 character keys as LotCodeHelper.ParseCompositeLotTolerant
        Assert.Contains("N';', N','", sql);
        Assert.Contains("CHARINDEX(N'-', REVERSE(tk.Token))", sql);
        Assert.Contains("WHEN LEN(t.LotNo) >= 20 THEN 20 ELSE 13 END", sql);
        Assert.Contains("p.PartNo = LTRIM(RTRIM(u.MAHANG))", sql);
    }

    [Fact]
    public void Saving_a_delivery_line_links_its_lots_without_blocking_the_save()
    {
        var cs = Read("src/GIAOHANGYMN.cs");
        Assert.Contains("MES.usp_FVN_DeliveryLot_Resolve", cs);
        Assert.Contains("ResolveDeliveredLots(STT);", cs);
        Assert.Contains("ShowLotLinkWarnings();", cs);
        // the resolver call sits after the INSERT succeeded
        Assert.True(cs.IndexOf("INSERT INTO dbo.FVN_LUUPHIEUGIAOHANG", StringComparison.Ordinal)
                    < cs.IndexOf("ResolveDeliveredLots(STT);", StringComparison.Ordinal));
    }
}
