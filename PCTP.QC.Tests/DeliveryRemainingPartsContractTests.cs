using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Source-contract guards: bảng "Chuyển thời gian" (117), chọn biến thể mã nhà máy khi duyệt LOT, bỏ mã khách hard-code và SP đọc thiếu cũ.</summary>
public sealed class DeliveryRemainingPartsContractTests
{
    private static string Read(string file)
    {
        string path = Path.Combine(AppContext.BaseDirectory, file);
        Assert.True(File.Exists(path), "Missing source fixture: " + path);
        return File.ReadAllText(path);
    }

    [Fact]
    public void ChangeTimeTable_IsCreatedInFvnPctp_AndEveryCallerUsesTheFvnName()
    {
        string sql = Read("117_QrChangeTime.source.sql");
        Assert.Contains("CREATE TABLE dbo.FVN_QRCODE_CHANGETIME", sql);
        Assert.Contains("UNIQUE (GIOHVN)", sql);                       // UF_CHANGETIME sửa đúng một dòng theo GIOHVN
        Assert.Contains("GioFCCVP", sql);
        Assert.Contains("GIOFCCHN", sql);
        // the old database is only READ (one-time copy); no write statement targets it
        Assert.DoesNotMatch(@"(?i)(INSERT|UPDATE|DELETE)\s+(INTO\s+)?B7R2_FCC\.", sql);
        Assert.Contains("FROM B7R2_FCC.dbo.QRCODE_CHANGETIME", sql);

        foreach (string file in new[] { "GioXuatRepository.source.cs", "UF_CHANGETIME.source.cs" })
        {
            string code = Read(file);
            Assert.DoesNotMatch(@"(?<![\w\.])QRCODE_CHANGETIME\b", code);   // tên cũ chỉ có ở DB cũ
            Assert.Contains("dbo.FVN_QRCODE_CHANGETIME", code);
        }
    }

    [Fact]
    public void YmvnForm_NoHardCodedCustomerParts_AndVariantsAreChosenByTheUser()
    {
        string form = Read("src/GIAOHANGYMN.cs");
        Assert.DoesNotContain("\"2ND-E6300-00-00-80\"", form);
        Assert.DoesNotContain("\"1FP-E6611-11-00-80\"", form);

        Assert.Contains("_variantChoice.Clear();", form);                              // mỗi lần tải đơn chọn lại
        Assert.Contains("_variantChoice.TryGetValue(customerPartNo.Trim()", form);     // StockPartOf dùng biến thể đã chọn
        Assert.Contains("private string ChonBienThe(", form);
        Assert.Contains("Where(c => c.IsUsable)", form);                                // chỉ biến thể hợp lệ (CROSS_REF, quy đổi NONE) được đưa ra chọn
        Assert.Contains("if (picked == null) continue;", form);                         // không chọn = vẫn dừng, không đoán

        // the user's choice is applied before any allocation
        Assert.True(form.IndexOf("_variantChoice[p.CustomerPartNo] = picked;", StringComparison.Ordinal)
                    < form.IndexOf("if (problems.Count == 0) return true;", StringComparison.Ordinal));
    }

    [Fact]
    public void DeadLegacyShortageLoader_IsGone()
    {
        string repo = Read("PhieuKhoRepository.source.cs");
        Assert.DoesNotContain("Usp_Qrcode_LOAD_HANGTHIEU", repo);
        Assert.DoesNotContain("public DataTable LoadHangThieu(", repo);
    }
}
