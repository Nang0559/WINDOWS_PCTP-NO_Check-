using PCTP.Shared.Helpers;
using PCTP.Shell.Services;
using System;
using System.Net;
using System.Windows.Forms;

namespace PCTP.Shell.Widgets
{
    /// <summary>
    /// Thông tin MÁY của trang chủ Main_APP: tên máy đang chạy và máy đang giữ quyền đọc QR theo khách hàng
    /// (hiển thị ở ribbon "Hệ thống" qua <see cref="Main_APP.hostname"/> / <see cref="Main_APP.TM_BANQR"/>).
    ///
    /// Trước đây lớp này còn dựng hai biểu đồ "Giao hàng MP / SP" đọc đơn hàng khách từ IFS (CUSTOMER_ORDER_JOIN) kèm tồn kho và
    /// SL đã giao. Hệ thống nay là MES chỉ quản lý kho thành phẩm + giao hàng nên phần đó đã bỏ; số liệu theo quyền của từng
    /// tài khoản nằm ở <see cref="WmsFgHomePanel"/> (thẻ), <see cref="WmsWorklistBar"/> (việc cần xử lý) và
    /// <see cref="WmsRoleInsightPanel"/> (danh sách việc cụ thể).
    /// </summary>
    internal sealed class MainAppDashboardController
    {
        private readonly IWaitFormService _waitForm;
        private readonly Label _hostLabel;
        private readonly Label _qrMachineLabel;
        private readonly Label _dateLabel;

        internal MainAppDashboardController(
            IWaitFormService waitForm,
            Label hostLabel,
            Label qrMachineLabel,
            Label dateLabel)
        {
            if (waitForm == null) throw new ArgumentNullException("waitForm");
            if (hostLabel == null) throw new ArgumentNullException("hostLabel");
            if (qrMachineLabel == null) throw new ArgumentNullException("qrMachineLabel");
            if (dateLabel == null) throw new ArgumentNullException("dateLabel");

            _waitForm = waitForm;
            _hostLabel = hostLabel;
            _qrMachineLabel = qrMachineLabel;
            _dateLabel = dateLabel;
        }

        internal void Initialize()
        {
            _waitForm.Run(LoadData, "Đang tải thông tin máy...");
        }

        internal void Refresh()
        {
            _waitForm.Run(LoadData, "Đang tải lại thông tin máy...");
        }

        private void LoadData()
        {
            string hostname = Dns.GetHostName();
            IPHostEntry entry = Dns.GetHostEntry(hostname);
            _hostLabel.Text = "Tên của host này là: " + entry.HostName;

            // Quyền đọc QR theo từng khách hàng (FVN_QrReaderLock): hiển thị máy đang đọc của từng khách.
            bool hostOwnsAny;
            string qrSummary = QrLockSummary.Build(hostname, out hostOwnsAny);
            Main_APP.hostname = hostname;
            Main_APP.TM_BANQR = qrSummary;
            Main_APP.QrHostOwnsAny = hostOwnsAny;
            _qrMachineLabel.Text = "Máy đang đọc QRcode theo khách hàng: " + qrSummary;
            _dateLabel.Text = "Cập nhật: " + DateTime.Now;
        }
    }
}
