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
        private readonly DataGridView _scans = new DataGridView();
        private readonly DataGridView _lots = new DataGridView();
        private readonly DataGridView _issues = new DataGridView();
        private readonly DataGridView _timeline = new DataGridView();
        private readonly Label _sessionSummary = new Label();
        private readonly Label _timelineSummary = new Label();
        private TabPage _timelineTab;
        private Button _scanActionButton;
        private Button _clearPendingButton;
        private Button _preflightButton;
        private Button _confirmButton;
        private Button _cancelSessionButton;
        private bool _sessionChanged;
        private readonly Label _preflightSummary = new Label();
        private readonly Label _confirmSummary = new Label();
        private readonly TabControl _tabs = new TabControl();
        // Một ô quét duy nhất: tự phân biệt tem FCC / tem khách; hai ô dưới chỉ hiển thị tem đang chờ cặp.
        private readonly TextBox _scan = new TextBox();
        private readonly TextBox _fcc = new TextBox { ReadOnly = true, TabStop = false };
        private readonly TextBox _customer = new TextBox { ReadOnly = true, TabStop = false };
        private readonly DeliveryScanPairBuffer _pending = new DeliveryScanPairBuffer();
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
            Text = "Phiếu giao hàng MES — " + session.DeliverySessionId.ToString("D");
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

            _tabs.Dock = DockStyle.Fill;
            var itemTab = new TabPage("Mã hàng cần giao");
            var scanTab = new TabPage("Quét mã thùng / phân bổ FIFO");
            var allocationTab = new TabPage("Danh sách tem / LOT đã phân bổ");
            var preflightTab = new TabPage("Kiểm tra trước khi giao");
            var confirmTab = new TabPage("Xác nhận giao hàng");
            _timelineTab = new TabPage("Lịch sử / truy vết");

            _lines.Dock = DockStyle.Fill;
            _sessionSummary.Dock = DockStyle.Top;
            _sessionSummary.Height = 42;
            _sessionSummary.Padding = new Padding(10);
            _sessionSummary.Text = string.Format("Phiếu {0:D} | Site {1} | Khách {2} | Ngày {3:dd/MM/yyyy} | Hình thức {4}",
                _session.DeliverySessionId, _session.SiteCode, _session.CustomerNo, _session.SessionDate, _session.DeliveryMode);
            itemTab.Controls.Add(_lines);
            itemTab.Controls.Add(_sessionSummary);

            var top = new Panel { Dock = DockStyle.Top, Height = 112, Padding = new Padding(8) };
            top.Controls.Add(new Label { Text = "Quét tem:", Left = 8, Top = 12, Width = 85 });
            _scan.Left = 95; _scan.Top = 8; _scan.Width = 520; _scan.Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right;
            top.Controls.Add(_scan);
            top.Controls.Add(new Label { Text = "Tem FCC:", Left = 8, Top = 42, Width = 85 });
            _fcc.Left = 95; _fcc.Top = 38; _fcc.Width = 520; _fcc.Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right;
            top.Controls.Add(_fcc);
            top.Controls.Add(new Label { Text = "Tem khách:", Left = 8, Top = 72, Width = 85 });
            _customer.Left = 95; _customer.Top = 68; _customer.Width = 520; _customer.Anchor = AnchorStyles.Left | AnchorStyles.Top | AnchorStyles.Right;
            top.Controls.Add(_customer);
            top.Controls.Add(new Label { Text = "SL quét:", Left = 630, Top = 12, Width = 70 });
            _qty.Left = 700; _qty.Top = 8; _qty.Width = 100;
            top.Controls.Add(_qty);
            top.Controls.Add(new Label { Text = "(trống = theo tem)", Left = 810, Top = 12, Width = 160 });
            _scanActionButton = new Button { Text = "Phân bổ cặp tem", Left = 630, Top = 36, Width = 190, Height = 28 };
            _scanActionButton.Click += (s0, e0) => TryPair(); top.Controls.Add(_scanActionButton);
            _clearPendingButton = new Button { Text = "Xóa tem chờ", Left = 630, Top = 68, Width = 190, Height = 28 };
            _clearPendingButton.Click += (s0, e0) => { ClearPending(); _status.Text = "Đã xóa tem đang chờ."; _scan.Focus(); }; top.Controls.Add(_clearPendingButton);
            var chooseLine = new Button { Text = "Chọn dòng giao", Left = 830, Top = 36, Width = 150, Height = 28 };
            chooseLine.Click += (s0, e0) => _tabs.SelectedTab = itemTab;
            top.Controls.Add(chooseLine);
            scanTab.Controls.Add(top);
            scanTab.Controls.Add(new Label
            {
                Text = "Chọn dòng hàng ở tab “Mã hàng cần giao”, sau đó quét tem FCC và tem khách bằng cùng một ô; thứ tự quét không quan trọng.",
                Dock = DockStyle.Bottom, Height = 42, Padding = new Padding(10)
            });

            ConfigureReadOnlyGrid(_scans);
            ConfigureReadOnlyGrid(_lots);
            var allocationSplit = new SplitContainer { Dock = DockStyle.Fill, Orientation = Orientation.Horizontal, SplitterDistance = 260 };
            var scansPanel = new Panel { Dock = DockStyle.Fill };
            scansPanel.Controls.Add(_scans);
            scansPanel.Controls.Add(new Label { Text = "Các cặp tem đã phân bổ", Dock = DockStyle.Top, Height = 26, Padding = new Padding(6) });
            var lotsPanel = new Panel { Dock = DockStyle.Fill };
            lotsPanel.Controls.Add(_lots);
            lotsPanel.Controls.Add(new Label { Text = "Tổng hợp LOT được chọn", Dock = DockStyle.Top, Height = 26, Padding = new Padding(6) });
            allocationSplit.Panel1.Controls.Add(scansPanel);
            allocationSplit.Panel2.Controls.Add(lotsPanel);
            allocationTab.Controls.Add(allocationSplit);

            _preflightSummary.Dock = DockStyle.Top;
            _preflightSummary.Height = 42;
            _preflightSummary.Padding = new Padding(10);
            _preflightSummary.Text = "Chưa chạy kiểm tra. Bấm “Kiểm tra lại” để đối soát mã hàng, số lượng, QR, LOT và FIFO.";
            _preflightButton = new Button { Text = "Kiểm tra lại", Dock = DockStyle.Top, Height = 34 };
            _preflightButton.Click += PreflightClick;
            ConfigureReadOnlyGrid(_issues);
            preflightTab.Controls.Add(_issues);
            preflightTab.Controls.Add(_preflightButton);
            preflightTab.Controls.Add(_preflightSummary);

            _confirmSummary.Dock = DockStyle.Top;
            _confirmSummary.Height = 80;
            _confirmSummary.Padding = new Padding(12);
            _confirmSummary.Text = "Chỉ xác nhận sau khi Preflight đạt. Khi xác nhận, hệ thống post ISSUE vào InventoryTransaction và khóa chỉnh sửa phiên.";
            _confirmButton = new Button { Text = "XÁC NHẬN XUẤT KHO / GIAO HÀNG", Width = 250, Height = 42, Left = 12, Top = 95 };
            _confirmButton.Click += ConfirmClick;
            _cancelSessionButton = new Button { Text = "Hủy phiên và giải phóng giữ chỗ", Width = 250, Height = 36, Left = 275, Top = 98 };
            _cancelSessionButton.Click += CancelSessionClick;
            var close = new Button { Text = "Đóng", Width = 100, Height = 36, Left = 540, Top = 98, DialogResult = DialogResult.Cancel };
            confirmTab.Controls.Add(_confirmSummary);
            confirmTab.Controls.Add(_confirmButton);
            confirmTab.Controls.Add(_cancelSessionButton);
            confirmTab.Controls.Add(close);

            ConfigureReadOnlyGrid(_timeline);
            _timelineSummary.Dock = DockStyle.Fill;
            _timelineSummary.Height = 58;
            _timelineSummary.Padding = new Padding(10);
            _timelineSummary.Text = "Lịch sử quét QR, phân bổ FIFO, ghi sổ xuất kho và trạng thái phiên.";
            var refreshTimeline = new Button { Text = "Làm mới lịch sử", Dock = DockStyle.Right, Width = 130 };
            refreshTimeline.Click += (s0, e0) => LoadTimeline();
            var closeTimeline = new Button { Text = "Đóng", Dock = DockStyle.Right, Width = 80 };
            closeTimeline.Click += (s0, e0) => Close();
            var timelineHeader = new Panel { Dock = DockStyle.Top, Height = 58 };
            timelineHeader.Controls.Add(_timelineSummary);
            timelineHeader.Controls.Add(refreshTimeline);
            timelineHeader.Controls.Add(closeTimeline);
            _timelineTab.Controls.Add(_timeline);
            _timelineTab.Controls.Add(timelineHeader);

            _tabs.TabPages.AddRange(new[] { itemTab, scanTab, allocationTab, preflightTab, confirmTab, _timelineTab });
            _status.Dock = DockStyle.Bottom; _status.Height = 44; _status.Padding = new Padding(8);
            _status.Text = "Chọn mã hàng cần giao, quét tem FCC + tem khách, kiểm tra trước khi giao rồi mới xác nhận.";
            Controls.Add(_tabs);
            Controls.Add(_status);
            CancelButton = close;
            _scan.KeyDown += (s0, e0) => { if (e0.KeyCode == Keys.Enter) { e0.SuppressKeyPress = true; ScanInput(); } };
            Shown += (s0, e0) => { ReloadAllocations(); _scan.Focus(); };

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

        /// <summary>Nhận một lần quét từ ô duy nhất: phân loại FCC/khách, giữ tem chờ, đủ cặp thì phân bổ.</summary>
        private void ScanInput()
        {
            string raw = _scan.Text.Trim();
            _scan.Clear();
            if (raw.Length == 0) { _scan.Focus(); return; }
            try
            {
                DeliveryScanClassification c = _service.ClassifyDeliveryScan(raw);
                if (c.Kind == DeliveryScanKind.Unknown)
                    throw new InvalidOperationException(c.Error ?? "Tem không nhận dạng được.");
                bool replaced = _pending.Offer(c.Kind, raw);
                _fcc.Text = _pending.Fcc ?? string.Empty;
                _customer.Text = _pending.Customer ?? string.Empty;
                string label = c.Kind == DeliveryScanKind.Fcc ? "tem FCC" : "tem khách";
                if (!_pending.IsComplete)
                {
                    _status.Text = "Đã nhận " + label + (replaced ? " (thay tem cũ)" : "") + ". Quét tiếp "
                        + (c.Kind == DeliveryScanKind.Fcc ? "tem khách" : "tem FCC") + ".";
                    return;
                }
                TryPair();
            }
            catch (Exception ex) { MessageBox.Show(this, ex.Message, "MES Scan", MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { _scan.Focus(); }
        }

        private void ClearPending() { _pending.Clear(); _fcc.Clear(); _customer.Clear(); }

        private void TryPair()
        {
            try
            {
                if (!_pending.IsComplete)
                    throw new InvalidOperationException(_pending.Fcc == null ? "Chưa quét tem FCC." : "Chưa quét tem khách hàng.");
                decimal? quantity = null;
                if (_qty.Text.Trim().Length > 0)
                {
                    decimal parsed;
                    if (!decimal.TryParse(_qty.Text.Trim(), System.Globalization.NumberStyles.Number, System.Globalization.CultureInfo.CurrentCulture, out parsed)
                        && !decimal.TryParse(_qty.Text.Trim(), System.Globalization.NumberStyles.Number, System.Globalization.CultureInfo.InvariantCulture, out parsed))
                        throw new InvalidOperationException("Scan Qty không hợp lệ.");
                    quantity = parsed;
                }
                DataSet result = _service.ScanDeliverySessionPair(_session, SelectedLineId(), _pending.Fcc, _pending.Customer, quantity,
                    AuthorizationGuard.ActorCode, Environment.MachineName);
                string scanId = result != null && result.Tables.Count > 0 && result.Tables[0].Rows.Count > 0
                    && result.Tables[0].Columns.Contains("DeliveryScanId")
                    ? Convert.ToString(result.Tables[0].Rows[0]["DeliveryScanId"]) : "OK";
                _status.Text = "Tem FCC khớp tem khách, đã phân bổ: " + scanId;
                ClearPending(); _qty.Clear();
                ReloadReadModel();
            }
            catch (Exception ex)
            {
                // Giữ tem chờ nếu lỗi do chưa chọn dòng đơn; lỗi đối chiếu tem thì bỏ cặp để quét lại từ đầu.
                bool needLine = _lines.CurrentRow == null;
                if (!needLine) ClearPending();
                MessageBox.Show(this, ex.Message, "MES Scan", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally { _scan.Focus(); }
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
                _preflightSummary.Text = summary + Environment.NewLine + issues;
                _issues.DataSource = ds != null && ds.Tables.Count > 1 ? ds.Tables[1] : null;
                if (_issues.Columns.Contains("Message")) _issues.Columns["Message"].Width = 620;
                bool canConfirm = ds != null && ds.Tables.Count > 0 && ds.Tables[0].Rows.Count > 0
                    && Convert.ToBoolean(ds.Tables[0].Rows[0]["CanConfirm"]);
                _confirmSummary.Text = canConfirm
                    ? "Preflight đạt. Có thể xác nhận giao hàng. Sau khi post, phiên sẽ chuyển sang trạng thái đã xác nhận."
                    : "Preflight chưa đạt. Xem danh sách lỗi ở tab “Kiểm tra trước khi giao”; chưa được phép xác nhận.";
                _status.Text = summary;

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
                    _tabs.SelectedIndex = 3;
                    return;
                }
                if (MessageBox.Show(this, "Preflight đã đạt. Xác nhận và post ISSUE ledger cho session này?",
                    "MES Confirm", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                DataSet confirmed = _service.ConfirmDeliverySession(_session, AuthorizationGuard.ActorCode);
                _sessionChanged = true;
                SetSessionActionsEnabled(false);
                _status.Text = "Session đã Confirm/Post thành công.";
                LoadTimeline();
                _tabs.SelectedTab = _timelineTab;
                MessageBox.Show(this, "MES session đã xác nhận. Không thực hiện legacy CapNhapKho. Xem tab Lịch sử / truy vết để kiểm tra kết quả.",
                    "MES Confirm", MessageBoxButtons.OK, MessageBoxIcon.Information);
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
                _sessionChanged = true;
                SetSessionActionsEnabled(false);
                LoadTimeline();
                _tabs.SelectedTab = _timelineTab;
                MessageBox.Show(this, _status.Text + " Xem tab Lịch sử / truy vết để kiểm tra.",
                    "MES Hủy phiên", MessageBoxButtons.OK, MessageBoxIcon.Information);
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
            ReloadAllocations();
        }

        private void ReloadAllocations()
        {
            try
            {
                _scans.DataSource = _service.LoadDeliverySessionScanGrid(_session);
                _lots.DataSource = _service.LoadDeliverySessionGhepLot(_session);
                LoadTimeline();
            }
            catch (Exception ex)
            {
                _status.Text = "Không tải được danh sách phân bổ: " + ex.Message;
            }
        }

        private void LoadTimeline()
        {
            try
            {
                DataTable table = _service.LoadDeliverySessionTimeline(_session);
                _timeline.DataSource = table;
                foreach (DataGridViewColumn column in _timeline.Columns) column.Visible = false;
                string[,] columns =
                {
                    { "EventAtUtc", "Thời điểm (UTC)", "145" },
                    { "EventDescription", "Nội dung", "240" },
                    { "ActorCode", "Người thao tác", "120" },
                    { "CustomerPartNo", "Mã hàng khách", "130" },
                    { "FactoryPartNo", "Mã FCC", "130" },
                    { "LotNo", "LOT", "150" },
                    { "Quantity", "Số lượng", "90" },
                    { "LocationNo", "Vị trí", "100" },
                    { "StatusCode", "Trạng thái", "100" },
                    { "QrText", "QR", "180" },
                    { "ReferenceNo", "Mã tham chiếu", "150" }
                };
                int order = 0;
                for (int i = 0; i < columns.GetLength(0); i++)
                {
                    if (!_timeline.Columns.Contains(columns[i, 0])) continue;
                    DataGridViewColumn column = _timeline.Columns[columns[i, 0]];
                    column.Visible = true;
                    column.HeaderText = columns[i, 1];
                    column.Width = int.Parse(columns[i, 2]);
                    column.DisplayIndex = order++;
                }
                if (_timeline.Columns.Contains("EventAtUtc"))
                    _timeline.Columns["EventAtUtc"].DefaultCellStyle.Format = "dd/MM/yyyy HH:mm:ss";
                if (_timeline.Columns.Contains("Quantity"))
                    _timeline.Columns["Quantity"].DefaultCellStyle.Format = "N3";
                _timeline.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.None;
                _timelineSummary.Text = string.Format("Phiếu {0:D} | Site {1} | Khách {2} | Ngày {3:dd/MM/yyyy} | Mode {4} | {5} sự kiện",
                    _session.DeliverySessionId, _session.SiteCode, _session.CustomerNo, _session.SessionDate,
                    _session.DeliveryMode, table.Rows.Count);
            }
            catch (Exception ex)
            {
                _timelineSummary.Text = "Không tải được lịch sử phiên: " + ex.Message;
            }
        }

        private void SetSessionActionsEnabled(bool enabled)
        {
            _scan.Enabled = enabled;
            _qty.Enabled = enabled;
            _scanActionButton.Enabled = enabled;
            _clearPendingButton.Enabled = enabled;
            _preflightButton.Enabled = enabled;
            _confirmButton.Enabled = enabled;
            _cancelSessionButton.Enabled = enabled;
            if (!enabled) ClearPending();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (_sessionChanged) DialogResult = DialogResult.OK;
            base.OnFormClosing(e);
        }

        private static void ConfigureReadOnlyGrid(DataGridView grid)
        {
            grid.Dock = DockStyle.Fill;
            grid.ReadOnly = true;
            grid.AllowUserToAddRows = false;
            grid.AllowUserToDeleteRows = false;
            grid.AllowUserToOrderColumns = true;
            grid.MultiSelect = false;
            grid.SelectionMode = DataGridViewSelectionMode.FullRowSelect;
            grid.AutoGenerateColumns = true;
            grid.RowHeadersVisible = false;
            grid.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.DisplayedCells;
        }
    }
}
