using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>Tab "Đối chiếu bảng cũ" chỉ cần khi có dbo.tbl_QR_ComparePart (migration 098): thiếu view không được báo "Invalid object name" như lỗi tải.</summary>
    public sealed class SalesPartCheckLegacyCompareOptionalTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void Repository_checks_the_view_exists_before_querying_it_and_throws_the_neutral_exception()
        {
            string repo = Read("IfsMapCenterRepository.source.cs");
            int check = repo.IndexOf("ViewExists(\"MES.vw_FVN_ComparePartReconcile\")", StringComparison.Ordinal);
            int query = repo.IndexOf("FROM MES.vw_FVN_ComparePartReconcile", StringComparison.Ordinal);
            Assert.True(check > 0 && query > check, "The existence check must come before the SELECT.");
            Assert.Contains("class ComparePartReconcileUnavailableException", repo);
        }

        [Fact]
        public void Form_shows_the_missing_view_as_a_note_not_as_a_load_error()
        {
            string form = Read("FormSalesPartCheck.source.cs");
            Assert.Contains("catch (ComparePartReconcileUnavailableException ex)", form);
            Assert.Contains("(không áp dụng)", form);
            // the generic catch (real errors, e.g. missing migration 097) stays and still reports "Không tải được"
            Assert.Contains("Không tải được: ", form);
        }
    }
}
