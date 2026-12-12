using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Giao hàng trừ tồn trên MES ledger đúng MỘT lần, qua khoá idempotency ổn định.
    /// Usp_Qrcode_Update_Stock2405 (migration 202) chỉ kiểm tra tồn, không ghi ISSUE; C# là nơi ghi duy nhất.
    /// Đây là contract test trên mã nguồn (không chạy SQL): chặn việc vô tình bỏ khoá hoặc ghép chuỗi SQL trở lại.
    /// </summary>
    public sealed class StockLedgerSingleWriterGuardTests
    {
        private static string Root()
        {
            DirectoryInfo dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null)
            {
                if (Directory.Exists(Path.Combine(dir.FullName, "PCTP", "Shared")) &&
                    Directory.Exists(Path.Combine(dir.FullName, "PCTP.QC.Tests")) &&
                    Directory.Exists(Path.Combine(dir.FullName, "SQL")))
                    return dir.FullName;
                dir = dir.Parent;
            }
            throw new DirectoryNotFoundException("Không tìm thấy thư mục gốc repository từ " + AppContext.BaseDirectory);
        }

        private static string Read(params string[] parts)
        {
            return File.ReadAllText(Path.Combine(Root(), Path.Combine(parts)));
        }

        private static string Method(string source, string signatureStart, string nextMarker)
        {
            int a = source.IndexOf(signatureStart, StringComparison.Ordinal);
            Assert.True(a >= 0, "Không tìm thấy: " + signatureStart);
            int b = source.IndexOf(nextMarker, a + signatureStart.Length, StringComparison.Ordinal);
            Assert.True(b > a, "Không tìm thấy điểm kết thúc: " + nextMarker);
            return source.Substring(a, b - a);
        }

        private static string PhieuKho()
        {
            return Read("PCTP", "Modules", "GiaoHangKhach", "Repositories", "PhieuKhoRepository.cs");
        }

        [Fact]
        public void CapNhapKho_deduction_carries_a_ledger_reference_key_per_stt_and_lot()
        {
            string body = Method(PhieuKho(), "private bool TruKhoAoTuKetQuaSP(", "private void HoanTatSauKhiTruKho(");
            Assert.Contains("ledgerReferenceKey: ledgerKey", body);
            Assert.Contains("\"CNK\"", body);
            Assert.Contains("NGAYGIAO", body);   // khoá có ngày giao, không chỉ giờ
            Assert.DoesNotContain("TruKhoAoTheoLot(lot, sl, manageTransaction: false)", body);
        }

        [Fact]
        public void PickConfirm_posts_one_ledger_issue_per_closed_pending_row()
        {
            string body = Method(PhieuKho(), "private DataTable XacNhanTheoChoGiao(", "#region Private Helpers");
            Assert.Contains("_stockMovement.Export(", body);
            Assert.Contains("\"CNK_PICK\"", body);
            Assert.Contains("\"HCG|\"", body);
            Assert.Contains("SlotIdNguon", body);
        }

        [Fact]
        public void Ymvn_temp_stock_update_is_parameterised_and_reads_ledger_backed_availability()
        {
            string form = Read("PCTP", "Modules", "GiaoHangKhach", "YMVN", "GIAOHANGYMN.cs");
            string body = Method(form, "private void CAPNHAPTMP(", "#endregion");
            Assert.DoesNotContain("lot like '\" + LOT", body);
            Assert.DoesNotContain("\"update dbo.FVN_STOCKTP", body);
            Assert.Contains("@lot", body);
            Assert.Contains("ps.ToArray()", body);
            Assert.Contains("MES.vw_FVN_FgLotRegister", body);   // còn hàng = sổ cái, không phải cột SLCONLAI của bảng
        }
    }
}
