using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Source-contract guards: wait forms in the IFS sync / map screens and the Sales Part duplicate-key handling while staging.</summary>
    public sealed class IfsSyncProgressAndDuplicateContractTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void SyncForm_ShowsWaitFormWithLivePhases_AndClosesItBeforeAnyMessageBox()
        {
            string form = Read("FormIfsSync.source.cs");
            int show = form.IndexOf("_waitForm.Show(\"Đang đồng bộ IFS", StringComparison.Ordinal);
            int close = form.IndexOf("_waitForm.Close();", show < 0 ? 0 : show, StringComparison.Ordinal);
            int box = form.IndexOf("\"Đồng bộ hoàn tất\"", StringComparison.Ordinal);
            Assert.True(show > 0, "Sync must show a wait form.");
            Assert.True(close > show && close < box, "Wait form must be closed before the result message box.");
            Assert.Contains("_waitForm.SetCaption(phase)", form);
        }

        [Fact]
        public void SyncForm_UsesTheServiceSelectionExpansion_NotItsOwnCopy()
        {
            string form = Read("FormIfsSync.source.cs");
            Assert.Contains("IfsSyncService.ExpandSelection(selectedEntities)", form);
            Assert.DoesNotContain("toàn bộ 7 nhóm", form);
            string svc = Read("IfsSyncService.source.cs");
            Assert.Contains("public static IList<string> ExpandSelection(", svc);
            Assert.Contains("IList<string> ordered = ExpandSelection(selectedEntities);", svc);
        }

        [Fact]
        public void MapCenterAndCheckForm_ShowWaitFormWhileLoading()
        {
            foreach (string file in new[] { "FormIfsMapCenter.source.cs", "FormSalesPartCheck.source.cs" })
            {
                string src = Read(file);
                Assert.Contains("_waitForm.Show(", src);
                Assert.Contains("_waitForm.Close();", src);
                Assert.Contains("Shown += (s, e) => Reload();", src);
            }
        }

        [Fact]
        public void Staging_CollapsesIdenticalRows_AndReportsConflictingKeysByName_ForEveryEntity()
        {
            string svc = Read("IfsSyncService.source.cs");
            Assert.DoesNotContain("IsSalesEntity", svc);
            Assert.Contains("(engChgLevel ?? string.Empty).TrimEnd()", svc);
            Assert.Contains("StringComparer.OrdinalIgnoreCase", svc);
            Assert.Contains("TrimEnd()", svc);
            Assert.Contains("collapsed++", svc);
            Assert.Contains("khóa nghiệp vụ trùng nhưng dữ liệu khác nhau", svc);
        }

        [Fact]
        public void SalesLookupEntities_MergeKeysThatSqlServerTreatsAsEqual_InsteadOfStoppingTheSync()
        {
            string svc = Read("IfsSyncService.source.cs");
            // Khóa Sales Part / Cross Reference được Trim hai đầu trước khi vào staging.
            Assert.Contains("partNo = partNo.Trim();", svc);
            // Hash so trùng bỏ khoảng trắng đệm; dòng cùng khóa khác nội dung được gộp và cảnh báo (kèm CUSTOMER_PART_NO, OBJKEY), không ném lỗi.
            Assert.Contains("dedupHashText", svc);
            Assert.Contains("if (previous.Hash == hashText)", svc);
            Assert.Contains("collapsed++;", svc);
            Assert.Contains("CUSTOMER_PART_NO=", svc);
            // Thứ tự Oracle ổn định để "giữ dòng đầu" luôn là cùng một dòng giữa các lần chạy.
            Assert.Contains("ORDER BY CONTRACT, CUSTOMER_NO, CATALOG_NO, OBJKEY", svc);
            // Các entity khác (BOM, PART...) vẫn dừng khi khóa trùng nhưng dữ liệu khác.
            Assert.Contains("conflicts.Add(", svc);
        }

        [Fact]
        public void SalesEntities_DoNotPullInOtherEntities()
        {
            string svc = Read("IfsSyncService.source.cs");
            string expand = svc.Substring(svc.IndexOf("public static IList<string> ExpandSelection(", StringComparison.Ordinal));
            expand = expand.Substring(0, expand.IndexOf("return ordered;", StringComparison.Ordinal));
            Assert.DoesNotContain("selected.Add(\"INVENTORY_PART\")", expand);
            Assert.DoesNotContain("selected.Add(\"SALES_PART\")", expand);
            Assert.DoesNotContain("selected.Add(\"CUSTOMER\")", expand);
        }

        [Fact]
        public void Diagnostics_UsesTheSameKeyAsTheSharedApplyProcedure()
        {
            string sql = Read("099_find_staging_duplicates.source.sql");
            Assert.Contains("GROUP BY EntityName, SiteCode, PartNo, EngChgLevel, BomTypeDb, AlternativeNo, LineItemNo", sql);
            Assert.DoesNotContain("DELETE ", sql);
            Assert.DoesNotContain("UPDATE ", sql);
        }
    }
}
