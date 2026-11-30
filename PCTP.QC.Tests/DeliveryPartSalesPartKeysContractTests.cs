using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source-contract guards cho migration 100: MAHANG là mã khách; PartNo (mã nhà máy) tra qua Cross Reference -> Sales Part.</summary>
public sealed class DeliveryPartSalesPartKeysContractTests
{
    private static string Sql() => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "100_PCTP_DeliveryPartSalesPartKeys.sql"));

    [Fact]
    public void Migration_requires_095_and_097_and_registers_itself()
    {
        var sql = Sql();
        Assert.Contains("MigrationVersion = '095'", sql);
        Assert.Contains("MigrationVersion = '097'", sql);
        Assert.Contains("VALUES ('100'", sql);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Delivery_table_is_keyed_to_sales_part_and_cross_reference_and_keeps_the_existing_keys()
    {
        var sql = Sql();
        Assert.Contains("FK_FVN_LUU_SalesPart", sql);
        Assert.Contains("FOREIGN KEY (SiteCode, CatalogNo) REFERENCES IFS.FVN_SalesPart (SiteCode, CatalogNo)", sql);
        // Msg 1753: FK columns must have the same length as IFS CUSTOMER_NO (nvarchar(30)).
        Assert.Contains("ALTER COLUMN CustomerCode nvarchar(30) NULL", sql);
        Assert.Contains("FK_FVN_LUU_CrossRef", sql);
        Assert.Contains("FOREIGN KEY (SiteCode, CustomerCode, CatalogNo) REFERENCES IFS.FVN_SalesPartCrossReference (SiteCode, CustomerNo, CatalogNo)", sql);
        // PartNo = SalesPart.InventoryPartNo is reported by a view, not enforced (IFS may change it; delivered history must not block the sync).
        Assert.DoesNotContain("DROP CONSTRAINT FK_FVN_LUU_IFSPart", sql);
        Assert.DoesNotContain("DROP CONSTRAINT FK_FVN_LUU_MESLot", sql);
        Assert.Contains("PART_DIFFERS_FROM_SALES_PART", sql);
    }

    [Fact]
    public void Resolver_goes_customer_part_to_cross_reference_to_sales_part_and_never_picks_top_one()
    {
        var sql = Sql();
        Assert.Contains("JOIN IFS.FVN_SalesPartCrossReference AS x", sql);
        Assert.Contains("JOIN IFS.FVN_SalesPart AS sp", sql);
        Assert.Contains("COUNT(DISTINCT InventoryPartNo) AS Parts", sql);
        Assert.Contains("CASE WHEN a.Parts = 1 THEN a.PartNo END", sql);
        Assert.DoesNotContain("SELECT TOP (1)", sql, StringComparison.OrdinalIgnoreCase);
        // old behaviour (MAHANG joined straight to Inventory Part) only as a marked fallback when IFS has no Cross Reference
        Assert.Contains("DIRECT_INVENTORY", sql);
        Assert.Contains("AND NOT EXISTS (SELECT 1 FROM IFS.FVN_SalesPartCrossReference AS x", sql);
    }

    [Fact]
    public void Changed_PartNo_clears_MaterialLotId_in_the_same_statement_so_FK_FVN_LUU_MESLot_cannot_fail()
    {
        Assert.Contains("MaterialLotId  = CASE WHEN r.PartNo IS NOT NULL AND ISNULL(u.PartNo, N'') <> r.PartNo THEN NULL ELSE u.MaterialLotId END", Sql());
    }
}
