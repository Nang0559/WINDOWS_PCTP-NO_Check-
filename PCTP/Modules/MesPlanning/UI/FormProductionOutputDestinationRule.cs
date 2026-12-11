using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Cấu hình kho đích. Có CustomerNo: rule của khách (Part trống = mọi Part).
    /// Không CustomerNo: rule chung của Part, hoặc kho thành phẩm mặc định của Site khi Part cũng trống.
    /// </summary>
    public sealed class FormProductionOutputDestinationRule : XtraForm
    {
        private readonly TextBox _site = new TextBox(), _part = new TextBox(), _customer = new TextBox(),
            _catalog = new TextBox(), _carton = new TextBox(), _pallet = new TextBox();
        private readonly ComboBox _slot = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList };
        private readonly DateTimePicker _from = new DateTimePicker { Format = DateTimePickerFormat.Short };
        private readonly DateTimePicker _to = new DateTimePicker { Format = DateTimePickerFormat.Short, ShowCheckBox = true, Checked = false };
        private readonly CheckBox _active = new CheckBox { Checked = true };
        private readonly DataGridView _grid = new DataGridView();
        private long? _ruleId;

        public FormProductionOutputDestinationRule(string siteCode)
        {
            Text = "Kho đích thành phẩm (Part trống = mọi Part; Part và CustomerNo trống = kho mặc định Site)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 640);
            _site.Text = siteCode ?? string.Empty;

            var fields = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true };
            Add(fields, "Site", _site); Add(fields, "Part", _part); Add(fields, "CustomerNo", _customer);
            Add(fields, "CatalogNo", _catalog); Add(fields, "Kho FG", _slot); Add(fields, "SL/thùng", _carton);
            Add(fields, "SL/pallet", _pallet); Add(fields, "Từ ngày", _from); Add(fields, "Đến ngày", _to);
            Add(fields, "Hiệu lực", _active);
            AddButton(fields, "TẢI", Reload);
            AddButton(fields, "RULE MỚI", () => { _ruleId = null; _part.Text = _customer.Text = _catalog.Text = _carton.Text = _pallet.Text = string.Empty; });
            AddButton(fields, "LƯU", Save);

            _grid.Dock = DockStyle.Fill;
            _grid.ReadOnly = true;
            _grid.AllowUserToAddRows = false;
            _grid.SelectionMode = DataGridViewSelectionMode.FullRowSelect;
            _grid.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill;
            _grid.CellClick += (s, e) => { if (e.RowIndex >= 0) Pick(); };
            Controls.Add(_grid);
            Controls.Add(fields);
            Shown += (s, e) => { if (_site.Text.Length > 0) Run(Reload); };
        }

        private static void Add(Control panel, string caption, Control editor)
        {
            var box = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.TopDown };
            box.Controls.Add(new Label { Text = caption, AutoSize = true });
            editor.Width = 140;
            box.Controls.Add(editor);
            panel.Controls.Add(box);
        }

        private void AddButton(Control panel, string text, Action action)
        {
            var button = new SimpleButton { Text = text, Width = 110, Height = 36, Margin = new Padding(6, 12, 0, 0) };
            button.Click += (s, e) => Run(action);
            panel.Controls.Add(button);
        }

        private void Run(Action action)
        {
            try { action(); }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private string Site { get { return _site.Text.Trim().ToUpperInvariant(); } }

        private void Reload()
        {
            DataTable slots = ProductionOutputRepository.GetFgSlots(Site);
            slots.Columns.Add("Display", typeof(string), "LocationNo + ' | Slot ' + SlotId");
            _slot.DataSource = slots;
            _slot.DisplayMember = "Display";
            _slot.ValueMember = "SlotId";
            _grid.DataSource = ProductionOutputRepository.GetDestinationRules(Site);
            _ruleId = null;
        }

        private void Pick()
        {
            var view = _grid.CurrentRow == null ? null : _grid.CurrentRow.DataBoundItem as DataRowView;
            if (view == null) return;
            _ruleId = Convert.ToInt64(view["RuleId"]);
            _part.Text = Convert.ToString(view["PartNo"]);
            _customer.Text = Convert.ToString(view["CustomerNo"]);
            _catalog.Text = Convert.ToString(view["CatalogNo"]);
            _slot.SelectedValue = view["DestinationSlotId"];
            _carton.Text = Convert.ToString(view["QtyPerCarton"]);
            _pallet.Text = Convert.ToString(view["QtyPerPallet"]);
            _from.Value = Convert.ToDateTime(view["EffectiveFrom"]);
            _to.Checked = view["EffectiveTo"] != DBNull.Value;
            if (_to.Checked) _to.Value = Convert.ToDateTime(view["EffectiveTo"]);
            _active.Checked = Convert.ToBoolean(view["IsActive"]);
        }

        private static string Text0(TextBox box)
        {
            return string.IsNullOrWhiteSpace(box.Text) ? null : box.Text.Trim();
        }

        private static int? Number(TextBox box)
        {
            return string.IsNullOrWhiteSpace(box.Text) ? (int?)null : int.Parse(box.Text.Trim());
        }

        private void Save()
        {
            if (_slot.SelectedValue == null) throw new InvalidOperationException("Bấm TẢI rồi chọn kho FG.");
            ProductionOutputRepository.SaveDestinationRule(_ruleId, Site, Text0(_part), Text0(_customer), Text0(_catalog),
                Convert.ToInt32(_slot.SelectedValue), Number(_carton), Number(_pallet), _from.Value,
                _to.Checked ? _to.Value.Date : (DateTime?)null, _active.Checked);
            Reload();
        }
    }
}
