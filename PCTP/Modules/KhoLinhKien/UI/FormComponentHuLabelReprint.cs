using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using PCTP.Infrastructure.Security;
using PCTP.Modules.MesPlanning;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Security;
using PCTP.Shared.Labels;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>
    /// Reprint HU label from the component-receipt workflow, including after the receiving form is closed.
    /// </summary>
    public sealed class FormComponentHuLabelReprint : XtraForm
    {
        private const string Function = "WAREHOUSE.COMPONENT_RECEIPT";
        private readonly List<string> _sites;
        private readonly ComponentDemandRepository _repository = new ComponentDemandRepository();
        private readonly ComboBoxEdit _site = new ComboBoxEdit();
        private readonly TextEdit _qr = new TextEdit();
        private readonly LabelControl _status = new LabelControl();
        private readonly SimpleButton _print = new SimpleButton();
        private readonly SimpleButton _history = new SimpleButton();

        public FormComponentHuLabelReprint(IEnumerable<string> siteCodes)
            : this(siteCodes, null)
        {
        }

        public FormComponentHuLabelReprint(IEnumerable<string> siteCodes, string initialQr)
        {
            _sites = (siteCodes ?? Enumerable.Empty<string>())
                .Where(x => !string.IsNullOrWhiteSpace(x))
                .Select(x => x.Trim())
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .OrderBy(x => x)
                .ToList();
            if (_sites.Count == 0)
                throw new InvalidOperationException("Tài khoản chưa có Site được cấp quyền nhận linh kiện.");

            Text = "IN LẠI TEM HU LINH KIỆN";
            Width = 760;
            Height = 250;
            StartPosition = FormStartPosition.CenterParent;
            MinimizeBox = false;
            MaximizeBox = false;

            _site.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _site.Properties.Items.AddRange(_sites.ToArray());
            _site.SelectedIndex = 0;
            _qr.Properties.NullValuePrompt = "Quét hoặc nhập QR HU (FVN v3)";
            _qr.Properties.NullValuePromptShowForEmptyValue = true;
            if (!string.IsNullOrWhiteSpace(initialQr)) _qr.EditValue = initialQr.Trim();
            _qr.KeyDown += (sender, args) =>
            {
                if (args.KeyCode == Keys.Enter)
                {
                    args.SuppressKeyPress = true;
                    PrintLabel();
                }
            };

            _print.Text = "IN / IN LẠI TEM";
            _print.Width = 150;
            _print.Height = 38;
            _print.Click += (sender, args) => PrintLabel();

            _history.Text = "LỊCH SỬ IN";
            _history.Width = 120;
            _history.Height = 38;
            _history.Click += (sender, args) => ShowHistory();

            _status.AutoSizeMode = LabelAutoSizeMode.Vertical;
            _status.Text = "Quét QR HU để in lại. Hệ thống giữ nguyên QR và ghi lịch sử ORIGINAL/REPRINT.";

            var panel = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(18),
                ColumnCount = 2,
                RowCount = 4
            };
            panel.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 115));
            panel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute, 54));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            panel.Controls.Add(new LabelControl { Text = "Site", AutoSizeMode = LabelAutoSizeMode.None }, 0, 0);
            panel.Controls.Add(_site, 1, 0);
            panel.Controls.Add(new LabelControl { Text = "QR HU", AutoSizeMode = LabelAutoSizeMode.None }, 0, 1);
            panel.Controls.Add(_qr, 1, 1);

            var buttons = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.LeftToRight };
            buttons.Controls.Add(_print);
            buttons.Controls.Add(_history);
            panel.Controls.Add(buttons, 1, 2);
            panel.Controls.Add(_status, 0, 3);
            panel.SetColumnSpan(_status, 2);
            Controls.Add(panel);

            Shown += (sender, args) =>
            {
                string site = Convert.ToString(_site.EditValue);
                AuthorizationGuard.DemandScope(Function, "SITE", site, site);
                _qr.Focus();
            };
        }

        private void PrintLabel()
        {
            string site = Convert.ToString(_site.EditValue);
            string qr = Convert.ToString(_qr.EditValue)?.Trim();
            if (string.IsNullOrWhiteSpace(qr))
            {
                _status.Text = "Cần quét QR HU trước khi in.";
                return;
            }

            try
            {
                AuthorizationGuard.DemandActionAndScope(Function, "CONFIRM", "SITE", site, site);
                DataTable labels = ComponentTemLabelPrinter.CollapseToOneRowPerHu(_repository.GetHandlingUnitLabels(site, qr));
                if (labels == null || labels.Rows.Count != 1)
                    throw new InvalidOperationException("Không tìm thấy đúng một bộ dữ liệu tem cho QR HU tại Site đã chọn.");

                bool printed = ComponentTemLabelPrinter.PrintCartons(this, labels, "In lại tem HU linh kiện");
                _status.Text = printed
                    ? "Đã hoàn tất in tem cho QR HU " + qr + "."
                    : "Chưa xác nhận in thành công. Yêu cầu in vẫn được lưu để xử lý tiếp.";
            }
            catch (Exception ex)
            {
                _status.Text = "Không thể in tem HU: " + ex.Message;
                XtraMessageBox.Show(this, ex.Message, "In lại tem HU", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void ShowHistory()
        {
            string qr = Convert.ToString(_qr.EditValue)?.Trim();
            if (string.IsNullOrWhiteSpace(qr))
            {
                _status.Text = "Cần quét QR HU trước khi xem lịch sử.";
                return;
            }
            using (var form = new FormHandlingUnitLabelHistory(qr))
                form.ShowDialog(this);
        }
    }
}
