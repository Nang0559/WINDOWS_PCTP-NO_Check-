using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Source-contract guards cho migration 089 (đồng bộ IFS CUSTOMER_INFO + map khách hàng) và việc màn Kho TP dùng danh sách đó.
    /// Đọc text nguồn vì SQL/Oracle/WinForms không chạy trong project test này.
    /// </summary>
    public sealed class IfsCustomerSyncContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void StageConstraint_AddsCustomer_AndKeepsEveryExistingEntity()
        {
            string sql = Read("089_IfsCustomer.source.sql");
            var ck = Regex.Match(sql, @"CK_IFS_Stage_Entity CHECK\s*\((?<body>.*?)\);", RegexOptions.Singleline);
            Assert.True(ck.Success);
            foreach (string e in new[] { "PART_CATALOG", "INVENTORY_PART", "BOM_HEADER", "BOM_ALTERNATIVE", "BOM_COMPONENT", "WAREHOUSE",
                "SUPPLIER", "PRODUCTION_LINE", "SITE", "WORK_CENTER", "INVENTORY_LOCATION", "CUSTOMER" })
                Assert.Contains("'" + e + "'", ck.Groups["body"].Value);
        }

        [Fact]
        public void Migration_DoesNotModifyTheSharedApplyProcedure_AndNeverWritesTheMapFromSync()
        {
            string sql = Read("089_IfsCustomer.source.sql");
            Assert.DoesNotContain("ALTER PROCEDURE IFS.usp_ApplySyncBatch", sql);
            Assert.DoesNotContain("OBJECT_DEFINITION", sql);
            int start = sql.IndexOf("CREATE PROCEDURE IFS.usp_ApplyCustomerBatch", StringComparison.Ordinal);
            int end = sql.IndexOf("END;');", start, StringComparison.Ordinal);
            Assert.True(start >= 0 && end > start);
            string apply = sql.Substring(start, end - start);
            Assert.Contains("MERGE IFS.FVN_Customer", apply);
            Assert.DoesNotContain("MES.FVN_CustomerMap", apply);   // đồng bộ chỉ cập nhật bản sao IFS, không tự tạo/đổi map
        }

        [Fact]
        public void Migration_SeedsTheThreeCustomersAlreadyInCustomerTableConfig()
        {
            string sql = Read("089_IfsCustomer.source.sql");
            foreach (string no in new[] { "100001", "100002", "100003" })
                Assert.Contains("N'" + no + "', N'" + no + "'", sql);
        }

        [Fact]
        public void SyncService_ReadsCustomerInfoOnce_AndAppliesWithItsOwnProcedure()
        {
            string svc = Read("IfsSyncService.source.cs");
            Assert.Contains("SELECT * FROM IFSAPP.CUSTOMER_INFO ORDER BY CUSTOMER_ID", svc);
            Assert.Contains("IFS.usp_ApplyCustomerBatch", svc);
            Assert.Contains("CustomerRows=@CustomerRows", svc);
            Assert.Contains("ReadString(reader, \"CUSTOMER_ID\")", svc);
            Assert.Contains("entityName != \"CUSTOMER\"", svc);   // CUSTOMER không thuộc một Site (không có CONTRACT)
        }

        [Fact]
        public void SyncForm_OffersCustomer_WithEnoughCheckBoxes()
        {
            string form = Read("FormIfsSync.source.cs");
            Assert.Contains("\"INVENTORY_LOCATION\", \"INVENTORY_PART_DEF_LOC\", \"CUSTOMER\"", form);
            Assert.Contains("new CheckBox[16]", form);
        }

        [Fact]
        public void FgConsole_FiltersByIfsCustomerList_WithoutOwnSqlAndWithoutOverlappingLayout()
        {
            string form = Read("FormMesFgFlowConsole.source.cs");
            Assert.Contains("_service.GetCustomers(a.Site)", form);
            Assert.Contains("LookUpEdit _customerFilter", form);
            Assert.DoesNotContain("SqlCommand", form);
            Assert.DoesNotContain("RowStyles.Add(new RowStyle(SizeType.Percent, 62))", form);   // bố cục cũ: sơ đồ đè lên lưới
            Assert.Contains("DockStyle.Top", form);
            Assert.Contains("DockStyle.Bottom", form);
            Assert.Contains("_filters.Width = 780", form);

            string svc = Read("FgFlowService.source.cs");
            Assert.Contains("MES.vFVN_CustomerSetup", svc);
            foreach (string write in new[] { "INSERT ", "UPDATE ", "DELETE ", "ExecuteNonQuery" })
                Assert.DoesNotContain(write, svc);
        }
    }
}
