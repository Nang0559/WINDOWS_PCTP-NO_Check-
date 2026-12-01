using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source-contract guards cho migration 126: Kho PCTP luôn gắn Site + Kho IFS (+ Location), tạo trong một transaction.</summary>
    public sealed class WarehouseCreateLinkedContractTests
    {
        private static string Migration()
        {
            string path = Path.Combine(AppContext.BaseDirectory, "126_MES_WarehouseCreateLinkedToSiteAndIfs.sql");
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Create_requires_active_site_and_ifs_warehouse_and_rejects_duplicates()
        {
            string sql = Migration();
            Assert.Contains("MigrationVersion = '096'", sql);
            Assert.Contains("dbo.FVN_PCTPSite", sql);
            Assert.Contains("MES.FVN_IfsWarehouse", sql);
            Assert.Contains("THROW 57903", sql); // Kho IFS bắt buộc
            Assert.Contains("THROW 57907", sql); // Kho IFS đã map Kho PCTP khác
            Assert.Contains("THROW 57908", sql); // trùng tên trong Site
            Assert.Contains("THROW 57911", sql); // Location đã Kho khác dùng
            Assert.Contains("VALUES ('126'", sql);
        }

        [Fact]
        public void Create_is_atomic_and_non_destructive()
        {
            string sql = Migration();
            Assert.Contains("BEGIN TRANSACTION", sql);
            Assert.Contains("IfsWarehouseCode, IfsLocationNo", sql);
            Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("DROP TABLE", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("DELETE dbo.", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Rack_screen_picks_declared_warehouse_and_no_longer_creates_one()
        {
            string root = Path.Combine(AppContext.BaseDirectory, "..", "..", "..", "..", "PCTP", "Modules");
            string service = Path.Combine(root, "KhoCore", "Services", "WarehouseService.cs");
            if (!File.Exists(service)) return; // source tree not available in this run
            string text = File.ReadAllText(service);
            Assert.DoesNotContain("RegisterWarehouseAndRack", text);
            Assert.DoesNotContain("_repository.Insert(", text);
            Assert.Contains("RegisterRack(", text);
        }
    }
}
