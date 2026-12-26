using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Shared.Common;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.CustomerOrderPart
{
    /// <summary>
    /// Quét tem xuất PART → FG cho MỘT request CORQ. Quét → kiểm tra → hàng chờ → "Xác nhận xuất" mới ghi sổ.
    /// Mỗi dòng chờ giữ một IdempotencyKey cố định: bấm lại sau lỗi mạng không xuất đôi.
    /// FIFO, tồn, khu PART/FG và số lượng còn lại được SQL kiểm tra lại khi ghi.
    /// </summary>
    public sealed class FormCustomerOrderPartIssue : XtraForm
    {
        private readonly CustomerOrderPartService _svc = new CustomerOrderPartService();
        private readonly string _site = AppSettingsSiteContext.Default.SiteCode;
        private readonly long _requestId;
        private readonly DataTable _pending = new DataTable();
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _head = new LabelControl { Dock = DockStyle.Top, Height = 54, AutoSizeMode = LabelAutoSizeMode.None };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 34, AutoSizeMode = LabelAutoSizeMode.None };
        private readonly TextEdit _scan = new TextEdit { Width = 420 };
        private string _partNo = string.Empty;
        private decimal _remaining;

        public FormCustomerOrderPartIssue(long requestId)
        {
            _svc.DemandView(CustomerOrderPartService.IssueFn, _site);
            _requestId = requestId;
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Quét xuất PART → FG theo đơn khách";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1000, 620);
            _pending.Columns.Add("ScanKey", typeof(string)); _pending.Columns.Add("LotNo", typeof(string));
            _pending.Columns.Add("Qty", typeof(decimal)); _pending.Columns.Add("FromSlotId", typeof(int));
            _pending.Columns.Add("MaterialLotId", typeof(long)); _pending.Columns.Add("IdempotencyKey", typeof(string));
            _pending.Columns.Add("Result", typeof(string));
            BuildUi();
            Shown += (s, e) => { LoadHeader(); _scan.Focus(); };
        }

        private void BuildUi()
        {
            _grid.MainView = _view; _grid.ViewCollection.Add(_view);
            _grid.DataSource = _pending;
            _view.OptionsBehavior.Editable = false; _view.OptionsView.ColumnAutoWidth = false;
            _scan.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; OnScan(); } };

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6) };
            var confirm = new SimpleButton { Text = "Xác nhận xuất", Width = 130, Height = 28 };
            var remove = new SimpleButton { Text = "Xóa dòng chọn", Width = 120, Height = 28 };
            confirm.Click += (s, e) => Confirm();
            remove.Click += (s, e) => { int h = _view.FocusedRowHandle; if (h >= 0) _view.DeleteRow(h); };
            bar.Controls.Add(new LabelControl { Text = "Quét tem:", Margin = new Padding(3, 8, 3, 0) });
            bar.Controls.Add(_scan); bar.Controls.Add(confirm); bar.Controls.Add(remove);

            Controls.Add(_grid); Controls.Add(bar); Controls.Add(_head); Controls.Add(_status);
        }

        private void LoadHeader()
        {
            try
            {
                DataTable q = _svc.ListQueue(_site, null, null, null);
                DataRow[] hit = q.Select("RequestId=" + _requestId);
                if (hit.Length == 0) { _head.Text = "Không tìm thấy request #" + _requestId; _remaining = 0; return; }
                DataRow r = hit[0];
                _partNo = Convert.ToString(r["PartNo"]);
                _remaining = Convert.ToDecimal(r["RemainingQty"]);
                _head.Text = "Request " + r["RequestNo"] + "  |  Đơn " + r["OrderNo"] + "  |  Khách " + r["CustomerNo"]
                    + "\r\nMã tồn " + _partNo + " (mã KH " + r["CustomerPartNo"] + ")  |  Yêu cầu " + Convert.ToDecimal(r["RequestedQty"]).ToString("N3")
                    + "  |  Đã xuất " + Convert.ToDecimal(r["IssuedQty"]).ToString("N3") + "  |  Còn lại " + _remaining.ToString("N3")
                    + "  |  Trạng thái " + r["Status"];
            }
            catch (Exception ex) { _status.Text = "Không tải được request: " + ex.GetBaseException().Message; }
        }

        private decimal PendingQty()
        {
            decimal sum = 0M;
            foreach (DataRow r in _pending.Rows) sum += Convert.ToDecimal(r["Qty"]);
            return sum;
        }

        private int SeqOfScan(string key)
        {
            for (int i = 0; i < _pending.Rows.Count; i++)
                if (string.Equals(Convert.ToString(_pending.Rows[i]["ScanKey"]), key, StringComparison.OrdinalIgnoreCase)) return i + 1;
            return 0;
        }

        private void OnScan()
        {
            string raw = _scan.Text; _scan.Text = string.Empty;
            if (string.IsNullOrWhiteSpace(raw)) return;
            try
            {
                CorqScanResult res = CustomerOrderPartIssueScanValidator.Evaluate(raw, _partNo, _remaining,
                    lot => _svc.GetScannedLot(_site, lot), SeqOfScan, PendingQty(),
                    qr => _svc.ResolveScannedHandlingUnit(_site, qr));
                if (!res.IsAccepted)
                {
                    _status.Appearance.ForeColor = Color.Firebrick; _status.Text = "✖ " + res.Message; return;
                }
                foreach (CorqScanAllocation allocation in res.Allocations)
                    _pending.Rows.Add(res.ScanKey, allocation.LotNo, allocation.Quantity, allocation.FromSlotId, allocation.MaterialLotId,
                        "CORQ-ISSUE:" + _requestId + ":" + Guid.NewGuid().ToString("N"), string.Empty);
                _status.Appearance.ForeColor = res.Status == CorqScanStatus.Warn ? Color.DarkOrange : Color.ForestGreen;
                _status.Text = (res.Status == CorqScanStatus.Warn ? "⚠ " : "✔ ") + res.Message;
                _view.BestFitColumns();
            }
            catch (Exception ex) { _status.Appearance.ForeColor = Color.Firebrick; _status.Text = "✖ " + ex.GetBaseException().Message; }
            finally { _scan.Focus(); }
        }

        private void Confirm()
        {
            if (_pending.Rows.Count == 0) { _status.Text = "Chưa có tem nào trong hàng chờ."; return; }
            int ok = _pending.Rows.Count;
            var lines = new System.Collections.Generic.List<object>();
            foreach (DataRow r in _pending.Rows)
            {
                string scanKey = Convert.ToString(r["ScanKey"]);
                long huId;
                lines.Add(new
                {
                    MaterialLotId = Convert.ToInt64(r["MaterialLotId"]),
                    FromSlotId = Convert.ToInt32(r["FromSlotId"]),
                    Quantity = Convert.ToDecimal(r["Qty"]),
                    IdempotencyKey = Convert.ToString(r["IdempotencyKey"]),
                    HandlingUnitId = scanKey.StartsWith("HU:", StringComparison.Ordinal) && long.TryParse(scanKey.Substring(3), out huId)
                        ? (long?)huId : null
                });
            }
            try
            {
                _svc.IssueBatch(_site, _requestId, Newtonsoft.Json.JsonConvert.SerializeObject(lines));
                _pending.Rows.Clear();
            }
            catch (Exception ex)
            {
                _status.Appearance.ForeColor = Color.Firebrick;
                _status.Text = "Chưa xuất dòng nào: " + ex.GetBaseException().Message + " (bấm lại để thử, không xuất đôi).";
                LoadHeader(); return;
            }
            LoadHeader();
            _status.Appearance.ForeColor = Color.ForestGreen;
            _status.Text = "Đã xuất " + ok + " tem PART → FG; hàng đang chuyển, chờ kho FG xác nhận nhận."
                + (CustomerOrderPartSettings.IfsOutboxEnabled ? " Event IFS MOVE đã vào outbox, worker sẽ gửi." : string.Empty);
        }
    }
}
