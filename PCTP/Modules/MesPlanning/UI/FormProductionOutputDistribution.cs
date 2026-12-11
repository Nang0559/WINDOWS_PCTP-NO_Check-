using System;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Text;
using System.Windows.Forms;
using PCTP.Modules.MesPlanning;
using DevExpress.XtraEditors;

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
            public int RuleCount;
            public int DestinationSlotId;
            public int QtyPerCarton;
            public int QtyPerPallet;
            public override string ToString() { return Text; }
        }

        private readonly IProductionExecutionService _service;
        private readonly long _operationExecutionId;
        private readonly long _productionLotId;
        private readonly decimal _goodQty;
        private readonly string _actor;
        private readonly ComboBox _customer = new ComboBox();
        private readonly ComboBox _salesPart = new ComboBox();
        private readonly ComboBox _destination = new ComboBox();
        private readonly TextBox _quantity = new TextBox();
        private readonly DataGridView _grid = new DataGridView();
        private readonly Label _summary = new Label();
        private readonly DataTable _lines = new DataTable();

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

            Text = "Phân chia sản lượng OK theo khách hàng / kho nhận";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1120, 680);
            MinimumSize = new Size(900, 560);

            BuildUi();
            LoadCandidates();
        }

        private void BuildUi()
        {
            _lines.Columns.Add("LineNo", typeof(int));
            _lines.Columns.Add("CustomerNo", typeof(string));
            _lines.Columns.Add("CatalogNo", typeof(string));
            _lines.Columns.Add("CustomerPartNo", typeof(string));
            _lines.Columns.Add("DestinationSlotId", typeof(int));
            _lines.Columns.Add("DestinationText", typeof(string));
            _lines.Columns.Add("Qty", typeof(decimal));
            _lines.Columns.Add("QtyPerCarton", typeof(int));
            _lines.Columns.Add("QtyPerPallet", typeof(int));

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
                combo.DropDownStyle = ComboBoxStyle.DropDownList;
            }
            _quantity.Dock = DockStyle.Fill;
            _quantity.TextAlign = HorizontalAlignment.Right;
            _quantity.Text = "0";
            _customer.SelectedIndexChanged += (s, e) => LoadSalesParts();
            _salesPart.SelectedIndexChanged += (s, e) => LoadDestinations();

            var add = new SimpleButton { Text = "THÊM DÒNG PHÂN CHIA", Dock = DockStyle.Right, Width = 190 };
            add.Click += (s, e) => AddLine();
            selectors.Controls.Add(add, 7, 1);

            _grid.Dock = DockStyle.Fill;
            _grid.ReadOnly = true;
            _grid.AllowUserToAddRows = false;
            _grid.AllowUserToDeleteRows = false;
            _grid.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill;
            _grid.SelectionMode = DataGridViewSelectionMode.FullRowSelect;
            _grid.DataSource = _lines;

            var remove = new SimpleButton { Text = "XÓA DÒNG ĐANG CHỌN", Dock = DockStyle.Left, Width = 190 };
            remove.Click += (s, e) =>
            {
                if (_grid.CurrentRow != null && _grid.CurrentRow.Index >= 0)
                    _lines.Rows.RemoveAt(_grid.CurrentRow.Index);
                Renumber();
                UpdateSummary();
            };
            _summary.Dock = DockStyle.Fill;
            _summary.TextAlign = ContentAlignment.MiddleRight;
            _summary.Font = new Font("Segoe UI", 10, FontStyle.Bold);

            var footer = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft, WrapContents = false };
            var save = new SimpleButton { Text = "LƯU PHÂN CHIA", Width = 170, Height = 34 };
            var cancel = new SimpleButton { Text = "ĐỂ TOÀN BỘ Ở WIP / ĐÓNG", Width = 230, Height = 34 };
            save.Click += (s, e) => SaveDistribution();
            cancel.Click += (s, e) => { DialogResult = DialogResult.Cancel; Close(); };
            footer.Controls.Add(save);
            footer.Controls.Add(cancel);

            root.Controls.Add(selectors, 0, 0);
            root.Controls.Add(_grid, 0, 1);
            var summaryPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1 };
            summaryPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 205));
            summaryPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            summaryPanel.Controls.Add(remove, 0, 0);
            summaryPanel.Controls.Add(_summary, 1, 0);
            root.Controls.Add(summaryPanel, 0, 2);
            root.Controls.Add(footer, 0, 3);
            Controls.Add(root);
            UpdateSummary();
        }

        private static void AddSelector(TableLayoutPanel panel, int column, string caption, Control editor)
        {
            panel.Controls.Add(new Label { Text = caption, Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft }, column, 0);
            panel.Controls.Add(editor, column, 1);
            panel.SetRowSpan(editor, 1);
        }

        private void LoadCandidates()
        {
            var candidates = _service.GetOutputCustomerCandidates(_productionLotId);
            _customer.Items.Clear();
            _customer.Items.Add(new Choice { Text = "Kho chung / không gắn khách hàng" });
            foreach (DataRow row in candidates.Rows)
            {
                string customerNo = Convert.ToString(row["CustomerNo"]);
                bool exists = false;
                foreach (Choice item in _customer.Items)
                    if (item.CustomerNo == customerNo) { exists = true; break; }
                if (!exists)
                    _customer.Items.Add(new Choice
                    {
                        CustomerNo = customerNo,
                        Text = Convert.ToString(row["CustomerName"]) + " (" + customerNo + ")"
                    });
            }
            _customer.SelectedIndex = 0;
            LoadSalesParts();
        }

        private void LoadSalesParts()
        {
            _salesPart.Items.Clear();
            _destination.Items.Clear();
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
                _salesPart.Items.Add(new Choice
                {
                    CustomerNo = customer.CustomerNo,
                    CatalogNo = Convert.ToString(row["CatalogNo"]),
                    CustomerPartNo = Convert.ToString(row["CustomerPartNo"]),
                    Text = Convert.ToString(row["CatalogNo"]) + " / " + Convert.ToString(row["CustomerPartNo"])
                });
            }
            if (_salesPart.Items.Count > 0) _salesPart.SelectedIndex = 0;
            else LoadDestinations();
        }

        private void LoadDestinations()
        {
            _destination.Items.Clear();
            var customer = _customer.SelectedItem as Choice;
            var sales = _salesPart.SelectedItem as Choice;
            string customerNo = customer == null ? null : customer.CustomerNo;
            string catalogNo = sales == null ? null : sales.CatalogNo;
            var destinations = _service.GetOutputDestinationCandidates(_productionLotId, customerNo, catalogNo);
            foreach (DataRow row in destinations.Rows)
            {
                _destination.Items.Add(new Choice
                {
                    CustomerNo = customerNo,
                    CatalogNo = catalogNo,
                    CustomerPartNo = sales == null ? null : sales.CustomerPartNo,
                    RuleId = Convert.ToInt64(row["RuleId"]),
                    RuleCount = row["MatchingRuleCount"] == DBNull.Value ? 0 : Convert.ToInt32(row["MatchingRuleCount"]),
                    DestinationSlotId = Convert.ToInt32(row["DestinationSlotId"]),
                    QtyPerCarton = row["QtyPerCarton"] == DBNull.Value ? 0 : Convert.ToInt32(row["QtyPerCarton"]),
                    QtyPerPallet = row["QtyPerPallet"] == DBNull.Value ? 0 : Convert.ToInt32(row["QtyPerPallet"]),
                    Text = Convert.ToString(row["LocationNo"]) + " | Slot " +
                           Convert.ToString(row["DestinationSlotId"]) + " | Carton " +
                           Convert.ToString(row["QtyPerCarton"]) + " / Pallet " +
                           Convert.ToString(row["QtyPerPallet"])
                });
            }
            if (_destination.Items.Count == 1) _destination.SelectedIndex = 0;
        }

        private void AddLine()
        {
            var customer = _customer.SelectedItem as Choice;
            var sales = _salesPart.SelectedItem as Choice;
            var destination = _destination.SelectedItem as Choice;
            if (destination == null || destination.RuleCount != 1)
            {
                XtraMessageBox.Show(this, "Không có đúng một rule kho FG đang hoạt động. Cần cấu hình hoặc xử lý mapping mơ hồ trước.",
                    "Không thể phân chia", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (customer != null && !string.IsNullOrWhiteSpace(customer.CustomerNo) && sales == null)
            {
                XtraMessageBox.Show(this, "Khách hàng đã chọn nhưng chưa chọn SalesPart/CrossReference.",
                    "Thiếu SalesPart", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            decimal qty;
            if (!decimal.TryParse(_quantity.Text, NumberStyles.Number, CultureInfo.CurrentCulture, out qty) || qty <= 0)
            {
                XtraMessageBox.Show(this, "Số lượng phân chia phải lớn hơn 0.", "Số lượng không hợp lệ",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (destination.QtyPerCarton <= 0 || destination.QtyPerPallet <= 0)
            {
                XtraMessageBox.Show(this, "Chưa có pack spec hợp lệ cho đích nhận này.", "Thiếu quy cách đóng gói",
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
            _lines.Rows.Add(lineNo, destination.CustomerNo ?? string.Empty, destination.CatalogNo ?? string.Empty,
                destination.CustomerPartNo ?? string.Empty, destination.DestinationSlotId, destination.Text,
                qty, destination.QtyPerCarton, destination.QtyPerPallet);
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
            _summary.Text = "OK: " + _goodQty.ToString("N3") + "    Đã phân chia: " +
                allocated.ToString("N3") + "    Tự giữ WIP: " + (_goodQty - allocated).ToString("N3");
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
                    .Append(",\"customerNo\":").Append(JsonString(Convert.ToString(row["CustomerNo"])))
                    .Append(",\"catalogNo\":").Append(JsonString(Convert.ToString(row["CatalogNo"])))
                    .Append(",\"customerPartNo\":").Append(JsonString(Convert.ToString(row["CustomerPartNo"])))
                    .Append(",\"qty\":").Append(Convert.ToDecimal(row["Qty"]).ToString(CultureInfo.InvariantCulture))
                    .Append("}");
            }
            json.Append("]");
            try
            {
                _service.SaveOutputDistribution(_operationExecutionId, json.ToString(), _actor, Guid.NewGuid().ToString("N"));
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Không lưu được phân chia", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private static string JsonString(string value)
        {
            if (string.IsNullOrEmpty(value)) return "null";
            return "\"" + value.Replace("\\", "\\\\").Replace("\"", "\\\"")
                .Replace("\r", "\\r").Replace("\n", "\\n").Replace("\t", "\\t") + "\"";
        }
    }
}
