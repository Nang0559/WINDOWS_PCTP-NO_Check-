using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Single-scan FG receiving: scan one Pallet QR, then receive every HU carton on that Pallet.
    /// Individual carton QR scans and manual carton quantities are intentionally not part of this UI.
    /// </summary>
    public sealed class FormProductionOutputWarehouseReceiving : XtraForm
    {
        private readonly string _siteCode;
        private readonly ProductionOutputReceivingService _service;
        private readonly TextEdit _palletQr = new TextEdit { Dock = DockStyle.Fill };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 52 };
        private readonly LabelControl _progress = new LabelControl { Dock = DockStyle.Top, Height = 48 };
        private readonly SimpleButton _receive = new SimpleButton { Text = "NHẬN TOÀN BỘ PALLET VÀ CÁC HU", Width = 250, Height = 38 };
        private readonly CheckBox _useA0 = new CheckBox { Text = "Nhập vào A0 (mặc định)", Checked = true, AutoSize = true };
        private readonly ComboBox _rackSlot = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 430, Enabled = false };
        private int? _a0SlotId;
        private readonly GridControl _cartons = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _cartonView = FvnGridLocalizer.Attach(new GridView());
        private string _attemptKey;
        private readonly bool _canConfirm;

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

            Text = "NHẬN KHO THÀNH PHẨM – QUÉT 1 TEM PALLET – " + _siteCode;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(980, 700);
            MinimumSize = new Size(820, 560);

            BuildUi();
            _receive.Enabled = false;
            Load += (s, e) => _palletQr.Focus();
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
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            root.Controls.Add(new LabelControl
            {
                Text = "TEM PALLET",
                Dock = DockStyle.Fill,
                Appearance = { Font = new Font("Tahoma", 10F, FontStyle.Bold), TextOptions = { VAlignment = DevExpress.Utils.VertAlignment.Center } }
            }, 0, 0);
            _palletQr.Properties.NullValuePrompt = "Quét QR Pallet FVN-PALLET:...";
            _palletQr.Properties.Appearance.Font = new Font("Tahoma", 12F, FontStyle.Bold);
            _palletQr.Dock = DockStyle.Fill;
            _palletQr.EditValueChanged += (s, e) =>
            {
                _attemptKey = null;
                _cartons.DataSource = null;
                _rackSlot.DataSource = null;
                _a0SlotId = null;
                _useA0.Checked = true;
                _progress.Text = "Quét tem Pallet để xem danh sách HU thuộc Pallet.";
            };
            _palletQr.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.Handled = true;
                LoadPallet();
            };
            root.Controls.Add(_palletQr, 1, 0);

            var instruction = new LabelControl
            {
                Text = "Chỉ cần quét 1 tem Pallet. Hệ thống tự nhận diện toàn bộ tem thùng HU thuộc Pallet và nhập cùng một lần.",
                Dock = DockStyle.Fill,
                Appearance = { ForeColor = Color.DarkGreen, Font = new Font("Tahoma", 9.5F, FontStyle.Bold), TextOptions = { WordWrap = DevExpress.Utils.WordWrap.Wrap, VAlignment = DevExpress.Utils.VertAlignment.Center } }
            };
            root.Controls.Add(instruction, 0, 1);
            root.SetColumnSpan(instruction, 2);

            var toolbar = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.LeftToRight, WrapContents = false };
            var load = new SimpleButton { Text = "Kiểm tra Pallet", Width = 150, Height = 36 };
            load.Click += (s, e) => LoadPallet();
            _receive.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            _receive.Appearance.ForeColor = Color.DarkGreen;
            _receive.Click += (s, e) => ConfirmPalletReceipt();
            var refresh = new SimpleButton { Text = "Làm mới", Width = 100, Height = 36 };
            refresh.Click += (s, e) => LoadPallet();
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
            destinationPanel.Controls.Add(new LabelControl { Text = "Hoặc chọn Rack-Slot:", AutoSizeMode = DevExpress.XtraEditors.LabelAutoSizeMode.None, Width = 125, Padding = new Padding(8, 4, 0, 0) });
            destinationPanel.Controls.Add(_rackSlot);
            _useA0.CheckedChanged += (s, e) =>
            {
                _rackSlot.Enabled = !_useA0.Checked && _rackSlot.Items.Count > 0;
                _attemptKey = null;
                if (!_useA0.Checked && _rackSlot.SelectedIndex < 0 && _rackSlot.Items.Count > 0)
                    _rackSlot.SelectedIndex = 0;
                if (!_useA0.Checked && _rackSlot.Items.Count == 0)
                    _status.Text = "Kho này chưa có Rack-Slot FG đang hoạt động và được map Location.";
            };
            _rackSlot.SelectedIndexChanged += (s, e) => _attemptKey = null;
            root.Controls.Add(destinationPanel, 0, 3);
            root.SetColumnSpan(destinationPanel, 2);

            var listPanel = new Panel { Dock = DockStyle.Fill };
            _progress.Text = "Danh sách HU sẽ được tự động nhận theo Pallet.";
            _progress.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _cartons.MainView = _cartonView;
            _cartons.ViewCollection.Add(_cartonView);
            _cartonView.OptionsBehavior.Editable = false;
            _cartonView.OptionsView.ShowGroupPanel = false;
            _cartonView.OptionsSelection.EnableAppearanceFocusedCell = false;
            _cartons.Dock = DockStyle.Fill;
            listPanel.Controls.Add(_cartons);
            listPanel.Controls.Add(_progress);
            root.Controls.Add(listPanel, 0, 4);
            root.SetColumnSpan(listPanel, 2);

            _status.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _status.Text = "Chưa nhận kho. Tem Pallet phải thuộc phiếu sản xuất đã bàn giao đến Location FG được cấp quyền.";
            Controls.Add(root);
            Controls.Add(_status);
        }

        private void LoadPallet()
        {
            if (string.IsNullOrWhiteSpace(_palletQr.Text))
            {
                _status.Text = "Vui lòng quét tem Pallet.";
                _palletQr.Focus();
                return;
            }

            try
            {
                DataTable cartons = _service.GetPalletCartonsForReceiving(_palletQr.Text.Trim());
                DataTable slots = _service.GetPalletReceivingSlots(_palletQr.Text.Trim());
                DataRow a0 = null;
                DataTable rackSlots = slots.Clone();
                foreach (DataRow slot in slots.Rows)
                {
                    if (Convert.ToBoolean(slot["IsA0"]))
                    {
                        if (a0 != null)
                            throw new InvalidOperationException("Kho FG đang có nhiều hơn một Slot A0; cần kiểm tra cấu hình.");
                        a0 = slot;
                    }
                    else
                        rackSlots.ImportRow(slot);
                }
                if (a0 == null)
                    throw new InvalidOperationException("Kho nhận chưa có A0 riêng hoặc A0 chưa được map Location FG hoạt động. Vui lòng kiểm tra cấu hình kho.");
                _a0SlotId = Convert.ToInt32(a0["SlotId"]);
                _rackSlot.DataSource = rackSlots;
                _rackSlot.DisplayMember = "SlotDisplay";
                _rackSlot.ValueMember = "SlotId";
                if (rackSlots.Rows.Count > 0) _rackSlot.SelectedIndex = 0;
                _useA0.Checked = true;
                _rackSlot.Enabled = false;
                _cartons.DataSource = cartons;
                _cartonView.PopulateColumns();
                ConfigureCartonColumns();

                if (cartons.Rows.Count == 0)
                    throw new InvalidOperationException("Pallet chưa có tem HU hợp lệ để nhập kho.");

                int done = 0;
                int waiting = 0;
                decimal remainingQty = 0m;
                foreach (DataRow row in cartons.Rows)
                {
                    decimal remaining = Convert.ToDecimal(row["RemainingQty"]);
                    if (remaining <= 0m) done++;
                    else { waiting++; remainingQty += remaining; }
                }

                _progress.Text = "Pallet " + Convert.ToString(cartons.Rows[0]["Pallet"])
                    + " | Phiếu " + Convert.ToString(cartons.Rows[0]["Phiếu"])
                    + " | Kho đích " + Convert.ToString(cartons.Rows[0]["Kho nhận"])
                    + Environment.NewLine
                    + "Tổng HU: " + cartons.Rows.Count + " | Đã nhập: " + done
                    + " | Chờ nhập: " + waiting + " | Số lượng còn lại: " + remainingQty.ToString("N0") + " PCS.";
                _status.Text = waiting == 0
                    ? "Pallet này đã được nhập đủ. Không phát sinh bút toán nhập kho mới."
                    : "Đã kiểm tra tem Pallet tại kho " + Convert.ToString(slots.Rows[0]["WarehouseName"])
                      + ". Vị trí mặc định: A0 riêng của kho. Có thể bỏ chọn A0 để nhập vào Rack-Slot khác.";
                _receive.Enabled = waiting > 0 && _canConfirm;
                _attemptKey = null;
            }
            catch (Exception ex)
            {
                _cartons.DataSource = null;
                _receive.Enabled = false;
                _progress.Text = "Không đọc được Pallet.";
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

        private void ConfirmPalletReceipt()
        {
            if (string.IsNullOrWhiteSpace(_palletQr.Text))
            {
                XtraMessageBox.Show(this, "Cần quét tem Pallet trước khi nhập kho.", "Thiếu tem Pallet",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (_cartons.DataSource == null)
                LoadPallet();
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

            _receive.Enabled = false;
            try
            {
                DataTable result = _service.ReceivePallet(_palletQr.Text.Trim(), targetSlotId, Actor, _attemptKey);
                if (result.Rows.Count == 0)
                    throw new InvalidOperationException("Không nhận được kết quả xác nhận nhận kho cho Pallet.");

                DataRow row = result.Rows[0];
                int received = Convert.ToInt32(row["ReceivedCartons"]);
                int already = Convert.ToInt32(row["AlreadyReceivedCartons"]);
                decimal qty = Convert.ToDecimal(row["ReceivedQty"]);
                _status.Text = received > 0
                    ? "ĐÃ NHẬP PALLET THÀNH CÔNG. HU mới nhận: " + received
                      + " | HU đã nhập trước đó: " + already + " | Tổng số lượng nhập: " + qty.ToString("N0")
                      + " PCS. Trạng thái vòng đời của từng HU đã được cập nhật IN_STOCK."
                    : "Pallet và toàn bộ HU đã được nhập trước đó. Không ghi MOVE trùng.";
                _attemptKey = null;
                LoadPallet();
            }
            catch (Exception ex)
            {
                // Keep the same idempotency key if the client did not receive a definitive result.
                _status.Text = "Không hoàn tất Pallet; toàn bộ giao dịch đã được rollback nếu có lỗi: " + ex.Message;
                _receive.Enabled = true;
            }
        }
    }
}
