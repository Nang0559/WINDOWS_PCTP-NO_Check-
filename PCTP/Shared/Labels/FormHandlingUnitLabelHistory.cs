using System;
using System.Data;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Common;
using PCTP.Shared.MesControls;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Tra cứu lịch sử in theo QR đã đăng ký. Không tạo danh tính, không phát sinh yêu cầu in và không thay đổi dữ liệu.
    /// Việc in lại được thực hiện từ luồng nghiệp vụ sở hữu HU để giữ đúng mẫu và dữ liệu nguồn.
    /// </summary>
    public sealed class FormHandlingUnitLabelHistory : XtraForm
    {
        private readonly TextEdit _qr = new TextEdit();
        private readonly SimpleButton _search = new SimpleButton { Text = "Tra cứu" };
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());
        private readonly LabelControl _status = new LabelControl();
        private readonly string _siteCode = AppSettingsSiteContext.Default.SiteCode;

        public FormHandlingUnitLabelHistory(string initialQrPayload) : this()
        {
            _qr.Text = initialQrPayload ?? string.Empty;
            if (!string.IsNullOrWhiteSpace(initialQrPayload))
                Shown += (s, e) => Search();
        }

        public FormHandlingUnitLabelHistory()
        {
            Text = "Lịch sử in / in lại tem";
            StartPosition = FormStartPosition.CenterParent;
            Width = 1120;
            Height = 640;

            var searchBar = new PanelControl { Dock = DockStyle.Top, Height = 76, Padding = new Padding(8) };
            var qrLabel = new LabelControl { Text = "QR tem / Handling Unit" };
            qrLabel.SetBounds(12, 10, 180, 22);
            _qr.SetBounds(12, 34, 820, 28);
            _search.SetBounds(842, 32, 120, 32);
            searchBar.Controls.Add(qrLabel);
            searchBar.Controls.Add(_qr);
            searchBar.Controls.Add(_search);

            _grid.Dock = DockStyle.Fill;
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.GridControl = _grid;
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.OptionsSelection.EnableAppearanceFocusedCell = false;

            _status.Dock = DockStyle.Bottom;
            _status.Padding = new Padding(8);
            _status.Text = "Nhập QR hiện có để xem lịch sử in chung. Màn hình này chỉ đọc.";

            Controls.Add(_grid);
            Controls.Add(searchBar);
            Controls.Add(_status);

            _search.Click += (s, e) => Search();
            _qr.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter)
                {
                    e.SuppressKeyPress = true;
                    Search();
                }
            };
        }

        private void Search()
        {
            try
            {
                string qr = (_qr.Text ?? string.Empty).Trim();
                if (qr.Length == 0) throw new InvalidOperationException("Hãy quét hoặc nhập QR tem HU.");
                if (qr.Length > FvnLabelCodec.MaxQrLength)
                    throw new InvalidOperationException("QR vượt quá " + FvnLabelCodec.MaxQrLength + " ký tự.");
                if (string.IsNullOrWhiteSpace(_siteCode)) throw new InvalidOperationException("Chưa chọn Site để tra cứu thùng.");
                AuthorizationGuard.DemandScope("REPORT.TRACEABILITY", "SITE", _siteCode, _siteCode);
                HandlingUnitLabelService.ValidateHandlingUnitQrForSite(_siteCode, qr);
                DataTable history = HandlingUnitLabelService.LabelPrintHistoryByQr(qr);
                _grid.DataSource = history;
                Caption("LabelPrintId", "Mã lượt in");
                Caption("LabelSubjectType", "Loại định danh");
                Caption("LabelSubjectId", "Mã định danh");
                Caption("ReprintNote", "Ghi chú lý do");
                Caption("PrintPurpose", "Loại in");
                Caption("ReprintReason", "Lý do in lại");
                Caption("PreviousLabelDisposition", "Xử lý tem cũ");
                Caption("LabelTemplateCode", "Mẫu tem");
                Caption("LabelTemplateVersion", "Phiên bản mẫu");
                Caption("CopyCount", "Số bản");
                Caption("PrintStatus", "Kết quả");
                Caption("RequestedBy", "Người yêu cầu");
                Caption("RequestedAtUtc", "Thời điểm yêu cầu (UTC)");
                Caption("PrintedAtUtc", "Thời điểm in (UTC)");
                Caption("PrinterName", "Máy in");
                Caption("WorkstationName", "Máy trạm");
                Caption("FailureReason", "Nguyên nhân lỗi");
                Caption("LegacySourceType", "Nguồn lịch sử cũ (nếu có)");
                foreach (string hidden in new[] { "PrintBatchUid", "HandlingUnitId", "QrPayloadSnapshot", "ReplacesLabelPrintId", "IdempotencyKey", "LegacySourceId" })
                    if (_view.Columns[hidden] != null) _view.Columns[hidden].Visible = false;
                _view.BestFitColumns();
                _status.Text = history.Rows.Count == 0
                    ? "QR chưa có lịch sử in trong hệ thống. Kiểm tra QR hoặc loại tem."
                    : "Tìm thấy " + history.Rows.Count + " lượt in. Nếu cần in lại, mở đúng luồng nghiệp vụ sở hữu tem để giữ nguyên mẫu và dữ liệu nguồn.";
            }
            catch (Exception ex)
            {
                _status.Text = "Không tra cứu được lịch sử: " + ex.Message;
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void Caption(string field, string caption)
        {
            if (_view.Columns[field] != null) _view.Columns[field].Caption = caption;
        }
    }
}
