using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Shared.Common;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.CustomerOrderPart
{
    /// <summary>Danh sách yêu cầu xuất PART theo đơn khách (CORQ), đối soát giao hàng và trạng thái gửi IFS.</summary>
    public sealed class FormCustomerOrderPartQueue : XtraForm
    {
        private readonly CustomerOrderPartService _svc = new CustomerOrderPartService();
        private readonly string _site = AppSettingsSiteContext.Default.SiteCode;
        private readonly GridControl _gridQueue = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _viewQueue;
        private readonly GridControl _gridRecon = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _viewRecon;
        private readonly GridControl _gridOutbox = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _viewOutbox;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private readonly bool _ifsEnabled = CustomerOrderPartSettings.IfsOutboxEnabled;
        private readonly ComboBoxEdit _statusFilter = new ComboBoxEdit { Width = 130 };
        private readonly TextEdit _customer = new TextEdit { Width = 110 };
        private readonly TextEdit _part = new TextEdit { Width = 150 };

        public FormCustomerOrderPartQueue()
        {
            _svc.DemandView(CustomerOrderPartService.QueueFn, _site);
            _viewQueue = FvnGridLocalizer.Attach(new GridView(_gridQueue));
            _viewRecon = FvnGridLocalizer.Attach(new GridView(_gridRecon));
            _viewOutbox = FvnGridLocalizer.Attach(new GridView(_gridOutbox));
            Text = "Yêu cầu xuất PART theo đơn khách (CORQ)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1300, 700);
            BuildUi();
            Shown += (s, e) => ReloadAll();
        }

        private static void Setup(GridControl g, GridView v)
        {
            g.MainView = v; g.ViewCollection.Add(v);
            v.OptionsBehavior.Editable = false; v.OptionsView.ShowAutoFilterRow = true; v.OptionsView.ColumnAutoWidth = false;
        }

        private void BuildUi()
        {
            Setup(_gridQueue, _viewQueue); Setup(_gridRecon, _viewRecon);
            if (_ifsEnabled) Setup(_gridOutbox, _viewOutbox);
            _statusFilter.Properties.Items.AddRange(new object[] { "(Tất cả)", "REQUESTED", "PARTIAL", "ISSUED", "CANCELLED" });
            _statusFilter.SelectedIndex = 0;
            _viewQueue.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                if (_ifsEnabled)
                {
                    object dead = _viewQueue.GetRowCellValue(e.RowHandle, "IfsDeadCount");
                    if (dead != null && dead != DBNull.Value && Convert.ToInt32(dead) > 0) { e.Appearance.BackColor = Color.FromArgb(255, 220, 220); return; }
                }
                object hold = _viewQueue.GetRowCellValue(e.RowHandle, "ImportHoldCode");
                if (hold != null && hold != DBNull.Value) e.Appearance.BackColor = Color.FromArgb(255, 232, 176);   // bị giữ: dòng đơn không còn hợp lệ
            };

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6) };
            var reload = new SimpleButton { Text = "Tải lại", Width = 80, Height = 28 };
            var issue = new SimpleButton { Text = "Quét xuất PART → FG", Width = 150, Height = 28 };
            var cancel = new SimpleButton { Text = "Hủy request", Width = 100, Height = 28 };
            var requeue = new SimpleButton { Text = "Gửi lại IFS (DEAD)", Width = 140, Height = 28 };
            reload.Click += (s, e) => ReloadAll();
            issue.Click += (s, e) => OpenIssue();
            cancel.Click += (s, e) => CancelSelected();
            requeue.Click += (s, e) => RequeueSelected();
            bar.Controls.Add(new LabelControl { Text = "Trạng thái:", Margin = new Padding(3, 8, 3, 0) });
            bar.Controls.Add(_statusFilter);
            bar.Controls.Add(new LabelControl { Text = "Khách:", Margin = new Padding(8, 8, 3, 0) });
            bar.Controls.Add(_customer);
            bar.Controls.Add(new LabelControl { Text = "Mã tồn:", Margin = new Padding(8, 8, 3, 0) });
            bar.Controls.Add(_part);
            bar.Controls.Add(reload); bar.Controls.Add(issue); bar.Controls.Add(cancel);
            if (_ifsEnabled) bar.Controls.Add(requeue);

            var tabs = new XtraTabControl { Dock = DockStyle.Fill };
            var p1 = tabs.TabPages.Add("Yêu cầu xuất"); p1.Controls.Add(_gridQueue);
            var p2 = tabs.TabPages.Add("Đối soát giao hàng"); p2.Controls.Add(_gridRecon);
            if (_ifsEnabled) { var p3 = tabs.TabPages.Add("Outbox IFS"); p3.Controls.Add(_gridOutbox); }

            Controls.Add(tabs); Controls.Add(bar); Controls.Add(_status);
        }

        private void ReloadAll()
        {
            try
            {
                string st = Convert.ToString(_statusFilter.SelectedItem); if (st == "(Tất cả)") st = null;
                DataTable q = _svc.ListQueue(_site, st, _customer.Text, _part.Text);
                _gridQueue.DataSource = q;
                Cap(_viewQueue, "RequestNo", "Số yêu cầu"); Cap(_viewQueue, "CustomerNo", "Khách"); Cap(_viewQueue, "OrderNo", "Số đơn");
                Cap(_viewQueue, "CustomerPartNo", "Mã KH"); Cap(_viewQueue, "PartNo", "Mã tồn"); Cap(_viewQueue, "RequestedQty", "SL yêu cầu");
                Cap(_viewQueue, "IssuedQty", "Đã xuất"); Cap(_viewQueue, "RemainingQty", "Còn lại"); Cap(_viewQueue, "Status", "Trạng thái");
                Cap(_viewQueue, "DestinationSlotId", "SlotId FG"); Cap(_viewQueue, "IfsOpenCount", "IFS chờ"); Cap(_viewQueue, "IfsDeadCount", "IFS lỗi (DEAD)");
                Cap(_viewQueue, "IfsAckCount", "IFS đã nhận"); Cap(_viewQueue, "CreatedAtUtc", "Tạo lúc (UTC)"); Cap(_viewQueue, "LastIssuedAtUtc", "Xuất gần nhất");
                Cap(_viewQueue, "ImportHoldCode", "BỊ GIỮ (mã lỗi)"); Cap(_viewQueue, "ImportHoldMessage", "Lý do giữ");
                _viewQueue.BestFitColumns();

                DataTable r = _svc.ListReconciliation(_site);
                _gridRecon.DataSource = r;
                Cap(_viewRecon, "RequestNo", "Số yêu cầu"); Cap(_viewRecon, "StockPartNo", "Mã tồn"); Cap(_viewRecon, "RequestedQty", "SL yêu cầu");
                Cap(_viewRecon, "IssuedPartQty", "Đã xuất PART"); Cap(_viewRecon, "DeliveredQty", "Đã giao khách"); Cap(_viewRecon, "AwaitingDeliveryQty", "Chờ giao");
                Cap(_viewRecon, "CurrentFgQty", "Tồn FG hiện tại"); Cap(_viewRecon, "FgDifferenceQty", "Chênh lệch"); Cap(_viewRecon, "RequestStatus", "Trạng thái");
                Cap(_viewRecon, "InTransitQty", "Đang chuyển"); Cap(_viewRecon, "ReceivedQty", "FG đã nhận"); Cap(_viewRecon, "ReturnedQty", "Đã trả về PART");
                if (r.Columns.Contains("FulfilmentStatus"))
                {
                    if (!r.Columns.Contains("FulfilmentText")) r.Columns.Add("FulfilmentText", typeof(string));
                    foreach (DataRow fr in r.Rows) fr["FulfilmentText"] = CustomerOrderPartUi.FulfilmentLabel(Convert.ToString(fr["FulfilmentStatus"]));
                    Cap(_viewRecon, "FulfilmentText", "Tiến độ");
                    if (_viewRecon.Columns["FulfilmentStatus"] != null) _viewRecon.Columns["FulfilmentStatus"].Visible = false;
                    if (_viewRecon.Columns["FulfilmentText"] != null) _viewRecon.Columns["FulfilmentText"].VisibleIndex = 0;
                }
                else _status.Text = "Chưa có cột Tiến độ: áp dụng migration 274.";
                _viewRecon.BestFitColumns();

                if (_ifsEnabled)
                {
                    try
                    {
                        _gridOutbox.DataSource = _svc.ListOutbox(_site, null);
                        _viewOutbox.BestFitColumns();
                    }
                    catch (Exception ex) { _gridOutbox.DataSource = null; _status.Text = "Outbox IFS: " + ex.GetBaseException().Message; return; }
                }

                if (r.Columns.Contains("FulfilmentStatus"))
                    _status.Text = q.Rows.Count + " yêu cầu. " + (_ifsEnabled ? "Dòng đỏ = có event IFS lỗi (DEAD). " : "Đồng bộ IFS đang tắt. ")
                        + "Số đã giao phân bổ theo LOT + vị trí FG (không phải khóa liên kết).";
            }
            catch (Exception ex) { _status.Text = "Không tải được dữ liệu: " + ex.GetBaseException().Message; }
        }

        private long SelectedRequestId()
        {
            DataRow row = _viewQueue.GetFocusedDataRow();
            return row == null ? 0 : Convert.ToInt64(row["RequestId"]);
        }

        private void OpenIssue()
        {
            long id = SelectedRequestId();
            if (id <= 0) { _status.Text = "Chọn một yêu cầu trước."; return; }
            using (var f = new FormCustomerOrderPartIssue(id)) f.ShowDialog(this);
            ReloadAll();
        }

        private void CancelSelected()
        {
            try
            {
                long id = SelectedRequestId();
                if (id <= 0) { _status.Text = "Chọn một yêu cầu trước."; return; }
                string reason = XtraInputBox.Show("Lý do hủy request (bắt buộc). Chỉ hủy được request chưa xuất:", "Hủy request", string.Empty);
                if (string.IsNullOrWhiteSpace(reason)) return;
                _svc.Cancel(_site, id, reason.Trim());
                ReloadAll();
            }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void RequeueSelected()
        {
            try
            {
                DataRow row = _viewOutbox.GetFocusedDataRow();
                if (row == null) { _status.Text = "Mở tab Outbox IFS và chọn một event DEAD."; return; }
                if (XtraMessageBox.Show(this, "Kiểm tra trong IFS rằng event này CHƯA được ghi trước khi gửi lại. Tiếp tục?", Text,
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                _svc.RequeueOutbox(_site, Convert.ToInt64(row["OutboxId"]));
                ReloadAll();
            }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private static void Cap(GridView v, string column, string caption) { if (v.Columns[column] != null) v.Columns[column].Caption = caption; }
    }
}
