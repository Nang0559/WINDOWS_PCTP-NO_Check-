using System;
using System.Data;
using System.Configuration;
using System.Data.SqlClient;
using System.Drawing;
using System.Globalization;
using System.Collections.Generic;
using PCTP.Shared.Labels;
using System.Text;
using System.Windows.Forms;
using PCTP.Modules.MesPlanning;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraReports.UI;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    public sealed class FormProductionOutputDistribution : XtraForm
    {
        private sealed class Choice
        {
            public string Text;
            public string CustomerNo;
            public string CatalogNo;
            public string CustomerPartNo;
            public long RuleId;
            public int DestinationSlotId;
            public int QtyPerCarton;
            public int? QtyPerPallet;
            public override string ToString() { return Text; }
        }

        private readonly IProductionExecutionService _service;
        private readonly long _operationExecutionId;
        private readonly long _productionLotId;
        private readonly decimal _goodQty;
        private readonly string _actor;
        private string _distributionIdempotencyKey;
        private readonly ComboBoxEdit _labelKind = new ComboBoxEdit { Dock = DockStyle.Fill };
        private readonly CheckEdit _single = new CheckEdit { Text = "Chỉ in 1 tem Pallet (toàn bộ SL)", Dock = DockStyle.Fill };
        private SimpleButton _cancelVoucherButton;
        private SimpleButton _supplementButton;
        private bool _distributionSaved;
        private readonly ComboBoxEdit _customer = new ComboBoxEdit();
        private readonly ComboBoxEdit _salesPart = new ComboBoxEdit();
        private readonly ComboBoxEdit _destination = new ComboBoxEdit();
        private readonly SpinEdit _quantity = new SpinEdit();
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _gridView = FvnGridLocalizer.Attach(new GridView());
        private readonly LabelControl _summary = new LabelControl { AutoSizeMode = LabelAutoSizeMode.None };
        private readonly LabelControl _routingWarning = new LabelControl { AutoSizeMode = LabelAutoSizeMode.None, Dock = DockStyle.Fill };
        private readonly DataTable _lines = new DataTable();
        private SimpleButton _addLineButton;
        private SimpleButton _packSpecButton;
        private SimpleButton _removeLineButton;
        private SimpleButton _saveButton;
        private SimpleButton _handoverButton;
        private readonly LabelControl _context = new LabelControl { AutoSizeMode = LabelAutoSizeMode.None, Dock = DockStyle.Top, Height = 44, Padding = new Padding(12, 6, 12, 0) };
        private DataRow _info;
        private readonly DataTable _view = new DataTable();

        private readonly long? _supplementId;
        private readonly string _supplementSiteCode;

        /// <summary>
        /// Print-only mode for a LOT supplement (run B, migration 335): builds the missing pallet/carton packages
        /// of the supplement's distribution lines and prints the labels. No distribution UI is built.
        /// </summary>
        public FormProductionOutputDistribution(long supplementId, string siteCode, string actor)
        {
            if (supplementId <= 0 || string.IsNullOrWhiteSpace(siteCode))
                throw new ArgumentException("Thông tin bản ghi bổ sung không hợp lệ.");
            _supplementId = supplementId;
            _supplementSiteCode = siteCode.Trim();
            _actor = actor ?? string.Empty;
        }

        public void BuildAndPrintSupplementPackages()
        {
            if (!_supplementId.HasValue) throw new InvalidOperationException("Form không ở chế độ bản ghi bổ sung.");
            BuildAndPreviewPackages();
        }

        public FormProductionOutputDistribution(IProductionExecutionService service, long operationExecutionId,
            long productionLotId, decimal goodQty, string actor)
        {
            _service = service ?? throw new ArgumentNullException(nameof(service));
            if (operationExecutionId <= 0 || productionLotId <= 0 || goodQty < 0)
                throw new ArgumentException("Thông tin phân chia sản lượng không hợp lệ.");
            _operationExecutionId = operationExecutionId;
            _productionLotId = productionLotId;
            _goodQty = goodQty;
            _actor = actor ?? string.Empty;
            _distributionIdempotencyKey = "PROD-OUT-DIST-" + operationExecutionId.ToString(CultureInfo.InvariantCulture);

            Text = "Phân chia sản lượng OK theo khách hàng / kho nhận";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1120, 680);
            MinimumSize = new Size(900, 560);

            BuildUi();
            LoadCandidates();
            LoadExistingDistribution();
            LoadContext();
        }

        private void LoadContext()
        {
            _info = ProductionOutputRepository.GetContext(_operationExecutionId);
            _context.Text = "WO: " + _info["OrderNo"] + "    Part: " + _info["ProductPartNo"] + "    LOT nội bộ: " + _info["LotNo"] +
                "    LOT sản xuất: " + (_info["ProductionLotCode"] == DBNull.Value ? "(chưa đăng ký)" : _info["ProductionLotCode"]) +
                "\nKế hoạch: " + Number(_info["PlannedQty"]) + "    OK: " + Number(_goodQty) +
                "    NG (LOT): " + Number(_info["LotNgQty"]) + "    Chênh lệch kế hoạch (lệnh): " + Number(_info["PlanDifferenceQty"]);
            int revision = Convert.ToInt32(_info["CancelledCount"]);
            _distributionIdempotencyKey = "PROD-OUT-DIST-" + _operationExecutionId.ToString(CultureInfo.InvariantCulture) +
                (revision > 0 ? "-R" + revision : "");
            _cancelVoucherButton.Enabled = _distributionSaved;
            bool handedOver = Convert.ToInt32(_info["HandedOverCount"]) > 0;
            _supplementButton.Enabled = _distributionSaved && handedOver;
            bool needsPackageWork = _distributionSaved && handedOver
                && ProductionOutputRepository.HasUnprintedPackages(_operationExecutionId);
            _handoverButton.Enabled = _distributionSaved && !handedOver;
            _handoverButton.Text = handedOver ? "ĐÃ XÁC NHẬN BÀN GIAO" : "XÁC NHẬN BÀN GIAO";
            _saveButton.Enabled = !_distributionSaved || needsPackageWork;
            _saveButton.Text = !_distributionSaved ? "LƯU PHÂN CHIA"
                : !handedOver ? "ĐÃ LƯU / CHỜ BÀN GIAO"
                : needsPackageWork ? "THỬ LẠI / TẠO THÙNG / IN TEM" : "ĐÃ TẠO THÙNG / IN TEM";
        }

        private static string Number(object value)
        {
            return value == DBNull.Value ? "0" : Convert.ToDecimal(value).ToString("N0");
        }

        private void Handover()
        {
            if (XtraMessageBox.Show(this,
                "Xác nhận số lượng phân chia đã được bàn giao thực tế cho kho thành phẩm? Sau xác nhận, hệ thống mới tạo mã thùng HU và phát hành tem.",
                "Xác nhận bàn giao", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                ProductionOutputRepository.SetPackageState(_operationExecutionId, Convert.ToString(_info["SiteCode"]), "HANDOVER");
                LoadContext();
                if (ProductionOutputRepository.HasUnprintedPackages(_operationExecutionId))
                    BuildAndPreviewPackages();
                LoadContext();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Bàn giao / tạo thùng", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private void CancelDistribution()
        {
            string reason = XtraInputBox.Show("Lý do hủy (bắt buộc). Phiếu và tem đã in sẽ hết hiệu lực, cần thu hồi.", "Hủy phiếu", "");
            if (string.IsNullOrWhiteSpace(reason)) return;
            try
            {
                ProductionOutputRepository.CancelDistribution(_operationExecutionId, Convert.ToString(_info["SiteCode"]), reason);
                _distributionSaved = false;
                foreach (Control c in new Control[] { _customer, _salesPart, _destination, _quantity, _grid, _addLineButton, _removeLineButton })
                    c.Enabled = true;
                _saveButton.Text = "LƯU PHÂN CHIA / TẠO PHIẾU";
                LoadContext();
                UpdateSummary();
                XtraMessageBox.Show(this, "Đã hủy. Xóa dòng sai, thêm dòng đúng rồi lưu lại để phát hành phiếu thay thế.", "Hủy phiếu");
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Hủy phiếu", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private void BuildUi()
        {
            _lines.Columns.Add("LineNo", typeof(int));
            _lines.Columns.Add("DestinationRuleId", typeof(long));
            _lines.Columns.Add("CustomerNo", typeof(string));
            _lines.Columns.Add("CatalogNo", typeof(string));
            _lines.Columns.Add("CustomerPartNo", typeof(string));
            _lines.Columns.Add("DestinationSlotId", typeof(int));
            _lines.Columns.Add("DestinationText", typeof(string));
            _lines.Columns.Add("Qty", typeof(decimal));
            _lines.Columns.Add("QtyPerCarton", typeof(int));
            _lines.Columns.Add("QtyPerPallet", typeof(int));
            _lines.Columns.Add("LabelMode", typeof(string));

            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), ColumnCount = 1, RowCount = 4 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 105));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 42));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));

            var selectors = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 8, RowCount = 2 };
            selectors.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 85));
            selectors.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
            selectors.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 85));
            selectors.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
            selectors.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 85));
            selectors.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
            selectors.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 70));
            selectors.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 25));
            selectors.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));
            selectors.RowStyles.Add(new RowStyle(SizeType.Absolute, 44));
            AddSelector(selectors, 0, "Khách hàng", _customer);
            AddSelector(selectors, 2, "Sales Part", _salesPart);
            AddSelector(selectors, 4, "Kho nhận", _destination);
            AddSelector(selectors, 6, "Số lượng", _quantity);
            foreach (var combo in new[] { _customer, _salesPart, _destination })
            {
                combo.Dock = DockStyle.Fill;
                combo.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            }
            _quantity.Dock = DockStyle.Fill;
            _quantity.Properties.IsFloatValue = false;
            _quantity.Properties.MinValue = 0;
            _quantity.Properties.MaxValue = 999999999;
            _routingWarning.Appearance.ForeColor = Color.Firebrick;
            _context.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            _labelKind.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            _customer.SelectedIndexChanged += (s, e) => LoadSalesParts();
            _salesPart.SelectedIndexChanged += (s, e) => LoadDestinations();
            _destination.SelectedIndexChanged += (s, e) => ApplyPalletSpecAvailability();

            _addLineButton = new SimpleButton { Text = "THÊM DÒNG PHÂN CHIA", Dock = DockStyle.Right, Width = 190 };
            _addLineButton.Click += (s, e) => AddLine();
            selectors.Controls.Add(_addLineButton, 7, 1);
            selectors.RowCount = 3;
            selectors.RowStyles.Add(new RowStyle(SizeType.Absolute, 24));
            selectors.Controls.Add(_routingWarning, 0, 2);
            selectors.SetColumnSpan(_routingWarning, 4);
            _labelKind.Properties.Items.AddRange(new object[] { "Tem Pallet + tem thùng", "Chỉ tem thùng" });
            _labelKind.SelectedIndex = 0;
            _single.CheckedChanged += (s, e) => _labelKind.Enabled = !_single.Checked;
            selectors.Controls.Add(_labelKind, 4, 2);
            selectors.SetColumnSpan(_labelKind, 2);
            selectors.Controls.Add(_single, 6, 2);
            selectors.SetColumnSpan(_single, 2);

            _grid.Dock = DockStyle.Fill;
            _grid.MainView = _gridView;
            _grid.ViewCollection.Add(_gridView);
            _gridView.OptionsBehavior.Editable = false;
            _gridView.OptionsView.ShowGroupPanel = false;
            _gridView.CustomColumnDisplayText += (s, e) =>
            {
                if (e.Value is decimal) e.DisplayText = ((decimal)e.Value).ToString("N0");
            };
            _view.Columns.Add("Dòng", typeof(string));
            _view.Columns.Add("Khách hàng", typeof(string));
            _view.Columns.Add("Sales Part", typeof(string));
            _view.Columns.Add("Kho nhận", typeof(string));
            _view.Columns.Add("Số lượng", typeof(decimal));
            _view.Columns.Add("Đóng gói", typeof(string));
            _grid.DataSource = _view;

            _removeLineButton = new SimpleButton { Text = "XÓA DÒNG ĐANG CHỌN", Dock = DockStyle.Left, Width = 190 };
            _removeLineButton.Click += (s, e) =>
            {
                if (_distributionSaved) return;
                int index = _gridView.GetDataSourceRowIndex(_gridView.FocusedRowHandle);
                if (index >= 0 && index < _lines.Rows.Count) _lines.Rows.RemoveAt(index);
                Renumber();
                UpdateSummary();
            };
            _summary.Dock = DockStyle.Fill;
            _summary.Appearance.TextOptions.HAlignment = DevExpress.Utils.HorzAlignment.Far;
            _summary.Appearance.Font = new Font("Segoe UI", 10, FontStyle.Bold);

            var footer = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, WrapContents = false };
            _saveButton = new SimpleButton { Text = "LƯU PHÂN CHIA", Width = 210, Height = 34 };
            var cancel = new SimpleButton { Text = "ĐỂ TOÀN BỘ Ở WIP / ĐÓNG", Width = 230, Height = 34 };
            _saveButton.Click += (s, e) => SaveDistribution();
            cancel.Click += (s, e) => { DialogResult = _distributionSaved ? DialogResult.OK : DialogResult.Cancel; Close(); };
            _handoverButton = new SimpleButton { Text = "XÁC NHẬN BÀN GIAO", Width = 190, Height = 34, Enabled = false };
            _handoverButton.Click += (s, e) => Handover();
            footer.Controls.Add(_saveButton);
            footer.Controls.Add(_handoverButton);
            footer.Controls.Add(cancel);
            _cancelVoucherButton = new SimpleButton { Text = "HỦY PHIẾU / ĐỔI ĐÍCH", Width = 190, Height = 34, Enabled = false };
            _cancelVoucherButton.Click += (s, e) => CancelDistribution();
            footer.Controls.Add(_cancelVoucherButton);
            _supplementButton = new SimpleButton { Text = "TĂNG LOT (GHI BỔ SUNG)", Width = 190, Height = 34, Enabled = false };
            _supplementButton.Click += (s, e) => OpenSupplement();
            footer.Controls.Add(_supplementButton);

            root.Controls.Add(selectors, 0, 0);
            root.Controls.Add(_grid, 0, 1);
            var summaryPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1 };
            summaryPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 205));
            summaryPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            summaryPanel.ColumnCount = 3;
            summaryPanel.ColumnStyles.Insert(1, new ColumnStyle(SizeType.Absolute, 215));
            _packSpecButton = new SimpleButton { Text = "QUY CÁCH ĐÓNG GÓI...", Dock = DockStyle.Left, Width = 205 };
            _packSpecButton.Click += (s, e) => OpenPackSpec();
            summaryPanel.Controls.Add(_removeLineButton, 0, 0);
            summaryPanel.Controls.Add(_packSpecButton, 1, 0);
            summaryPanel.Controls.Add(_summary, 2, 0);
            root.Controls.Add(summaryPanel, 0, 2);
            root.Controls.Add(footer, 0, 3);
            Controls.Add(root);
            Controls.Add(_context);
            UpdateSummary();
        }

        private static void AddSelector(TableLayoutPanel panel, int column, string caption, Control editor)
        {
            panel.Controls.Add(new LabelControl { Text = caption }, column, 0);
            panel.Controls.Add(editor, column, 1);
            panel.SetRowSpan(editor, 1);
        }

        // ComboBoxEdit giữ EditValue cũ sau khi xóa Items, phải xóa cả hai.
        private static void Reset(ComboBoxEdit combo)
        {
            combo.Properties.Items.Clear();
            combo.EditValue = null;
        }

        private void LoadCandidates()
        {
            var candidates = _service.GetOutputCustomerCandidates(_productionLotId);
            Reset(_customer);
            _customer.Properties.Items.Add(new Choice { Text = "Kho chung / không gắn khách hàng" });
            foreach (DataRow row in candidates.Rows)
            {
                string customerNo = Convert.ToString(row["CustomerNo"]);
                bool exists = false;
                foreach (Choice item in _customer.Properties.Items)
                    if (item.CustomerNo == customerNo) { exists = true; break; }
                if (!exists)
                    _customer.Properties.Items.Add(new Choice
                    {
                        CustomerNo = customerNo,
                        Text = Convert.ToString(row["CustomerName"]) + " (" + customerNo + ")"
                    });
            }
            // Mã chỉ link một khách thì chọn sẵn.
            _customer.SelectedIndex = _customer.Properties.Items.Count == 2 ? 1 : 0;
            LoadSalesParts();
        }

        private void LoadSalesParts()
        {
            Reset(_salesPart);
            Reset(_destination);
            var customer = _customer.SelectedItem as Choice;
            if (customer == null || string.IsNullOrWhiteSpace(customer.CustomerNo))
            {
                LoadDestinations();
                return;
            }
            var candidates = _service.GetOutputCustomerCandidates(_productionLotId);
            foreach (DataRow row in candidates.Rows)
            {
                if (!string.Equals(Convert.ToString(row["CustomerNo"]), customer.CustomerNo, StringComparison.OrdinalIgnoreCase))
                    continue;
                _salesPart.Properties.Items.Add(new Choice
                {
                    CustomerNo = customer.CustomerNo,
                    CatalogNo = Convert.ToString(row["CatalogNo"]),
                    CustomerPartNo = Convert.ToString(row["CustomerPartNo"]),
                    Text = Convert.ToString(row["CatalogNo"]) + " / " + Convert.ToString(row["CustomerPartNo"])
                });
            }
            // Nhiều SalesPart/CrossReference: người dùng phải chọn, không tự lấy dòng đầu.
            if (_salesPart.Properties.Items.Count == 1) _salesPart.SelectedIndex = 0;
            else LoadDestinations();
        }

        private void LoadDestinations()
        {
            Reset(_destination);
            var customer = _customer.SelectedItem as Choice;
            var sales = _salesPart.SelectedItem as Choice;
            string customerNo = customer == null ? null : customer.CustomerNo;
            string catalogNo = sales == null ? null : sales.CatalogNo;
            _routingWarning.Text = string.Empty;
            if (!string.IsNullOrWhiteSpace(customerNo) && sales == null)
            {
                _routingWarning.Text = "Chọn đúng Sales Part / mã khách trước khi chọn kho nhận.";
                return;
            }
            var destinations = _service.GetOutputDestinationCandidates(_productionLotId, customerNo, catalogNo);
            foreach (DataRow row in destinations.Rows)
            {
                int? rowPerPallet = row["QtyPerPallet"] == DBNull.Value ? (int?)null : Convert.ToInt32(row["QtyPerPallet"]);
                _destination.Properties.Items.Add(new Choice
                {
                    CustomerNo = customerNo,
                    CatalogNo = catalogNo,
                    CustomerPartNo = sales == null ? null : sales.CustomerPartNo,
                    RuleId = Convert.ToInt64(row["RuleId"]),
                    DestinationSlotId = Convert.ToInt32(row["DestinationSlotId"]),
                    QtyPerCarton = row["QtyPerCarton"] == DBNull.Value ? 0 : Convert.ToInt32(row["QtyPerCarton"]),
                    QtyPerPallet = rowPerPallet,
                    Text = Convert.ToString(row["LocationNo"]) + " | Slot " +
                           Convert.ToString(row["DestinationSlotId"]) + " | Carton " +
                           Convert.ToString(row["QtyPerCarton"]) + " / Pallet " +
                           (OutputLabelModePolicy.HasPalletSpec(rowPerPallet)
                               ? Convert.ToString(rowPerPallet)
                               : "— (không có quy cách palet: chỉ tem thùng)")
                });
            }
            if (_destination.Properties.Items.Count == 1) _destination.SelectedIndex = 0;
            _destination.Properties.ReadOnly = _destination.Properties.Items.Count <= 1;
            if (_destination.Properties.Items.Count == 0) _routingWarning.Text = MissingRuleMessage(customerNo);
        }

        /// <summary>Đích nhận không có quy cách palet: khóa lựa chọn tem palet, chỉ cho tem thùng; ngược lại mở lại lựa chọn.</summary>
        private void ApplyPalletSpecAvailability()
        {
            var destination = _destination.SelectedItem as Choice;
            bool noCarton = destination != null && destination.QtyPerCarton <= 0;
            if (_addLineButton != null) _addLineButton.Enabled = !_distributionSaved && !noCarton;
            bool noPallet = destination != null && !OutputLabelModePolicy.HasPalletSpec(destination.QtyPerPallet);
            if (noPallet)
            {
                _single.Checked = false;
                _labelKind.SelectedIndex = 1;
                _single.Enabled = false;
                _labelKind.Enabled = false;
                _routingWarning.Text = OutputLabelModePolicy.NoPalletSpecNotice;
            }
            else
            {
                _single.Enabled = true;
                _labelKind.Enabled = !_single.Checked;
                if (_routingWarning.Text == OutputLabelModePolicy.NoPalletSpecNotice) _routingWarning.Text = string.Empty;
            }
            if (noCarton) _routingWarning.Text = "Chưa có quy cách thùng: bấm QUY CÁCH ĐÓNG GÓI.";
        }

        private void OpenPackSpec()
        {
            try
            {
                var customer = _customer.SelectedItem as Choice;
                var sales = _salesPart.SelectedItem as Choice;
                var destination = _destination.SelectedItem as Choice;
                using (var dialog = new FormProductionPackSpecDialog(
                    Convert.ToString(_info["SiteCode"]), Convert.ToString(_info["ProductPartNo"]),
                    customer == null ? string.Empty : customer.Text,
                    sales == null ? string.Empty : sales.Text,
                    destination == null ? string.Empty : destination.Text))
                {
                    if (dialog.ShowDialog(this) != DialogResult.OK) return;
                }
                if (_distributionSaved) return;   // phân chia đã lưu giữ nguyên quy cách lúc lưu

                // Dòng chưa lưu đang giữ SL/thùng cũ nên phải thêm lại.
                bool cleared = _lines.Rows.Count > 0;
                _lines.Rows.Clear();
                long ruleId = destination == null ? 0 : destination.RuleId;
                LoadDestinations();
                foreach (Choice item in _destination.Properties.Items)
                    if (item.RuleId == ruleId) { _destination.SelectedItem = item; break; }
                ApplyPalletSpecAvailability();
                UpdateSummary();
                if (cleared)
                    XtraMessageBox.Show(this, "Quy cách đã thay đổi: các dòng chưa lưu đã được xóa, hãy thêm lại.",
                        "Quy cách đóng gói");
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, "Quy cách đóng gói",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private static string MissingRuleMessage(string customerNo)
        {
            return string.IsNullOrWhiteSpace(customerNo)
                ? "LỖI CẤU HÌNH: Site cần đúng một Location 40-FG* thuộc khu FG."
                : "LỖI CẤU HÌNH: không xác định được kho cho khách " + customerNo +
                  ". Kiểm tra Country của khách trên IFS và Location 40-FG* / 60-FG* (khu FG) của Site.";
        }

        private void AddLine()
        {
            if (_distributionSaved) return;
            var customer = _customer.SelectedItem as Choice;
            var sales = _salesPart.SelectedItem as Choice;
            var destination = _destination.SelectedItem as Choice;
            string customerNo = customer == null ? null : customer.CustomerNo;
            if (!string.IsNullOrWhiteSpace(customerNo) && sales == null)
            {
                XtraMessageBox.Show(this, "Khách hàng đã chọn nhưng chưa chọn SalesPart/CrossReference.",
                    "Thiếu SalesPart", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (destination == null || destination.RuleId <= 0)
            {
                XtraMessageBox.Show(this, _destination.Properties.Items.Count == 0 ? MissingRuleMessage(customerNo) : "Chưa chọn kho nhận.",
                    "Không thể phân chia", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            decimal qty = _quantity.Value;
            if (qty <= 0 || qty != decimal.Truncate(qty))
            {
                XtraMessageBox.Show(this, "Số lượng phân chia phải là số nguyên PCS lớn hơn 0.", "Số lượng không hợp lệ",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            // Quy tắc tem: có quy cách palet thì được sinh tem palet; không có thì chỉ sinh tem thùng. Quy cách thùng vẫn bắt buộc.
            string requestedMode = _single.Checked ? OutputLabelModePolicy.Single
                : _labelKind.SelectedIndex == 1 ? OutputLabelModePolicy.Carton : OutputLabelModePolicy.Full;
            OutputLabelModeResult modeResult = OutputLabelModePolicy.Resolve(requestedMode, destination.QtyPerCarton, destination.QtyPerPallet);
            if (modeResult.Error != null)
            {
                XtraMessageBox.Show(this, modeResult.Error, "Thiếu quy cách đóng gói",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            decimal allocated = 0;
            foreach (DataRow row in _lines.Rows) allocated += Convert.ToDecimal(row["Qty"]);
            if (allocated + qty > _goodQty)
            {
                XtraMessageBox.Show(this, "Tổng phân chia không được vượt số lượng OK.", "Vượt sản lượng OK",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            int lineNo = _lines.Rows.Count + 1;
            string mode = modeResult.Mode;
            _lines.Rows.Add(lineNo, destination.RuleId, destination.CustomerNo ?? string.Empty, destination.CatalogNo ?? string.Empty,
                destination.CustomerPartNo ?? string.Empty, destination.DestinationSlotId, destination.Text,
                qty, mode == "SINGLE" ? (int)qty : destination.QtyPerCarton,
                mode == "CARTON" ? DBNull.Value : (object)(mode == "FULL" ? destination.QtyPerPallet : (int)qty), mode);
            UpdateSummary();
        }

        private void Renumber()
        {
            for (int i = 0; i < _lines.Rows.Count; i++) _lines.Rows[i]["LineNo"] = i + 1;
        }

        private void UpdateSummary()
        {
            decimal allocated = 0;
            foreach (DataRow row in _lines.Rows) allocated += Convert.ToDecimal(row["Qty"]);
            _summary.Text = "OK: " + _goodQty.ToString("N0") + "    Đã phân chia: " + allocated.ToString("N0") +
                "    Chưa phân chia: " + (_distributionSaved ? 0 : _goodQty - allocated).ToString("N0") +
                "    Tự giữ WIP: " + (_goodQty - allocated).ToString("N0");
            _view.Rows.Clear();
            foreach (DataRow row in _lines.Rows)
                _view.Rows.Add(Convert.ToString(row["LineNo"]), row["CustomerNo"], row["CatalogNo"], row["DestinationText"],
                    row["Qty"], Convert.ToString(row["LabelMode"]) == "SINGLE" ? "1 tem Pallet" :
                    Convert.ToString(row["LabelMode"]) == "CARTON"
                        ? "Chỉ tem thùng: " + ProductionOutputPrintData.DescribeCartons(Convert.ToDecimal(row["Qty"]), Convert.ToInt32(row["QtyPerCarton"]))
                        : ProductionOutputPrintData.DescribePacking(Convert.ToDecimal(row["Qty"]),
                            Convert.ToInt32(row["QtyPerCarton"]), Convert.ToInt32(row["QtyPerPallet"])));
            _view.Rows.Add("WIP (tự động)", string.Empty, string.Empty, "Giữ tại WIP", _goodQty - allocated, string.Empty);
        }

        private void SaveDistribution()
        {
            if (_lines.Rows.Count == 0)
            {
                XtraMessageBox.Show(this, "Chưa có dòng phân chia. Đóng cửa sổ để giữ toàn bộ OK ở WIP.",
                    "Chưa có phân chia", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            var json = new StringBuilder("[");
            for (int i = 0; i < _lines.Rows.Count; i++)
            {
                DataRow row = _lines.Rows[i];
                if (i > 0) json.Append(",");
                json.Append("{\"lineNo\":").Append(Convert.ToInt32(row["LineNo"]))
                    .Append(",\"destinationRuleId\":").Append(Convert.ToInt64(row["DestinationRuleId"]))
                    .Append(",\"customerNo\":").Append(JsonString(Convert.ToString(row["CustomerNo"])))
                    .Append(",\"catalogNo\":").Append(JsonString(Convert.ToString(row["CatalogNo"])))
                    .Append(",\"customerPartNo\":").Append(JsonString(Convert.ToString(row["CustomerPartNo"])))
                    .Append(",\"qty\":").Append(Convert.ToDecimal(row["Qty"]).ToString(CultureInfo.InvariantCulture))
                    .Append(",\"labelMode\":").Append(JsonString(Convert.ToString(row["LabelMode"])))
                    .Append("}");
            }
            json.Append("]");
            try
            {
                string site = Convert.ToString(_info["SiteCode"]);
                if (!_distributionSaved && XtraMessageBox.Show(this, "Xác nhận LOT đầu ra " + _info["LotNo"] +
                    " với " + _goodQty.ToString("N0") + " PCS OK?", "Xác nhận LOT đầu ra",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
                // Idempotent: đăng ký ProductionLotCode trước khi đóng thùng.
                ProductionOutputRepository.ConfirmLot(_operationExecutionId, site);
                if (!_distributionSaved)
                {
                    _service.SaveOutputDistribution(_operationExecutionId, json.ToString(), _actor, _distributionIdempotencyKey);
                    _distributionSaved = true;
                    _customer.Enabled = false;
                    _salesPart.Enabled = false;
                    _destination.Enabled = false;
                    _quantity.Enabled = false;
                    _grid.Enabled = false;
                    _addLineButton.Enabled = false;
                    _removeLineButton.Enabled = false;
                    _saveButton.Text = "THỬ LẠI / IN PHIẾU";
                }
                UpdateSummary();
                LoadContext();
                if (Convert.ToInt32(_info["HandedOverCount"]) > 0)
                {
                    if (ProductionOutputRepository.HasUnprintedPackages(_operationExecutionId))
                        BuildAndPreviewPackages();
                    LoadContext();
                }
                else
                {
                    XtraMessageBox.Show(this,
                        "Đã lưu phân chia sản lượng. Chưa tạo thùng/HU và chưa in tem. Hãy xác nhận bàn giao thực tế cho kho thành phẩm trước.",
                        "Đã lưu phân chia", MessageBoxButtons.OK, MessageBoxIcon.Information);
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, (_distributionSaved
                    ? "Phân chia đã được lưu. Tạo/in phiếu có thể thử lại mà không lưu trùng. "
                    : "Không lưu được phân chia. ") + ex.Message,
                    "Phân chia / in phiếu", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private void LoadExistingDistribution()
        {
            string connectionString = ConfigurationManager.ConnectionStrings["FVN_PCTP"] == null
                ? null : ConfigurationManager.ConnectionStrings["FVN_PCTP"].ConnectionString;
            if (string.IsNullOrWhiteSpace(connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP để đọc phân chia đã lưu.");

            using (var cn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand(@"
SELECT d.GoodQty,d.AllocatedQty,d.WipRemainderQty,
       l.[LineNo],l.DestinationRuleId,l.CustomerNo,l.CatalogNo,l.CustomerPartNo,
       l.DestinationSlotId,sm.LocationNo,l.Qty,l.QtyPerCarton,l.QtyPerPallet,l.LabelMode
FROM MES.FVN_ProductionOutputDistribution d
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
LEFT JOIN dbo.FVN_SlotMesLocation sm
  ON sm.SiteCode=d.SiteCode AND sm.SlotId=l.DestinationSlotId AND sm.IsPrimary=1 AND sm.IsActive=1
WHERE d.OperationExecutionId=@OperationExecutionId AND d.Status='RECORDED'
ORDER BY l.[LineNo];", cn))
            {
                cmd.Parameters.Add("@OperationExecutionId", SqlDbType.BigInt).Value = _operationExecutionId;
                cn.Open();
                using (var reader = cmd.ExecuteReader())
                {
                    bool found = false;
                    while (reader.Read())
                    {
                        found = true;
                        if (Convert.ToDecimal(reader["GoodQty"]) != _goodQty)
                            throw new InvalidOperationException("GoodQty của lần hoàn thành đã thay đổi; không thể mở lại phân chia bằng dữ liệu cũ.");
                        string location = reader["LocationNo"] == DBNull.Value ? "Slot " + Convert.ToString(reader["DestinationSlotId"]) : Convert.ToString(reader["LocationNo"]);
                        _lines.Rows.Add(
                            Convert.ToInt32(reader["LineNo"]),
                            Convert.ToInt64(reader["DestinationRuleId"]),
                            reader["CustomerNo"] == DBNull.Value ? string.Empty : Convert.ToString(reader["CustomerNo"]),
                            reader["CatalogNo"] == DBNull.Value ? string.Empty : Convert.ToString(reader["CatalogNo"]),
                            reader["CustomerPartNo"] == DBNull.Value ? string.Empty : Convert.ToString(reader["CustomerPartNo"]),
                            Convert.ToInt32(reader["DestinationSlotId"]),
                            location + " | Slot " + Convert.ToString(reader["DestinationSlotId"]),
                            Convert.ToDecimal(reader["Qty"]),
                            Convert.ToInt32(reader["QtyPerCarton"]),
                            reader["QtyPerPallet"] == DBNull.Value ? (object)DBNull.Value : Convert.ToInt32(reader["QtyPerPallet"]),
                            Convert.ToString(reader["LabelMode"]));
                    }
                    if (found)
                    {
                        _distributionSaved = true;
                        _customer.Enabled = false;
                        _salesPart.Enabled = false;
                        _destination.Enabled = false;
                        _quantity.Enabled = false;
                        _grid.Enabled = false;
                        _addLineButton.Enabled = false;
                        _removeLineButton.Enabled = false;
                        _saveButton.Text = "THỬ LẠI / IN LẠI PHIẾU";
                        _summary.Text = "OK: " + _goodQty.ToString("N3") +
                            "    Đã phân chia: " + _lines.Compute("SUM(Qty)", string.Empty) +
                            "    WIP tự giữ theo dữ liệu đã lưu";
                    }
                }
            }
            UpdateSummary();
        }

        /// <summary>Tăng LOT từ A lên B: ghi bản ghi bổ sung, giữ LotNo, Pallet đánh số nối tiếp (migration 335).</summary>
        private void OpenSupplement()
        {
            using (var form = new FormProductionOutputSupplement(Convert.ToString(_info["SiteCode"]), _productionLotId, _actor))
                form.ShowDialog(this);
            LoadContext();
        }

        private void BuildAndPreviewPackages()
        {
            string connectionString = ConfigurationManager.ConnectionStrings["FVN_PCTP"] == null
                ? null : ConfigurationManager.ConnectionStrings["FVN_PCTP"].ConnectionString;
            if (string.IsNullOrWhiteSpace(connectionString))
                throw new InvalidOperationException("Thiếu connection string FVN_PCTP để tạo phiếu Pallet.");

            var lineIds = new DataTable();
            using (var cn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand(@"
SELECT l.DistributionLineId,l.LabelMode,o.OrderNo
FROM MES.FVN_ProductionOutputDistribution d
JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
JOIN MES.FVN_ProductionLot pl ON pl.ProductionLotId=d.ProductionLotId
JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=pl.ProductionOrderId
WHERE (" + (_supplementId.HasValue ? "d.SupplementId=@AnchorId" : "d.OperationExecutionId=@AnchorId") + @") AND d.Status='RECORDED'
ORDER BY l.[LineNo];", cn))
            {
                cmd.Parameters.Add("@AnchorId", SqlDbType.BigInt).Value = _supplementId ?? _operationExecutionId;
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(lineIds);
            }
            if (lineIds.Rows.Count == 0)
                throw new InvalidOperationException("Đã lưu phân chia nhưng không tìm thấy dòng để tạo phiếu Pallet.");

            var palletRows = new DataTable();
            var cartonRows = new DataTable();
            foreach (DataRow line in lineIds.Rows)
            {
                long lineId = Convert.ToInt64(line["DistributionLineId"], CultureInfo.InvariantCulture);
                var resultSets = new DataSet();
                // Tem thùng FG theo chuẩn FVN v3: SQL cấp LabelId (PackagePlan), C# dựng QR (FvnLabelIssuer), SQL đối chiếu và tạo HU (PackageBuild).
                DataTable cartonLabels = IssueCartonLabels(connectionString, lineId);
                using (var cn = new SqlConnection(connectionString))
                using (var cmd = new SqlCommand("MES.usp_FVN_ProductionOutput_PackageBuild", cn))
                {
                    cmd.CommandType = CommandType.StoredProcedure;
                    cmd.Parameters.Add("@DistributionLineId", SqlDbType.BigInt).Value = lineId;
                    cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = _actor;
                    cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value =
                        "OUTPKG-LINE-" + lineId.ToString(CultureInfo.InvariantCulture);
                    SqlParameter labelsParam = cmd.Parameters.Add("@Labels", SqlDbType.Structured);
                    labelsParam.TypeName = "MES.tt_FVN_LabelQr";
                    labelsParam.Value = cartonLabels;
                    // Các proc HandlingUnit lồng bên trong cũng trả result set; dữ liệu in là result set cuối.
                    using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(resultSets);
                }
                DataTable result = resultSets.Tables.Count == 0 ? null : resultSets.Tables[resultSets.Tables.Count - 1];
                if (result == null || result.Rows.Count == 0)
                    throw new InvalidOperationException("Không tạo được dữ liệu in cho dòng phân chia " + lineId + ".");
                if (!result.Columns.Contains("OrderNo")) result.Columns.Add("OrderNo", typeof(string));
                foreach (DataRow package in result.Rows) package["OrderNo"] = Convert.ToString(line["OrderNo"]);
                string mode = Convert.ToString(line["LabelMode"]);
                if (mode != "CARTON") palletRows.Merge(result, true, MissingSchemaAction.Add);
                if (mode != "SINGLE") cartonRows.Merge(result, true, MissingSchemaAction.Add);
            }

            bool voucherPrinted = palletRows.Rows.Count == 0;
            if (!voucherPrinted)
                voucherPrinted = PreviewAndAuditPalletVouchers(palletRows);
            bool cartonPrinted = cartonRows.Rows.Count == 0;
            if (!cartonPrinted)
                cartonPrinted = PreviewAndAuditCartonLabels(cartonRows);

            // HU carton labels are marked PRINTED only from the report EndPrint result.
            // A manual confirmation must not override a cancelled/failed carton print.
            if (voucherPrinted && cartonPrinted)
            {
                if (_supplementId.HasValue)
                    ProductionOutputRepository.MarkSupplementPrinted(_supplementId.Value, _supplementSiteCode);
                else
                    ProductionOutputRepository.SetPackageState(_operationExecutionId, Convert.ToString(_info["SiteCode"]), "PRINTED");
            }
            else
                XtraMessageBox.Show(this,
                    "Chưa xác nhận in đủ phiếu và tem thùng. Trạng thái package vẫn chưa chuyển PRINTED; có thể mở lại và in tiếp.",
                    "Chưa hoàn tất in", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

        /// <summary>
        /// Lấy kế hoạch tem thùng của một dòng phân chia (MES.usp_FVN_ProductionOutput_PackagePlan, đã cấp LabelId idempotent theo PlanKey)
        /// rồi dựng QR v3 cho từng thùng bằng <see cref="FvnLabelIssuer"/>. Package đã tạo trước đó: kế hoạch rỗng, trả bảng rỗng
        /// (PackageBuild trả lại dữ liệu in đã có).
        /// </summary>
        private DataTable IssueCartonLabels(string connectionString, long distributionLineId)
        {
            var plan = new DataTable();
            using (var cn = new SqlConnection(connectionString))
            using (var cmd = new SqlCommand("MES.usp_FVN_ProductionOutput_PackagePlan", cn))
            {
                cmd.CommandType = CommandType.StoredProcedure;
                cmd.Parameters.Add("@DistributionLineId", SqlDbType.BigInt).Value = distributionLineId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 100).Value = _actor;
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(plan);
            }

            var labels = new DataTable();
            labels.Columns.Add("LabelId", typeof(string));
            labels.Columns.Add("QrPayload", typeof(string));
            var allocator = new SqlLabelIdAllocator();
            foreach (DataRow row in plan.Rows)
            {
                string planKey = Convert.ToString(row["PlanKey"], CultureInfo.InvariantCulture);
                string expectedLabelId = Convert.ToString(row["LabelId"], CultureInfo.InvariantCulture);
                var contents = new List<FvnLabelContent>
                {
                    new FvnLabelContent(
                        Convert.ToString(row["LotNo"], CultureInfo.InvariantCulture),
                        Convert.ToDecimal(row["Quantity"], CultureInfo.InvariantCulture),
                        Convert.ToString(row["Uom"], CultureInfo.InvariantCulture))
                };
                string labelType = plan.Columns.Contains("LabelType")
                    ? Convert.ToString(row["LabelType"], CultureInfo.InvariantCulture)
                    : FvnLabelCodec.TypeCarton;
                FvnIssuedLabel issued = FvnLabelIssuer.Issue(
                    allocator,
                    Convert.ToString(row["SiteCode"], CultureInfo.InvariantCulture),
                    FvnLabelCodec.CategoryFg, labelType,
                    Convert.ToString(row["PartNo"], CultureInfo.InvariantCulture),
                    contents, planKey, _actor);
                // Cùng PlanKey phải ra đúng LabelId SQL đã cấp ở PackagePlan; lệch nghĩa là kế hoạch đã đổi.
                if (!string.Equals(issued.Snapshot.LabelId, expectedLabelId, StringComparison.Ordinal))
                    throw new InvalidOperationException("LabelId của tem thùng " + planKey + " không khớp kế hoạch; mở lại màn hình và thử lại.");
                labels.Rows.Add(issued.Snapshot.LabelId, issued.QrText);
            }
            return labels;
        }

        private bool PreviewAndAuditPalletVouchers(DataTable palletRows)
        {
            DataTable labels = ProductionOutputPrintData.PreparePalletVouchers(palletRows);
            if (!labels.Columns.Contains("PalletId") || !labels.Columns.Contains("QrPayload"))
                throw new InvalidOperationException("Dữ liệu phiếu pallet FG thiếu PalletId hoặc QrPayload.");

            var subjects = new List<Tuple<long, string, long?, bool>>();
            bool hasPrior = false;
            foreach (DataRow row in labels.Rows)
            {
                long id = Convert.ToInt64(row["PalletId"], CultureInfo.InvariantCulture);
                string qr = Convert.ToString(row["QrPayload"], CultureInfo.InvariantCulture);
                if (string.IsNullOrWhiteSpace(qr)) throw new InvalidOperationException("Phiếu pallet FG thiếu QR.");
                DataTable history = HandlingUnitLabelService.LabelPrintHistoryForSubject("FG_OUTPUT_PALLET", id);
                long? replaces = LatestPrinted(history);
                bool needsReprint = replaces.HasValue || HandlingUnitLabelService.NeedsReprint(history);
                if (needsReprint) hasPrior = true;
                subjects.Add(Tuple.Create(id, qr, replaces, needsReprint));
            }

            string reason = null;
            string disposition = null;
            if (hasPrior)
            {
                reason = XtraInputBox.Show(
                    "Lý do in lại phiếu pallet: DAMAGED / FADED / UNREADABLE / LOST / PRINT_ERROR / OTHER",
                    "In lại phiếu pallet FG", "DAMAGED");
                if (string.IsNullOrWhiteSpace(reason)) return false;
                reason = reason.Trim().ToUpperInvariant();
                if (Array.IndexOf(new[] { "DAMAGED", "FADED", "UNREADABLE", "LOST", "PRINT_ERROR", "OTHER" }, reason) < 0)
                    throw new InvalidOperationException("Mã lý do in lại không hợp lệ.");
                disposition = XtraInputBox.Show(
                    "Cách xử lý phiếu cũ: REMOVED / DESTROYED / LOST / NOT_PRESENT / LEGACY_UNKNOWN (chỉ tem legacy)",
                    "Xử lý phiếu pallet cũ", "REMOVED");
                if (string.IsNullOrWhiteSpace(disposition)) return false;
                disposition = disposition.Trim().ToUpperInvariant();
                if (Array.IndexOf(new[] { "REMOVED", "DESTROYED", "LOST", "NOT_PRESENT", "LEGACY_UNKNOWN" }, disposition) < 0)
                    throw new InvalidOperationException("Cách xử lý phiếu cũ không hợp lệ.");
            }

            var printIds = new List<long>();
            try
            {
                foreach (Tuple<long, string, long?, bool> item in subjects)
                {
                    bool reprint = item.Item4;
                    DataTable request = HandlingUnitLabelService.RequestLabelPrintForSubject(
                        "FG_OUTPUT_PALLET", item.Item1, item.Item2, reprint ? "REPRINT" : "ORIGINAL",
                        reprint ? reason : null, null, reprint ? disposition : null, item.Item3,
                        FvnLabelCatalog.PalletCode, LabelLayoutStore.GetVersion(FvnLabelCatalog.PalletCode), 1,
                        "FG-OUTPUT-PALLET-" + item.Item1.ToString(CultureInfo.InvariantCulture) + "-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1) throw new InvalidOperationException("Không tạo được yêu cầu in phiếu pallet " + item.Item2 + ".");
                    printIds.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture));
                }

                bool sent;
                using (var report = LabelReportService.CreateReport(FvnLabelCatalog.PalletCode, labels))
                    sent = Preview(report);
                if (!sent)
                {
                    CompleteCartonPrintRequests(printIds, "CANCELLED", null, Environment.MachineName, null);
                    return false;
                }

                bool confirmed = XtraMessageBox.Show(this,
                    "Máy in đã in đủ " + labels.Rows.Count + " phiếu pallet và QR đọc được chưa?",
                    "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (confirmed)
                    CompleteCartonPrintRequests(printIds, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(), Environment.MachineName, null);
                else
                    CompleteCartonPrintRequests(printIds, "FAILED", null, Environment.MachineName, "Người vận hành xác nhận phiếu in thiếu hoặc QR không đọc được.");
                return confirmed;
            }
            catch (Exception ex)
            {
                try { CompleteCartonPrintRequests(printIds, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { /* pending rows remain visible for reconciliation */ }
                throw new InvalidOperationException("Không hoàn tất in phiếu pallet FG: " + ex.Message, ex);
            }
        }

        private static long? LatestPrinted(DataTable history)
        {
            if (history == null || !history.Columns.Contains("LabelPrintId") || !history.Columns.Contains("PrintStatus")) return null;
            foreach (DataRow row in history.Rows)
                if ((string.Equals(Convert.ToString(row["PrintStatus"], CultureInfo.InvariantCulture), "PRINTED", StringComparison.OrdinalIgnoreCase) || string.Equals(Convert.ToString(row["PrintStatus"], CultureInfo.InvariantCulture), "LEGACY_UNK", StringComparison.OrdinalIgnoreCase)))
                    return Convert.ToInt64(row["LabelPrintId"], CultureInfo.InvariantCulture);
            return null;
        }

        private bool PreviewAndAuditCartonLabels(DataTable cartonRows)
        {
            DataTable labels = ProductionOutputPrintData.PrepareCartons(cartonRows);
            if (!labels.Columns.Contains("QrPayload"))
                throw new InvalidOperationException("Dữ liệu tem thùng FG thiếu QrPayload.");
            var requests = new List<long>();
            var items = new List<Tuple<string, long?, bool>>();
            bool hasPriorPrint = false;
            foreach (DataRow row in labels.Rows)
            {
                string qr = Convert.ToString(row["QrPayload"], CultureInfo.InvariantCulture);
                if (string.IsNullOrWhiteSpace(qr)) throw new InvalidOperationException("Một thùng FG chưa có QR HU.");
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(qr);
                long? replaces = null;
                if (history.Columns.Contains("LabelPrintId") && history.Columns.Contains("PrintStatus"))
                    foreach (DataRow h in history.Rows)
                        if (string.Equals(Convert.ToString(h["PrintStatus"], CultureInfo.InvariantCulture), "PRINTED", StringComparison.OrdinalIgnoreCase))
                        {
                            replaces = Convert.ToInt64(h["LabelPrintId"], CultureInfo.InvariantCulture);
                            break;
                        }
                bool needsReprint = replaces.HasValue || HandlingUnitLabelService.NeedsReprint(history);
                if (needsReprint) hasPriorPrint = true;
                items.Add(Tuple.Create(qr, replaces, needsReprint));
            }

            string reason = null;
            string disposition = null;
            if (hasPriorPrint)
            {
                reason = XtraInputBox.Show(
                    "Mã lý do cho tem đã in: DAMAGED / FADED / UNREADABLE / LOST / PRINT_ERROR / OTHER",
                    "In lại tem thùng FG", "DAMAGED");
                if (string.IsNullOrWhiteSpace(reason)) return false;
                reason = reason.Trim().ToUpperInvariant();
                if (Array.IndexOf(new[] { "DAMAGED", "FADED", "UNREADABLE", "LOST", "PRINT_ERROR", "OTHER" }, reason) < 0)
                    throw new InvalidOperationException("Mã lý do in lại không hợp lệ.");
                disposition = XtraInputBox.Show(
                    "Cách xử lý tem cũ: REMOVED / DESTROYED / LOST / NOT_PRESENT / LEGACY_UNKNOWN (chỉ tem legacy)",
                    "Xử lý tem cũ FG", "REMOVED");
                if (string.IsNullOrWhiteSpace(disposition)) return false;
                disposition = disposition.Trim().ToUpperInvariant();
                if (Array.IndexOf(new[] { "REMOVED", "DESTROYED", "LOST", "NOT_PRESENT", "LEGACY_UNKNOWN" }, disposition) < 0)
                    throw new InvalidOperationException("Cách xử lý tem cũ không hợp lệ.");
            }

            try
            {
                foreach (Tuple<string, long?, bool> item in items)
                {
                    bool reprint = item.Item3;
                    DataTable request = HandlingUnitLabelService.RequestLabelPrint(
                        item.Item1, reprint ? "REPRINT" : "ORIGINAL", reprint ? reason : null,
                        reprint ? disposition : null, item.Item2, FvnLabelCatalog.CartonCode, LabelLayoutStore.GetVersion(FvnLabelCatalog.CartonCode), 1,
                        "FG-OUTPUT-CARTON-" + Guid.NewGuid().ToString("N"));
                    if (request.Rows.Count != 1) throw new InvalidOperationException("Không tạo được yêu cầu in cho QR " + item.Item1 + ".");
                    requests.Add(Convert.ToInt64(request.Rows[0]["LabelPrintId"], CultureInfo.InvariantCulture));
                }

                bool printed;
                using (var report = LabelReportService.CreateReport(FvnLabelCatalog.CartonCode, labels))
                    printed = Preview(report);
                if (printed)
                {
                    string printer = HandlingUnitLabelService.GetDefaultPrinterName();
                    CompleteCartonPrintRequests(requests, "PRINTED", printer, Environment.MachineName, null);
                }
                else
                    CompleteCartonPrintRequests(requests, "CANCELLED", null, Environment.MachineName, null);
                return printed;
            }
            catch (Exception ex)
            {
                try { CompleteCartonPrintRequests(requests, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { /* terminal records are immutable; pending requests remain visible for reconciliation */ }
                throw new InvalidOperationException("Không hoàn tất in tem thùng FG: " + ex.Message, ex);
            }
        }

        private static void CompleteCartonPrintRequests(IEnumerable<long> ids, string status, string printer, string workstation, string failure)
        {
            foreach (long id in ids)
                HandlingUnitLabelService.CompleteLabelPrint(id, status, printer, workstation, failure);
        }

        private static bool Preview(XtraReport report)
        {
            bool printed = false;
            report.PrintingSystem.EndPrint += (s, e) => printed = true;
            new ReportPrintTool(report).ShowPreviewDialog();
            return printed;
        }

        private static string JsonString(string value)
        {
            if (string.IsNullOrEmpty(value)) return "null";
            return "\"" + value.Replace("\\", "\\\\").Replace("\"", "\\\"")
                .Replace("\r", "\\r").Replace("\n", "\\n").Replace("\t", "\\t") + "\"";
        }
    }
}
