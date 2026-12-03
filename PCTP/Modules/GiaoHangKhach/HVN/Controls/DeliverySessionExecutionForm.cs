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
        private readonly TextBox _fcc = new TextBox();
        private readonly TextBox _customer = new TextBox();
        private readonly TextBox _qty = new TextBox();
        private readonly Label _status = new Label();

        // Cột hiển thị (theo thứ tự) và tiêu đề; mọi cột khác của read model (SourcePayload, Id kỹ thuật...) bị ẩn.
        private static readonly string[,] GridColumns =
        {
            { "DeliveryHour", "Giờ giao", "70" },
            { "CustomerPartNo", "Mã hàng khách", "150" },
            { "FactoryPartNo", "Mã FCC", "150" },
            { "Description", "Tên hàng", "200" },
            { "RequiredQty", "SL cần giao", "90" },
            { "AllocatedQty", "SL đã phân bổ", "100" },
            { "ShippedQty", "SL đã giao", "90" },
            { "QrCount", "Số tem", "60" },
            { "ScannedQty", "SL theo tem", "90" },
            { "LotNo", "LOT", "220" },
            { "LocationNo", "Vị trí", "120" },
            { "LineStatus", "Trạng thái", "90" }
        };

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
            _lines.RowHeadersVisible = false;
            _lines.DataSource = readModel;
            ApplyGridLayout();

            var top = new Panel { Dock = DockStyle.Top, Height = 124, Padding = new Padding(8) };
            top.Controls.Add(new Label { Text = "Tem FCC:", Left = 8, Top = 12, Width = 85 });
            _fcc.Left = 95; _fcc.Top = 8; _fcc.Width = 520; _fcc.Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right;
            top.Controls.Add(_fcc);
            top.Controls.Add(new Label { Text = "Tem khách:", Left = 8, Top = 42, Width = 85 });
            _customer.Left = 95; _customer.Top = 38; _customer.Width = 520; _customer.Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right;
            top.Controls.Add(_customer);
            top.Controls.Add(new Label { Text = "Scan Qty:", Left = 630, Top = 12, Width = 70 });
            _qty.Left = 700; _qty.Top = 8; _qty.Width = 100;
            top.Controls.Add(_qty);
            top.Controls.Add(new Label { Text = "(trống = theo tem)", Left = 810, Top = 12, Width = 160 });
            var scan = new Button { Text = "Quét cặp tem + phân bổ", Left = 630, Top = 36, Width = 190, Height = 28 };
            scan.Click += ScanClick; top.Controls.Add(scan);
            // Bộ nút giữ như màn hình cũ: Preflight / Confirm Post / Hủy phiên / Đóng.
            var preflight = new Button { Text = "Preflight", Left = 95, Top = 80, Width = 120, Height = 28 };
            preflight.Click += PreflightClick; top.Controls.Add(preflight);
            var confirm = new Button { Text = "Confirm && Post", Left = 225, Top = 80, Width = 150, Height = 28 };
            confirm.Click += ConfirmClick; top.Controls.Add(confirm);
            var cancelSession = new Button { Text = "Hủy phiên", Left = 385, Top = 80, Width = 110, Height = 28 };
            cancelSession.Click += CancelSessionClick; top.Controls.Add(cancelSession);
            var close = new Button { Text = "Đóng", Left = 505, Top = 80, Width = 100, Height = 28, DialogResult = DialogResult.Cancel };
            top.Controls.Add(close);
            _status.Dock = DockStyle.Bottom; _status.Height = 44; _status.Padding = new Padding(8);
            _status.Text = "Chọn dòng đơn, quét tem FCC rồi tem khách (Enter để chuyển ô / quét).";
            Controls.Add(_lines); Controls.Add(top); Controls.Add(_status);
            CancelButton = close;
            _fcc.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; _customer.Focus(); } };
            _customer.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; ScanClick(s, EventArgs.Empty); } };
            Shown += (s, e) => _fcc.Focus();
        }

        /// <summary>Chỉ hiện các cột nghiệp vụ, đặt tiêu đề tiếng Việt, ẩn payload JSON thô và các Id kỹ thuật.</summary>
        private void ApplyGridLayout()
        {
            foreach (DataGridViewColumn column in _lines.Columns) column.Visible = false;
            int order = 0;
            for (int i = 0; i < GridColumns.GetLength(0); i++)
            {
                if (!_lines.Columns.Contains(GridColumns[i, 0])) continue;
                DataGridViewColumn column = _lines.Columns[GridColumns[i, 0]];
                column.Visible = true;
                column.HeaderText = GridColumns[i, 1];
                column.Width = int.Parse(GridColumns[i, 2]);
                column.DisplayIndex = order++;
            }
            _lines.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.None;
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
                string fcc = _fcc.Text.Trim();
                string customer = _customer.Text.Trim();
                if (fcc.Length == 0) { _fcc.Focus(); throw new InvalidOperationException("Chưa quét tem FCC."); }
                if (customer.Length == 0) { _customer.Focus(); throw new InvalidOperationException("Chưa quét tem khách hàng."); }
                decimal? quantity = null;
                if (_qty.Text.Trim().Length > 0)
                {
                    decimal parsed;
                    if (!decimal.TryParse(_qty.Text.Trim(), System.Globalization.NumberStyles.Number, System.Globalization.CultureInfo.CurrentCulture, out parsed)
                        && !decimal.TryParse(_qty.Text.Trim(), System.Globalization.NumberStyles.Number, System.Globalization.CultureInfo.InvariantCulture, out parsed))
                        throw new InvalidOperationException("Scan Qty không hợp lệ.");
                    quantity = parsed;
                }
                DataSet result = _service.ScanDeliverySessionPair(_session, SelectedLineId(), fcc, customer, quantity,
                    AuthorizationGuard.ActorCode, Environment.MachineName);
                string scanId = result != null && result.Tables.Count > 0 && result.Tables[0].Rows.Count > 0
                    && result.Tables[0].Columns.Contains("DeliveryScanId")
                    ? Convert.ToString(result.Tables[0].Rows[0]["DeliveryScanId"]) : "OK";
                _status.Text = "Tem FCC khớp tem khách, đã phân bổ: " + scanId;
                _fcc.Clear(); _customer.Clear(); _qty.Clear();
                ReloadReadModel();
                _fcc.Focus();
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
            long selectedId = 0;
            if (_lines.CurrentRow != null && _lines.Columns.Contains("DeliverySessionLineId"))
                long.TryParse(Convert.ToString(_lines.CurrentRow.Cells["DeliverySessionLineId"].Value), out selectedId);
            _lines.DataSource = table;
            ApplyGridLayout();
            if (selectedId > 0)
                foreach (DataGridViewRow row in _lines.Rows)
                    if (Convert.ToString(row.Cells["DeliverySessionLineId"].Value) == selectedId.ToString())
                    {
                        _lines.CurrentCell = row.Cells[_lines.Columns.GetFirstColumn(DataGridViewElementStates.Visible).Index];
                        break;
                    }
        }
    }
}
