using System;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;

namespace PCTP.Modules.GiaoHangKhach.SubForm
{
    /// <summary>
    /// Compatibility entry point for the retired standalone LOT-label workflow.
    ///
    /// Manual FG LOT combining is now session-scoped. The only supported path is:
    /// DOC QRCODE / MES Delivery Session -> scan FCC + customer labels ->
    /// KIỂM TRA GHÉP LOT -> select session rows -> IN GHÉP LOT.
    ///
    /// Do not restore the former STOCKTP scan / in-memory LOT composition / direct
    /// GHEPLOT report path here. The presenter records the combine document,
    /// splits real Handling Units when required, prints replacement carton labels,
    /// prints the combine label, and marks the document as printed.
    /// </summary>
    [Obsolete("Standalone LOT merging is retired. Use the MES Delivery Session workflow.")]
    public sealed class FormGhepLotThuCong : XtraForm
    {
        public FormGhepLotThuCong()
        {
            Text = "GHÉP LOT THỦ CÔNG — MES";
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ShowInTaskbar = false;
            ClientSize = new Size(720, 270);
            Font = new Font("Tahoma", 9F);

            var message = new MemoEdit
            {
                Dock = DockStyle.Fill,
                Text =
                    "Chức năng ghép LOT độc lập đã được ngừng sử dụng.\r\n\r\n" +
                    "Không quét LOT trực tiếp từ STOCKTP và không dựng tem ghép ngoài Delivery Session.\r\n\r\n" +
                    "Luồng thủ công mới:\r\n" +
                    "1. Mở DOC QRCODE của MES Delivery Session đang giao.\r\n" +
                    "2. Quét đủ cặp tem FCC và tem khách để phân bổ vào dòng giao.\r\n" +
                    "3. Chọn KIỂM TRA GHÉP LOT để nạp kế hoạch từ allocation của session.\r\n" +
                    "4. Tích các dòng cần xử lý trong bảng THÔNG TIN LOT CẦN GHÉP rồi chọn IN GHÉP LOT.\r\n\r\n" +
                    "MES sẽ ghi chứng từ ghép theo DeliverySessionLine, chọn thùng HU, tách thùng thật nếu cần, " +
                    "in lại tem thùng bị thay đổi, sau đó in tem ghép và ghi nhận trạng thái đã in.\r\n" +
                    "Nếu báo thiếu thùng HU, kho tạo/nhận thùng cho LOT còn thiếu rồi kiểm tra và in lại."
            };
            message.Properties.ReadOnly = true;
            message.Properties.ScrollBars = MemoScrollBars.Vertical;
            message.Properties.Appearance.Font = new Font("Tahoma", 9F);
            Controls.Add(message);

            var close = new SimpleButton
            {
                Text = "ĐÓNG",
                Dock = DockStyle.Bottom,
                Height = 42
            };
            close.Click += (s, e) => Close();
            Controls.Add(close);
        }
    }
}
