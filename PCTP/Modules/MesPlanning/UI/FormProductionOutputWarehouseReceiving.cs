using System;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Warehouse scan-and-confirm UI for one production output pallet/carton receipt.</summary>
    public sealed class FormProductionOutputWarehouseReceiving : XtraForm
    {
        private readonly string _siteCode;
        private readonly ProductionOutputReceivingService _service;
        private readonly TextEdit _voucherQr = new TextEdit { Width = 440 };
        private readonly TextEdit _cartonQr = new TextEdit { Width = 440 };
        private readonly TextEdit _receiveQty = new TextEdit { Width = 130, Text = "0" };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 42 };
        private string _attemptKey;
        private readonly GridControl _pending = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _pendingView = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _cartons = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _cartonView = FvnGridLocalizer.Attach(new GridView());
        private readonly LabelControl _progress = new LabelControl { Dock = DockStyle.Top, AutoSizeMode = LabelAutoSizeMode.Vertical };

        private string Actor
        {
            get
            {
                var user = UserSession.Current;
                return user == null ? Environment.UserName : (user.UserName ?? user.DisplayName ?? Environment.UserName);
            }
        }

        public FormProductionOutputWarehouseReceiving(string siteCode)
        {
            if (string.IsNullOrWhiteSpace(siteCode))
                throw new ArgumentException("SiteCode is required.", nameof(siteCode));
            var session = AuthorizationGuard.Demand("WAREHOUSE.RECEIPT", "VIEW");
            _siteCode = siteCode.Trim().ToUpperInvariant();
            var warehouseScope = session.ResolveScopeValues("WAREHOUSE.RECEIPT", "WAREHOUSE", _siteCode);
            if (!warehouseScope.Unrestricted && warehouseScope.Values.Count == 0)
                throw new UnauthorizedAccessException("Tài khoản chưa được cấp phạm vi kho FG tại Site " + _siteCode + ".");
            _service = new ProductionOutputReceivingService(_siteCode);

            Text = "NHẬN KHO THÀNH PHẨM – QUÉT PALLET / CARTON – " + _siteCode;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(860, 680);
            MinimumSize = new Size(760, 560);

            BuildUi();
            LoadPendingVouchers();
            FormClosed += (s, e) => _service.Dispose();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(18),
                ColumnCount = 2,
                RowCount = 5
            };
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 175));
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 62));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 46));
            root.RowCount = 6;
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            AddField(root, 0, "QR phiếu Pallet", _voucherQr);
            AddField(root, 1, "QR thùng / Carton", _cartonQr);
            AddField(root, 2, "Số lượng thực nhận", _receiveQty);

            _voucherQr.Properties.NullValuePrompt = "Quét FVN-PALLET:... (QR phiếu hoặc Pallet)";
            _cartonQr.Properties.NullValuePrompt = "Quét FVN-HU:... (QR thùng đã seal)";
            _receiveQty.Properties.NullValuePrompt = "Số lượng PCS";
            _voucherQr.EditValueChanged += (s, e) => _attemptKey = null;
            _cartonQr.EditValueChanged += (s, e) => _attemptKey = null;
            _receiveQty.EditValueChanged += (s, e) => _attemptKey = null;
            _voucherQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.Handled = true;
                try
                {
                    DataTable pair = _service.ResolveScan(_voucherQr.Text);
                    if (pair.Rows.Count == 1)
                    {
                        _voucherQr.Text = Convert.ToString(pair.Rows[0]["VoucherQr"]);
                        _cartonQr.Text = Convert.ToString(pair.Rows[0]["CartonQr"]);
                    }
                }
                catch (Exception ex) { _status.Text = ex.Message; }
                LoadCartons();
                if (string.IsNullOrWhiteSpace(_cartonQr.Text)) _cartonQr.Focus(); else _receiveQty.Focus();
            };
            _cartonQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter) { _receiveQty.Focus(); e.Handled = true; }
            };
            _receiveQty.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter) { ConfirmReceipt(); e.Handled = true; }
            };

            var confirm = new SimpleButton { Text = "XÁC NHẬN NHẬN KHO / MOVE WIP → FG", Dock = DockStyle.Fill, Height = 42 };
            confirm.Click += (s, e) => ConfirmReceipt();
            root.Controls.Add(confirm, 1, 3);
            _status.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _status.Text = "Quét QR phiếu/Pallet và QR thùng đã SEALED. Nhập số lượng thực nhận; có thể nhận từng phần.";
            root.Controls.Add(_status, 0, 4);
            root.SetColumnSpan(_status, 2);
            // Queue grid: the service returns only vouchers whose destination Location is
            // inside the signed-in user's WAREHOUSE scope. Selecting a row loads its cartons.
            _pending.MainView = _pendingView;
            _pending.ViewCollection.Add(_pendingView);
            _pendingView.OptionsBehavior.Editable = false;
            _pendingView.OptionsView.ShowGroupPanel = false;
            _pendingView.OptionsSelection.EnableAppearanceFocusedCell = false;
            _pendingView.DoubleClick += (s, e) => SelectPendingVoucher();

            _cartons.MainView = _cartonView;
            _cartons.ViewCollection.Add(_cartonView);
            _cartonView.OptionsBehavior.Editable = false;
            _cartonView.OptionsView.ShowGroupPanel = false;

            var split = new SplitContainer
            {
                Dock = DockStyle.Fill,
                Size = new Size(800, 500),
                Orientation = Orientation.Horizontal,
                SplitterDistance = 205,
                Panel1MinSize = 110,
                Panel2MinSize = 180
            };
            var pendingPanel = new Panel { Dock = DockStyle.Fill };
            var pendingToolbar = new Panel { Dock = DockStyle.Top, Height = 30 };
            var pendingTitle = new LabelControl
            {
                Text = "PHIẾU SẢN XUẤT ĐÃ BÀN GIAO – CHỜ KHO CỦA BẠN TIẾP NHẬN",
                Dock = DockStyle.Fill
            };
            var refreshPending = new SimpleButton { Text = "Làm mới", Dock = DockStyle.Right, Width = 90 };
            refreshPending.Click += (s, e) => LoadPendingVouchers();
            pendingToolbar.Controls.Add(pendingTitle);
            pendingToolbar.Controls.Add(refreshPending);
            pendingPanel.Controls.Add(_pending);
            pendingPanel.Controls.Add(pendingToolbar);
            split.Panel1.Controls.Add(pendingPanel);

            var cartonPanel = new Panel { Dock = DockStyle.Fill };
            cartonPanel.Controls.Add(_cartons);
            cartonPanel.Controls.Add(_progress);
            split.Panel2.Controls.Add(cartonPanel);
            root.Controls.Add(split, 0, 5);
            root.SetColumnSpan(split, 2);
            Controls.Add(root);
        }

        private void LoadPendingVouchers()
        {
            try
            {
                DataTable queue = _service.GetPendingVouchers();
                _pending.DataSource = queue;
                _pendingView.PopulateColumns();
                ConfigurePendingColumns();
            }
            catch (Exception ex)
            {
                _status.Text = "Không tải được phiếu chờ nhập theo quyền kho: " + ex.Message;
            }
        }

        private void ConfigurePendingColumns()
        {
            string[] preferred =
            {
                "Phiếu", "LOT", "Mã SP", "Khách hàng", "Kho nhận",
                "SL bàn giao", "SL đã nhập", "SL còn thiếu", "Số Pallet", "Số Carton", "Thời điểm bàn giao"
            };
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in _pendingView.Columns)
                column.Visible = false;
            int index = 0;
            foreach (string field in preferred)
            {
                var column = _pendingView.Columns[field];
                if (column == null) continue;
                column.Visible = true;
                column.VisibleIndex = index++;
            }
            _pendingView.BestFitColumns();
        }

        private void SelectPendingVoucher()
        {
            DataRow row = _pendingView.GetFocusedDataRow();
            if (row == null || !row.Table.Columns.Contains("VoucherQrPayload")) return;
            _voucherQr.Text = Convert.ToString(row["VoucherQrPayload"]);
            _cartonQr.EditValue = null;
            LoadCartons();
            _cartonQr.Focus();
        }

        private void LoadCartons()
        {
            if (string.IsNullOrWhiteSpace(_voucherQr.Text)) return;
            try
            {
                DataTable cartons = _service.GetCartons(_voucherQr.Text);
                _cartons.DataSource = cartons;
                _cartonView.PopulateColumns();
                int done = 0;
                decimal missing = 0;
                foreach (DataRow row in cartons.Rows)
                {
                    decimal left = Convert.ToDecimal(row["Còn thiếu"]);
                    if (left == 0) done++;
                    missing += left;
                }
                _progress.Text = "Đã nhận đủ " + done + " / " + cartons.Rows.Count + " thùng – còn thiếu " +
                    (cartons.Rows.Count - done) + " thùng (" + missing.ToString("N0") + " PCS).";
                ShowVoucherHeader(cartons);
            }
            catch (Exception ex)
            {
                _progress.Text = "Không tải được danh sách thùng: " + ex.Message;
            }
        }

        /// <summary>Đưa thông tin chung của phiếu (migration 256) lên đầu danh sách, ẩn các cột lặp lại.</summary>
        private void ShowVoucherHeader(DataTable cartons)
        {
            if (cartons.Rows.Count == 0 || !cartons.Columns.Contains("Đã bàn giao")) return;
            DataRow first = cartons.Rows[0];
            _progress.Text = "Phiếu " + first["Phiếu"] + " | Khách: " + first["Khách hàng"] + " | Part: " + first["Part"] +
                " | Kho nhận: " + first["Kho nhận"] + " | " +
                (Convert.ToBoolean(first["Đã bàn giao"]) ? "Đã bàn giao" : "CHƯA BÀN GIAO - chưa thể nhận") +
                Environment.NewLine + _progress.Text;
            foreach (string name in new[] { "Phiếu", "Khách hàng", "Part", "Kho nhận", "Đã bàn giao" })
                if (_cartonView.Columns[name] != null) _cartonView.Columns[name].Visible = false;
        }

        private static void AddField(TableLayoutPanel panel, int row, string caption, Control editor)
        {
            panel.Controls.Add(new LabelControl
            {
                Text = caption,
                Dock = DockStyle.Fill,
                Appearance = { TextOptions = { VAlignment = DevExpress.Utils.VertAlignment.Center } }
            }, 0, row);
            editor.Dock = DockStyle.Fill;
            panel.Controls.Add(editor, 1, row);
        }

        private void ConfirmReceipt()
        {
            decimal qty;
            if (!decimal.TryParse(_receiveQty.Text, NumberStyles.Number, CultureInfo.CurrentCulture, out qty)
                || qty <= 0 || qty != decimal.Truncate(qty))
            {
                XtraMessageBox.Show(this, "Số lượng thực nhận phải là số nguyên dương.", "Số lượng không hợp lệ",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (string.IsNullOrWhiteSpace(_voucherQr.Text) || string.IsNullOrWhiteSpace(_cartonQr.Text))
            {
                XtraMessageBox.Show(this, "Cần quét đủ QR phiếu/Pallet và QR thùng.", "Thiếu QR",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            if (string.IsNullOrWhiteSpace(_attemptKey))
                _attemptKey = Guid.NewGuid().ToString("N");

            try
            {
                DataTable result = _service.Receive(_voucherQr.Text.Trim(), _cartonQr.Text.Trim(),
                    qty, Actor, _attemptKey);
                if (result.Rows.Count == 0)
                    throw new InvalidOperationException("Không nhận được kết quả xác nhận từ máy chủ.");

                DataRow row = result.Rows[0];
                bool alreadyPosted = result.Columns.Contains("AlreadyPosted")
                    && row["AlreadyPosted"] != DBNull.Value && Convert.ToBoolean(row["AlreadyPosted"]);
                if (alreadyPosted)
                {
                    _status.Text = "Yêu cầu này đã POSTED trước đó. Không ghi MOVE lần hai. ReceiptId: "
                        + Convert.ToString(row["ReceiptId"]) + " – InventoryTransactionId: "
                        + Convert.ToString(row["InventoryTransactionId"]);
                }
                else
                {
                    _status.Text = "Đã nhận kho thành công. ReceiptId: " + Convert.ToString(row["ReceiptId"])
                        + " – Phiếu: " + Convert.ToString(row["VoucherNo"])
                        + " – Part: " + Convert.ToString(row["PartNo"])
                        + " – InventoryTransactionId: " + Convert.ToString(row["InventoryTransactionId"])
                        + " – Còn lại thùng: " + Convert.ToString(row["CartonRemainingQty"])
                        + " – Còn lại dòng: " + Convert.ToString(row["LineRemainingQty"]);
                }

                _attemptKey = null;
                LoadCartons();
                LoadPendingVouchers();
                _cartonQr.EditValue = null;
                _receiveQty.Text = "0";
                _cartonQr.Focus();
            }
            catch (Exception ex)
            {
                // Keep the same attempt key so a retry after an uncertain client response cannot post twice.
                XtraMessageBox.Show(this, ex.Message, "Không xác nhận được nhận kho",
                    MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }
    }
}
