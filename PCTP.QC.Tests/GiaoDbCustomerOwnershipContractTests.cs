using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Đơn Giao DB luôn thuộc MỘT khách hàng: header ghi CustomerNo của phiếu giao hàng đang mở, mọi truy vấn lọc theo khách đó.
/// Source-contract test (không chạy SQL Server).
/// </summary>
public sealed class GiaoDbCustomerOwnershipContractTests
{
    private static string Read(string name) =>
        File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name)).Replace("\r\n", "\n").Replace("\r", "\n");

    [Fact]
    public void Repository_WritesCustomerOnHeader_AndRefusesToRunWithoutCustomer()
    {
        var repo = Read("PhieuGiaoDBRepository.giaodb.source.cs");

        Assert.Contains("NGAYLAP, NHAMAY, NHAMAYNAME, CustomerNo)", repo, StringComparison.Ordinal);
        Assert.Contains("@nhaMayName, @cust", repo, StringComparison.Ordinal);
        Assert.Contains("phải thuộc một khách hàng", repo, StringComparison.Ordinal);
    }

    [Fact]
    public void Repository_EveryReadAndWriteIsScopedToTheCustomer()
    {
        var repo = Read("PhieuGiaoDBRepository.giaodb.source.cs");

        foreach (var method in new[] { "ThongKeDonChoXuLy", "DongBoDaGiaoVaoDonGiaoDB", "BuildDonHangTuUpload", "GetHeaderGiaoDB", "GetChiTietGiaoDB", "KiemTraDongSuaXoa" })
        {
            var body = Regex.Match(repo, @"(public|private) \w+(<\w+>)? " + method + @"\(.*?\n        }\n", RegexOptions.Singleline).Value;
            Assert.True(body.Contains("{DungKhach}") && body.Contains("PKhach()"), method + " must filter by the customer of the open delivery form.");
        }
    }

    [Fact]
    public void Repository_IsBuiltWithTheCustomerOfTheDeliveryForm()
    {
        Assert.Contains("new PhieuGiaoDBRepository(db, uow, cfg?.CustomerNo)", Read("PhieuRepository.source.cs"), StringComparison.Ordinal);
    }
}
