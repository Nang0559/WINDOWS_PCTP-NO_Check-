using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Hồi quy "chọn khách hàng xong không mở được phiếu giao hàng": picker là hộp thoại modal; nếu nó mở phiếu với owner là chính nó
/// rồi tự Close(), Windows đóng form owned cùng lúc. Picker chỉ trả mã khách; navigator mở phiếu SAU khi picker đã đóng.
/// </summary>
public sealed class DeliveryCustomerPickerOpenContractTests
{
    private static string Read(string file) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Picker_DoesNotOpenTheSheetItself_AndExposesTheSelection()
    {
        string picker = Read("FormDeliveryCustomerPicker.source.cs");
        Assert.DoesNotContain("OpenGiaoHangHVN", picker);
        Assert.DoesNotContain("new HVN_PGH", picker);
        Assert.Contains("SelectedCustomerNo", picker);
        Assert.Contains("ResolveAny", picker);

        // Chỉ đóng với OK sau khi đã gán lựa chọn.
        int assign = picker.IndexOf("SelectedCustomerNo = customerNo;", StringComparison.Ordinal);
        int ok = picker.IndexOf("DialogResult = DialogResult.OK;", StringComparison.Ordinal);
        Assert.True(assign > 0 && ok > assign);
    }

    [Fact]
    public void Navigator_OpensTheSheetAfterThePickerIsClosed_WithoutAnOwner()
    {
        string nav = Read("WarehouseProcessNavigator.source.cs");
        int method = nav.IndexOf("public static void OpenGiaoHangCustomerPicker", StringComparison.Ordinal);
        Assert.True(method >= 0);
        int next = nav.IndexOf("public static void OpenGiaoHangHVN(string customerNo)", method, StringComparison.Ordinal);
        string body = nav.Substring(method, next - method);

        int dialog = body.IndexOf("picker.ShowDialog(owner)", StringComparison.Ordinal);
        int closedScope = body.IndexOf("customerNo = picker.SelectedCustomerNo;", StringComparison.Ordinal);
        int open = body.IndexOf("OpenGiaoHangHVN(null, customerNo)", StringComparison.Ordinal);
        Assert.True(dialog >= 0 && closedScope > dialog, "selection must be read from the dialog result");
        Assert.True(open > closedScope, "the sheet must be opened after the using block that disposes the picker");

        // Phiếu không được mở bên trong khối using của picker và không được owned bởi picker/form gọi.
        string usingBlock = body.Substring(0, open);
        Assert.Contains("using (var picker", usingBlock);
        Assert.DoesNotContain("OpenGiaoHangHVN(picker", body);
        Assert.DoesNotContain("OpenGiaoHangHVN(owner", body);
        Assert.Contains("catch (Exception ex)", body);   // lỗi mở phiếu phải hiện cho người dùng, không nuốt im lặng
    }

    [Fact]
    public void ModalOwnedForms_AreStillOwnedByTheModalDialog_SoTheFixLivesInTheCallerNotInTheWindowManager()
    {
        // FormWindowManager gắn owner = hộp thoại modal đang mở (để form mới nổi lên trên hộp thoại). Đó là hành vi đúng khi hộp thoại
        // còn mở; lỗi nằm ở chỗ picker tự đóng ngay sau khi mở. Test này khoá lý do để không "sửa" nhầm ở window manager.
        string wm = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "FormWindowManager.source.cs"));
        Assert.Contains("form.Show(modalOwner)", wm);
        Assert.Contains("top.Modal ? top : null", wm);
    }
}
