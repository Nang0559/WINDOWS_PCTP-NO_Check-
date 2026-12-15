using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// In tem TÁCH LOT phải đi qua dữ liệu FVN_PCTP (migration 289), có lối vào ở menu và nút "In Tách Lot" của phiếu giao hàng,
/// và không quay lại bảng dùng chung của B7R2_FCC. Kiểm tra bằng đọc mã nguồn vì các lớp này phụ thuộc SQL / DevExpress.
/// </summary>
public sealed class TachLotPrintContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void Migration_StagesPerSiteAndMachine_ValidatesGroupsAndKeepsReportReadOnly()
    {
        string sql = Read("289_MES_DeliverySplitLotLabelPrint.sql");

        Assert.Contains("dbo.FVN_DeliveryTachLotPrintTmp", sql, StringComparison.Ordinal);
        Assert.Contains("UQ_FVN_DeliveryTachLotPrintTmp UNIQUE (SiteCode, MachineName, Stt)", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_Delivery_StageTachLotPrint", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_Report_SplitLotLabel", sql, StringComparison.Ordinal);
        Assert.Contains("dbo.FVN_DeliveryTachLotLog", sql, StringComparison.Ordinal);
        Assert.Contains("THROW 61914", sql, StringComparison.Ordinal);               // tổng tem con = SL tem gốc
        Assert.Contains("THROW 61911", sql, StringComparison.Ordinal);               // hậu tố 4 số khớp SL
        // Proc in tem chỉ đọc: không còn cờ flag / UPDATE sau khi đọc như Usp_BarCodeView_ThongKe_Tmp5.
        string report = sql.Substring(sql.IndexOf("ALTER PROCEDURE dbo.usp_FVN_Report_SplitLotLabel", StringComparison.Ordinal));
        Assert.DoesNotContain("UPDATE dbo.FVN_DeliveryTachLotPrintTmp", report, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("DELETE", report, StringComparison.OrdinalIgnoreCase);
        // Không quay lại Bravo / B7R2.
        Assert.DoesNotContain("FROM dbo.B20item", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("JOIN dbo.B20", sql, StringComparison.OrdinalIgnoreCase);
        Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);   // SQL Server 2016 RTM
        Assert.Contains("Quantity9, DocDate, ItemCode, ItemName, ItemLotCode, EmployeeCode, Group1, DeptName, QRCODE", sql, StringComparison.Ordinal);
    }

    [Fact]
    public void ServiceAndForm_UseFvnProceduresOnly()
    {
        string service = Read("TachLotPrintService.source.cs");
        string form = Read("FormTachLotGiaoHang.source.cs");

        Assert.Contains("dbo.usp_FVN_Delivery_StageTachLotPrint", service, StringComparison.Ordinal);
        Assert.Contains("dbo.usp_FVN_Report_SplitLotLabel", service, StringComparison.Ordinal);
        Assert.Contains("dbo.FVN_TachLotPrintLineType", service, StringComparison.Ordinal);
        Assert.Contains("dbo.FVN_PartCustomerRule", service, StringComparison.Ordinal);
        Assert.Contains("dbo.FVN_Gear", service, StringComparison.Ordinal);
        foreach (string source in new[] { service, form })
        {
            Assert.DoesNotContain("B7R2_FCCdb", source, StringComparison.Ordinal);
            Assert.DoesNotContain("Usp_BarCodeView", source, StringComparison.Ordinal);
            Assert.DoesNotContain("insert into TMPLOTTACH", source, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("B20ItemQuyCach", source, StringComparison.OrdinalIgnoreCase);
        }
        Assert.Contains("QRCodeParser.ParseTachLotQr", form, StringComparison.Ordinal);
        Assert.Contains("TachLotPrintService.StageAndLoad", form, StringComparison.Ordinal);
        Assert.Contains("\"GHEPLOT_YMVN\"", form, StringComparison.Ordinal);
        Assert.Contains("\"GHEPLOT\"", form, StringComparison.Ordinal);
    }

    [Fact]
    public void EntryPoints_AreWired_ToTheNewForm()
    {
        string menu = Read("Main_APP.Menu.upload.source.cs");
        string dialog = Read("PhieuDialogControl.source.cs");
        string actionBar = Read("PhieuActionBarControl.upload.source.cs");

        Assert.Contains("\"menuTachLot\"", menu, StringComparison.Ordinal);
        Assert.Contains("[\"menuTachLot\"] = \"LOT.SPLIT\"", menu, StringComparison.Ordinal);
        Assert.Contains("new FormTachLotGiaoHang()", menu, StringComparison.Ordinal);
        Assert.Contains("new FormTachLotGiaoHang()", dialog, StringComparison.Ordinal);
        Assert.Contains("PhieuActionBarAction.InTachLot", actionBar, StringComparison.Ordinal);
        Assert.DoesNotContain("UF_TACHLOT()", menu + dialog, StringComparison.Ordinal);
    }
}
