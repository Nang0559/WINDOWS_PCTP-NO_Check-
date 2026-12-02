using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Infrastructure.Security;
using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;

namespace PCTP.Modules.GiaoHangKhach.HVN.Controls
{
    /// <summary>Session-owned QR scan, FIFO allocation, preflight and confirm screen.</summary>
    internal sealed class DeliverySessionExecutionForm : Form
    {
        private readonly IPhieuService _service;
        private readonly DeliverySessionContext _session;
        private readonly DataGridView _lines = new DataGridView();
        private readonly TextBox _qr = new TextBox();
        private readonly NumericUpDown _qty = new NumericUpDown();
        private readonly Label _status = new Label();

        public DeliverySessionExecutionForm(IPhieuService service, DeliverySessionContext session, DataTable readModel)
        {
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _session = session ?? throw new ArgumentNullException(nameof(session));
            Text = "MES Session Scan / FIFO / Confirm — " + session.DeliverySessionId.ToString("D");
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(900, 560);
            Size = new Size(1150, 700);

            _lines.Dock = DockStyle.Fill;
            _lines.ReadOnly = true;
            _lines.AllowUserToAddRows = false;
            _lines.AllowUserToDeleteRows = false;
            _lines.MultiSelect = false;
            _lines.SelectionMode = DataGridViewSelectionMode.FullRowSelect;
            _lines.AutoGenerateColumns = true;
            _lines.DataSource = readModel;
            _lines.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.DisplayedCells;

            var top = new Panel { Dock = DockStyle.Top, Height = 88, Padding = new Padding(8) };
            top.Controls.Add(new Label { Text = "QR payload:", Left = 8, Top = 12, Width = 85 });
            _qr.Left = 95; _qr.Top = 8; _qr.Width = 520; _qr.Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right;
            top.Controls.Add(_qr);
            top.Controls.Add(new Label { Text = "Scan Qty:", Left = 630, Top = 12, Width = 70 });
            _qty.Left = 700; _qty.Top = 8; _qty.Width = 100; _qty.DecimalPlaces = 3; _qty.Minimum = 0.001M; _qty.Maximum = 1000000M; _qty.Value = 1M;
            top.Controls.Add(_qty);
            var scan = new Button { Text = "Scan + FIFO Allocate", Left = 810, Top = 7, Width = 180, Height = 30 };
            scan.Click += ScanClick; top.Controls.Add(scan);
            var preflight = new Button { Text = "Preflight", Left = 95, Top = 48, Width = 120, Height = 28 };
            preflight.Click += PreflightClick; top.Controls.Add(preflight);
            var confirm = new Button { Text = "Confirm & Post", Left = 225, Top = 48, Width = 150, Height = 28 };
            confirm.Click += ConfirmClick; top.Controls.Add(confirm);
            var cancelSession = new Button { Text = "Hủy phiên", Left = 385, Top = 48, Width = 110, Height = 28 };
            cancelSession.Click += CancelSessionClick; top.Controls.Add(cancelSession);
            var close = new Button { Text = "Đóng", Left = 505, Top = 48, Width = 100, Height = 28, DialogResult = DialogResult.Cancel };
            top.Controls.Add(close);
            _status.Dock = DockStyle.Bottom; _status.Height = 44; _status.Padding = new Padding(8); _status.Text = "Chọn dòng đơn, nhập QR và số lượng tem.";
            Controls.Add(_lines); Controls.Add(top); Controls.Add(_status);
            CancelButton = close;
            _qr.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; ScanClick(s, EventArgs.Empty); } };
            if (_lines.Columns.Contains("DeliverySessionLineId")) _lines.Columns["DeliverySessionLineId"].Visible = false;
        }

        private long SelectedLineId()
        {
            if (_lines.CurrentRow == null) throw new InvalidOperationException("Chọn dòng đơn hàng cần phân bổ.");
            object value = _lines.CurrentRow.Cells["DeliverySessionLineId"].Value;
            long id;
            if (value == null || !long.TryParse(Convert.ToString(value), out id) || id <= 0)
                throw new InvalidOperationException("Dòng được chọn không có DeliverySessionLineId hợp lệ.");
            return id;
        }

        private void ScanClick(object sender, EventArgs e)
        {
            try
            {
                string qr = _qr.Text.Trim();
                if (qr.Length == 0) throw new InvalidOperationException("QR payload không được rỗng.");
                DataSet result = _service.ScanDeliverySession(_session, SelectedLineId(), qr, _qty.Value,
                    AuthorizationGuard.ActorCode, Environment.MachineName);
                string scanId = result != null && result.Tables.Count > 0 && result.Tables[0].Rows.Count > 0
                    && result.Tables[0].Columns.Contains("DeliveryScanId")
                    ? Convert.ToString(result.Tables[0].Rows[0]["DeliveryScanId"]) : "OK";
                _status.Text = "Scan/Allocate thành công: " + scanId;
                _qr.Clear();
                ReloadReadModel();
            }
            catch (Exception ex) { MessageBox.Show(this, ex.Message, "MES Scan", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void PreflightClick(object sender, EventArgs e)
        {
            try
            {
                DataSet ds = _service.PreflightDeliverySession(_session);
                string summary = ds != null && ds.Tables.Count > 0 && ds.Tables[0].Rows.Count > 0
                    ? ds.Tables[0].Rows[0]["IssueCount"] + " issue(s); CanConfirm=" + ds.Tables[0].Rows[0]["CanConfirm"]
                    : "Preflight không trả summary.";
                string issues = string.Empty;
                if (ds != null && ds.Tables.Count > 1)
                    foreach (DataRow row in ds.Tables[1].Rows) issues += Convert.ToString(row["Message"]) + Environment.NewLine;
                _status.Text = summary;
                MessageBox.Show(this, summary + Environment.NewLine + issues, "MES Preflight", MessageBoxButtons.OK,
                    ds != null && ds.Tables.Count > 0 && ds.Tables[0].Rows.Count > 0
                        && Convert.ToBoolean(ds.Tables[0].Rows[0]["CanConfirm"]) ? MessageBoxIcon.Information : MessageBoxIcon.Warning);
            }
            catch (Exception ex) { MessageBox.Show(this, ex.Message, "MES Preflight", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void ConfirmClick(object sender, EventArgs e)
        {
            try
            {
                DataSet preflight = _service.PreflightDeliverySession(_session);
                bool canConfirm = preflight != null && preflight.Tables.Count > 0
                    && preflight.Tables[0].Rows.Count > 0
                    && Convert.ToBoolean(preflight.Tables[0].Rows[0]["CanConfirm"]);
                if (!canConfirm)
                {
                    PreflightClick(sender, e);
                    return;
                }
                if (MessageBox.Show(this, "Preflight đã đạt. Xác nhận và post ISSUE ledger cho session này?",
                    "MES Confirm", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                DataSet confirmed = _service.ConfirmDeliverySession(_session, AuthorizationGuard.ActorCode);
                _status.Text = "Session đã Confirm/Post thành công.";
                MessageBox.Show(this, "MES session đã xác nhận. Không thực hiện legacy CapNhapKho.", "MES Confirm",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex) { MessageBox.Show(this, ex.Message, "MES Confirm", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        private void CancelSessionClick(object sender, EventArgs e)
        {
            try
            {
                if (MessageBox.Show(this,
                    "Hủy phiên giao hàng này? Toàn bộ QR đã scan và tồn kho đang giữ (reservation) sẽ được giải phóng. Không thể hoàn tác.",
                    "MES Hủy phiên", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return;
                DataSet cancelled = _service.CancelDeliverySession(_session, AuthorizationGuard.ActorCode, "Hủy thủ công từ màn hình scan");
                DataRow row = cancelled != null && cancelled.Tables.Count > 0 && cancelled.Tables[0].Rows.Count > 0
                    ? cancelled.Tables[0].Rows[0] : null;
                _status.Text = row == null ? "Đã hủy phiên."
                    : "Đã hủy phiên; giải phóng " + Convert.ToString(row["ReleasedAllocationCount"]) + " phân bổ.";
                MessageBox.Show(this, _status.Text, "MES Hủy phiên", MessageBoxButtons.OK, MessageBoxIcon.Information);
                DialogResult = DialogResult.OK;   // presenter clears the active execution session
                Close();
            }
            catch (Exception ex) { MessageBox.Show(this, ex.Message, "MES Hủy phiên", MessageBoxButtons.OK, MessageBoxIcon.Error); }
        }

        private void ReloadReadModel()
        {
            DataTable table = _service.LoadDeliverySessionView(_session);
            _lines.DataSource = table;
            if (_lines.Columns.Contains("DeliverySessionLineId")) _lines.Columns["DeliverySessionLineId"].Visible = false;
        }
    }
}
