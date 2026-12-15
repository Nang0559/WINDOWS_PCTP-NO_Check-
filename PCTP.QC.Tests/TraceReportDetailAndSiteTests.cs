using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Guard cho: (1) chi tiết node trong timeline PDF / bản in; (2) tra cứu giao hàng lọc theo Site và không chặn UI thread.
    /// Đọc mã nguồn làm fixture (các lớp này phụ thuộc WinForms / DevExpress nên không biên dịch trực tiếp vào project test).
    /// </summary>
    public sealed class TraceReportDetailAndSiteTests
    {
        private static string Source(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Missing source fixture: " + path);
            return File.ReadAllText(path);
        }

        [Fact]
        public void PdfTimelineRendersFullNodeDetailLikeTheDetailPanel()
        {
            string exporter = Source("TraceReportExporter.source.cs");
            Assert.Contains("TraceTimelineControl.RenderPages(timeline, layoutWidth, layoutHeight, true, 1.5F, true)", exporter);

            string node = Source("TraceTimelineNode.source.cs");
            Assert.Contains("public List<TraceDetailField> DetailFields()", node);
            // Cùng các trường với DetailText() (panel chi tiết) + Mô tả.
            foreach (string label in new[] { "Trạng thái", "Loại sự kiện", "Thời gian", "LOT", "Mã hàng", "Số lượng", "Vị trí từ",
                "Vị trí đến", "QR", "Tem khách hàng", "Khách hàng", "Chứng từ", "Người thực hiện", "Nguồn dữ liệu", "Khóa đối chiếu", "Ghi chú" })
                Assert.Contains("add(\"" + label + "\"", node);

            string control = Source("TraceTimelineControl.source.cs");
            Assert.Contains("DrawDetailCard(g, card, node, color)", control);
            // Ngắt trang theo chiều cao thật của thẻ, không còn số hàng cố định khi có chi tiết.
            Assert.Contains("c._rowHeights[i]", control);
        }

        [Fact]
        public void DeliveryTraceLookupAndSearchAreScopedToTheWorkingSite()
        {
            string repo = Source("DeliveryTraceRepository.source.cs");
            Assert.Contains("protected override string AmbientSiteCode => _site.SiteCode;", repo);
            // Danh sách mã hàng (cả hai nhánh UNION), danh sách khách và mọi truy vấn Search*/Find* (qua Load).
            Assert.Equal(2, CountOf(repo, "FROM dbo.FVN_LUUPHIEUGIAOHANG P WHERE P.SiteCode = @site"));
            Assert.Contains("WHERE P.SiteCode = @site\n  AND NULLIF(LTRIM(RTRIM(P.NHAMAY))", repo.Replace("\r\n", "\n"));
            Assert.Contains("\"P.SiteCode = @site AND \"", repo);
            // Lỗi Site không được bị nuốt thành danh sách khách mặc định.
            Assert.Contains("catch (SiteNotSelectedException) { throw; }", repo);
        }

        [Fact]
        public void QualityItemCodeLookupRunsOffTheUiThread()
        {
            string repo = Source("QualityHistoryRepository.source.cs");
            Assert.Contains("return Task.Run<IReadOnlyList<string>>(() =>", repo);
            Assert.DoesNotContain("return Task.FromResult<IReadOnlyList<string>>(values);", repo);
        }

        private static int CountOf(string text, string needle)
        {
            int count = 0, index = 0;
            while ((index = text.IndexOf(needle, index, StringComparison.Ordinal)) >= 0) { count++; index += needle.Length; }
            return count;
        }
    }
}
