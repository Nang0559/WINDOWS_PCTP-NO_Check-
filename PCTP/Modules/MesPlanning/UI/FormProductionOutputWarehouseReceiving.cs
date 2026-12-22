using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Single-scan FG receiving: scan a pallet QR or a standalone carton QR, then receive the matching HU cartons.
    /// Tab 1 lists pending production packages in the user's FG warehouse scope; the scanned QR must
    /// match one of them (row highlighted "đang nhập"), is received automatically and the order is closed
    /// (leaves tab 1) once fully received. Tab 2 lists the carton HUs resolved from the scanned QR.
    /// Individual carton QR scans and manual carton quantities are intentionally not part of this UI.
    /// </summary>
    public sealed class FormProductionOutputWarehouseReceiving : XtraForm
    {
        private readonly string _siteCode;
        private readonly ProductionOutputReceivingService _service;
        private readonly TextEdit _handlingUnitQr = new TextEdit { Dock = DockStyle.Fill };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 52 };
        private readonly LabelControl _progress = new LabelControl { Dock = DockStyle.Top, Height = 48 };
        private readonly SimpleButton _receive = new SimpleButton { Text = "NHẬN PALLET / THÙNG HU", Width = 250, Height = 38 };
        private readonly CheckBox _useA0 = new CheckBox { Text = "Nhập vào A0 (mặc định)", Checked = true, AutoSize = true };
        private readonly System.Windows.Forms.ComboBox _rackSlot = new System.Windows.Forms.ComboBox { DropDownStyle = System.Windows.Forms.ComboBoxStyle.DropDownList, Width = 360, Enabled = false };
        private int? _a0SlotId;
        private readonly GridControl _cartons = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _cartonView = FvnGridLocalizer.Attach(new GridView());
        private string _attemptKey;
        private readonly bool _canConfirm;
        private readonly XtraTabControl _tabs = new XtraTabControl { Dock = DockStyle.Fill };
        private readonly XtraTabPage _tabPending = new XtraTabPage { Text = "1. Lệnh chờ nhập" };
        private readonly XtraTabPage _tabHu = new XtraTabPage { Text = "2. Tem HU theo QR" };
        private readonly GridControl _pending = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _pendingView = FvnGridLocalizer.Attach(new GridView());
        private readonly CheckBox _autoReceive = new CheckBox { Text = "Tự động nhập khi quét QR", Checked = true, AutoSize = true };
        private string _activeVoucherNo;
        private bool _busy;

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
            _canConfirm = session.HasPermission("WAREHOUSE.RECEIPT", "CONFIRM");
            _siteCode = siteCode.Trim().ToUpperInvariant();
            var warehouseScope = session.ResolveScopeValues("WAREHOUSE.RECEIPT", "WAREHOUSE", _siteCode);
            if (!warehouseScope.Unrestricted && warehouseScope.Values.Count == 0)
                throw new UnauthorizedAccessException("Tài khoản chưa được cấp phạm vi kho FG tại Site " + _siteCode + ".");
            _service = new ProductionOutputReceivingService(_siteCode);

            Text = "NHẬN KHO THÀNH PHẨM – QUÉT TEM PALLET HOẶC THÙNG – " + _siteCode;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(980, 700);
            MinimumSize = new Size(820, 560);

            BuildUi();
            _receive.Enabled = false;
            Load += (s, e) => { RefreshPending(); _handlingUnitQr.Focus(); };
            FormClosed += (s, e) => _service.Dispose();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(16),
                ColumnCount = 2,
                RowCount = 5
            };
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 180));
            root.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 70));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 44));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            root.Controls.Add(new LabelControl
            {
                Text = "QR PALLET / THÙNG",
                Dock = DockStyle.Fill,
                Appearance = { Font = new Font("Tahoma", 10F, FontStyle.Bold), TextOptions = { VAlignment = DevExpress.Utils.VertAlignment.Center } }
            }, 0, 0);
            _handlingUnitQr.Properties.NullValuePrompt = "Quét QR pallet hoặc QR thùng FVN v3...";
            _handlingUnitQr.Properties.Appearance.Font = new Font("Tahoma", 12F, FontStyle.Bold);
            _handlingUnitQr.Dock = DockStyle.Fill;
            _handlingUnitQr.EditValueChanged += (s, e) =>
            {
                _attemptKey = null;
                _cartons.DataSource = null;
                _rackSlot.DataSource = null;
                _a0SlotId = null;
                _useA0.Checked = true;
                _activeVoucherNo = null;
                _pendingView.RefreshData();
                _tabHu.Text = "2. Tem HU theo QR";
                _progress.Text = "Quét QR pallet hoặc QR thùng carton để xem HU cần nhận.";
            };
            _handlingUnitQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.Handled = true;
                LoadHandlingUnit();
            };
            root.Controls.Add(_handlingUnitQr, 1, 0);

            var instruction = new LabelControl
            {
                Text = "Quét QR pallet để nhận các thùng con, hoặc quét trực tiếp QR thùng khi dòng hàng không đóng pallet.",
                Dock = DockStyle.Fill,
                Appearance = { ForeColor = Color.DarkGreen, Font = new Font("Tahoma", 9.5F, FontStyle.Bold), TextOptions = { WordWrap = DevExpress.Utils.WordWrap.Wrap, VAlignment = DevExpress.Utils.VertAlignment.Center } }
            };
            root.Controls.Add(instruction, 0, 1);
            root.SetColumnSpan(instruction, 2);

            var toolbar = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.LeftToRight, WrapContents = false };
            var load = new SimpleButton { Text = "Kiểm tra QR", Width = 150, Height = 36 };
            load.Click += (s, e) => LoadHandlingUnit();
            _receive.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            _receive.Appearance.ForeColor = Color.DarkGreen;
            _receive.Click += (s, e) => ConfirmHandlingUnitReceipt();
            var refresh = new SimpleButton { Text = "Làm mới", Width = 100, Height = 36 };
            refresh.Click += (s, e) => LoadHandlingUnit();
            toolbar.Controls.Add(load);
            toolbar.Controls.Add(_receive);
            toolbar.Controls.Add(refresh);
            root.Controls.Add(toolbar, 0, 2);
            root.SetColumnSpan(toolbar, 2);

            var destinationPanel = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                FlowDirection = FlowDirection.LeftToRight,
                WrapContents = false,
                Padding = new Padding(0, 8, 0, 0)
            };
            destinationPanel.Controls.Add(_useA0);
            destinationPanel.Controls.Add(new Label { Text = "Hoặc chọn Rack-Slot:", AutoSize = true, Padding = new Padding(10, 4, 0, 0) });
            destinationPanel.Controls.Add(_rackSlot);
            destinationPanel.Controls.Add(_autoReceive);
            _useA0.CheckedChanged += (s, e) =>
            {
                _attemptKey = null;
                _rackSlot.Enabled = !_useA0.Checked && _rackSlot.Items.Count > 0;
                if (!_useA0.Checked && _rackSlot.SelectedIndex < 0 && _rackSlot.Items.Count > 0)
                    _rackSlot.SelectedIndex = 0;
            };
            _rackSlot.SelectedIndexChanged += (s, e) => _attemptKey = null;
            root.Controls.Add(destinationPanel, 0, 3);
            root.SetColumnSpan(destinationPanel, 2);

            var listPanel = new Panel { Dock = DockStyle.Fill };
            _progress.Text = "Danh sách HU sẽ được tự động nhận theo QR đã quét.";
            _pending.MainView = _pendingView;
            _pending.ViewCollection.Add(_pendingView);
            _pendingView.OptionsBehavior.Editable = false;
            _pendingView.OptionsView.ShowGroupPanel = false;
            _pendingView.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0 || string.IsNullOrEmpty(_activeVoucherNo)) return;
                if (string.Equals(Convert.ToString(_pendingView.GetRowCellValue(e.RowHandle, "Phiếu")), _activeVoucherNo,
                        StringComparison.OrdinalIgnoreCase))
                {
                    e.Appearance.BackColor = Color.Orange;
                    e.Appearance.ForeColor = Color.Black;
                    e.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
                }
            };
            _tabPending.Controls.Add(_pending);
            _progress.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _cartons.MainView = _cartonView;
            _cartons.ViewCollection.Add(_cartonView);
            _cartonView.OptionsBehavior.Editable = false;
            _cartonView.OptionsView.ShowGroupPanel = false;
            _cartonView.OptionsSelection.EnableAppearanceFocusedCell = false;
            _cartons.Dock = DockStyle.Fill;
            _tabHu.Controls.Add(_cartons);
            _tabs.TabPages.Add(_tabPending);
            _tabs.TabPages.Add(_tabHu);
            listPanel.Controls.Add(_tabs);
            listPanel.Controls.Add(_progress);
            root.Controls.Add(listPanel, 0, 4);
            root.SetColumnSpan(listPanel, 2);

            _status.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _status.Text = "Chưa nhận kho. QR phải thuộc package sản xuất đã bàn giao đến Location FG được cấp quyền.";
            Controls.Add(root);
            Controls.Add(_status);
        }

        private void LoadHandlingUnit(bool afterReceipt = false)
        {
            if (string.IsNullOrWhiteSpace(_handlingUnitQr.Text))
            {
                _status.Text = "Vui lòng quét tem Pallet hoặc tem thùng.";
                _handlingUnitQr.Focus();
                return;
            }

            try
            {
                DataTable cartons = _service.GetHandlingUnitCartonsForReceiving(_handlingUnitQr.Text.Trim());
                DataTable slots = _service.GetHandlingUnitReceivingSlots(_handlingUnitQr.Text.Trim());
                DataRow a0 = null;
                DataTable rackSlots = slots.Clone();
                foreach (DataRow slot in slots.Rows)
                {
                    if (Convert.ToBoolean(slot["IsA0"]))
                    {
                        if (a0 != null)
                            throw new InvalidOperationException("Kho FG đang có nhiều hơn một A0; cần kiểm tra cấu hình.");
                        a0 = slot;
                    }
                    else
                        rackSlots.ImportRow(slot);
                }
                if (a0 == null)
                    throw new InvalidOperationException("Kho nhận chưa có A0 riêng hoặc A0 chưa được map Location FG đang hoạt động.");
                _a0SlotId = Convert.ToInt32(a0["SlotId"]);
                _rackSlot.DataSource = rackSlots;
                _rackSlot.DisplayMember = "SlotDisplay";
                _rackSlot.ValueMember = "SlotId";
                if (rackSlots.Rows.Count > 0) _rackSlot.SelectedIndex = 0;
                _useA0.Checked = true;
                _useA0.Enabled = rackSlots.Rows.Count > 0;
                _rackSlot.Enabled = false;
                _cartons.DataSource = cartons;
                _cartonView.PopulateColumns();
                ConfigureCartonColumns();

                if (cartons.Rows.Count == 0)
                    throw new InvalidOperationException("QR chưa có tem HU hợp lệ để nhập kho.");

                int done = 0;
                int waiting = 0;
                decimal remainingQty = 0m;
                foreach (DataRow row in cartons.Rows)
                {
                    decimal remaining = Convert.ToDecimal(row["RemainingQty"]);
                    if (remaining <= 0m) done++;
                    else { waiting++; remainingQty += remaining; }
                }

                bool cartonOnly = cartons.Columns.Contains("PackageMode") && string.Equals(Convert.ToString(cartons.Rows[0]["PackageMode"]), "CARTON", StringComparison.OrdinalIgnoreCase);
                _progress.Text = (cartonOnly ? "Thùng " : "Pallet " + Convert.ToString(cartons.Rows[0]["Pallet"]) + " | ")
                    + " | Phiếu " + Convert.ToString(cartons.Rows[0]["Phiếu"])
                    + " | Kho FG " + Convert.ToString(cartons.Rows[0]["WarehouseName"])
                    + Environment.NewLine
                    + "Tổng HU: " + cartons.Rows.Count + " | Đã nhập: " + done
                    + " | Chờ nhập: " + waiting + " | Số lượng còn lại: " + remainingQty.ToString("N0") + " PCS.";
                _status.Text = waiting == 0
                    ? "QR này đã được nhập đủ. Không phát sinh bút toán nhập kho mới."
                    : cartonOnly ? "Đã kiểm tra tem thùng. Nhấn NHẬN để nhập HU này."
                        : "Đã kiểm tra tem Pallet. Nhấn NHẬN để nhập tất cả HU còn thiếu trong một giao dịch.";
                _receive.Enabled = waiting > 0 && _canConfirm;
                _attemptKey = null;
                _tabHu.Text = cartonOnly ? "2. Tem HU của thùng" : "2. Tem HU của Pallet (" + cartons.Rows.Count + ")";

                string voucherNo = Convert.ToString(cartons.Rows[0]["Phiếu"]);
                if (waiting > 0 && !afterReceipt)
                {
                    if (!SelectPendingVoucher(voucherNo))
                    {
                        _activeVoucherNo = null;
                        _pendingView.RefreshData();
                        _receive.Enabled = false;
                        _status.Text = (cartonOnly ? "Thùng thuộc phiếu " : "Pallet thuộc phiếu ") + voucherNo + " nhưng phiếu này KHÔNG có trong danh sách lệnh chờ nhập "
                            + "(chưa bàn giao, đã nhập đủ hoặc ngoài phạm vi kho của bạn). Không nhập.";
                        return;
                    }
                    _status.Text = "ĐANG NHẬP cho phiếu " + voucherNo + " (dòng được tô màu ở tab 1).";
                    if (_autoReceive.Checked && _canConfirm) ConfirmHandlingUnitReceipt();
                }
            }
            catch (Exception ex)
            {
                _cartons.DataSource = null;
                _rackSlot.DataSource = null;
                _a0SlotId = null;
                _receive.Enabled = false;
                _progress.Text = "Không đọc được QR.";
                _status.Text = ex.Message;
            }
        }

        private void ConfigureCartonColumns()
        {
            string[] preferred =
            {
                "Pallet", "Thùng", "Mã HU",
                "SL tem HU", "SL đã nhập", "RemainingQty", "Trạng thái HU", "Vòng đời HU"
            };
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in _cartonView.Columns)
                column.Visible = false;
            int index = 0;
            foreach (string field in preferred)
            {
                var column = _cartonView.Columns[field];
                if (column == null) continue;
                column.Visible = true;
                column.VisibleIndex = index++;
                if (field == "RemainingQty") column.Caption = "SL còn phải nhập";
                if (field == "Trạng thái HU") column.Caption = "Trạng thái tem";
                if (field == "Vòng đời HU") column.Caption = "Trạng thái kho";
            }
            _cartonView.BestFitColumns();
        }

        private void ConfirmHandlingUnitReceipt()
        {
            if (string.IsNullOrWhiteSpace(_handlingUnitQr.Text))
            {
                XtraMessageBox.Show(this, "Cần quét tem pallet hoặc tem thùng trước khi nhập kho.", "Thiếu QR HU",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (_cartons.DataSource == null)
                LoadHandlingUnit();
            if (_cartons.DataSource == null) return;

            int targetSlotId;
            if (_useA0.Checked)
            {
                if (!_a0SlotId.HasValue)
                {
                    XtraMessageBox.Show(this, "Kho nhận chưa có A0 hợp lệ.", "Thiếu vị trí A0",
                        MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                targetSlotId = _a0SlotId.Value;
            }
            else
            {
                if (_rackSlot.SelectedValue == null)
                {
                    XtraMessageBox.Show(this, "Vui lòng chọn Rack-Slot đang hoạt động.", "Thiếu Rack-Slot",
                        MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    return;
                }
                targetSlotId = Convert.ToInt32(_rackSlot.SelectedValue);
            }

            if (string.IsNullOrWhiteSpace(_attemptKey))
                _attemptKey = Guid.NewGuid().ToString("N");

            if (_busy) return;
            _busy = true;
            _receive.Enabled = false;
            try
            {
                DataTable result = _service.ReceiveHandlingUnit(_handlingUnitQr.Text.Trim(), targetSlotId, Actor, _attemptKey);
                if (result.Rows.Count == 0)
                    throw new InvalidOperationException("Không nhận được kết quả xác nhận nhận kho cho QR HU.");

                DataRow row = result.Rows[0];
                int received = Convert.ToInt32(row["ReceivedCartons"]);
                int already = Convert.ToInt32(row["AlreadyReceivedCartons"]);
                decimal qty = Convert.ToDecimal(row["ReceivedQty"]);
                _status.Text = received > 0
                    ? "ĐÃ NHẬP HU THÀNH CÔNG. HU mới nhận: " + received
                      + " | HU đã nhập trước đó: " + already + " | Tổng số lượng nhập: " + qty.ToString("N0")
                      + " PCS. Trạng thái vòng đời của từng HU đã được cập nhật IN_STOCK."
                    : "QR và HU đã được nhập trước đó. Không ghi MOVE trùng.";
                _attemptKey = null;
                string receivedVoucher = _activeVoucherNo;
                string message = _status.Text;
                LoadHandlingUnit(true);
                RefreshPending();
                if (received > 0 && !string.IsNullOrEmpty(receivedVoucher) && !PendingContains(receivedVoucher))
                {
                    message += Environment.NewLine + "ĐÃ ĐÓNG LỆNH " + receivedVoucher + " (nhập đủ số lượng).";
                    _activeVoucherNo = null;
                }
                _status.Text = message;
                _handlingUnitQr.SelectAll();
                _handlingUnitQr.Focus();
            }
            catch (Exception ex)
            {
                // Keep the same idempotency key if the client did not receive a definitive result.
                _status.Text = "Không hoàn tất nhận kho; toàn bộ giao dịch đã được rollback nếu có lỗi: " + ex.Message;
                _receive.Enabled = true;
            }
            finally
            {
                _busy = false;
            }
        }

        private void RefreshPending()
        {
            try
            {
                DataTable pending = _service.GetPendingVouchers();
                _pending.DataSource = pending;
                _pendingView.PopulateColumns();
                foreach (string hidden in new[] { "VoucherId", "VoucherQrPayload", "DestinationSlotId", "Đã bàn giao" })
                {
                    var column = _pendingView.Columns[hidden];
                    if (column != null) column.Visible = false;
                }
                _pendingView.BestFitColumns();
                _tabPending.Text = "1. Lệnh chờ nhập (" + pending.Rows.Count + ")";
            }
            catch (Exception ex)
            {
                _status.Text = "Không tải được danh sách lệnh chờ nhập: " + ex.Message;
            }
        }

        private int FindPendingRow(string voucherNo)
        {
            for (int i = 0; i < _pendingView.DataRowCount; i++)
                if (string.Equals(Convert.ToString(_pendingView.GetRowCellValue(i, "Phiếu")), voucherNo,
                        StringComparison.OrdinalIgnoreCase))
                    return i;
            return -1;
        }

        private bool PendingContains(string voucherNo)
        {
            return FindPendingRow(voucherNo) >= 0;
        }

        /// <summary>Highlights the pending order resolved from the scanned HU QR; reloads once if the list was stale.</summary>
        private bool SelectPendingVoucher(string voucherNo)
        {
            int row = FindPendingRow(voucherNo);
            if (row < 0)
            {
                RefreshPending();
                row = FindPendingRow(voucherNo);
            }
            if (row < 0) return false;
            _activeVoucherNo = voucherNo;
            _pendingView.FocusedRowHandle = row;
            _pendingView.MakeRowVisible(row);
            _pendingView.RefreshData();
            return true;
        }
    }
}
