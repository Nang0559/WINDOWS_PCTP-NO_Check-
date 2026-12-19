using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Cấu hình kho đích. Có CustomerNo: rule của khách (Part trống = mọi Part).
    /// Không CustomerNo: rule chung của Part, hoặc kho thành phẩm mặc định của Site khi Part cũng trống.
    /// </summary>
    public sealed class FormProductionOutputDestinationRule : XtraForm
    {
        private readonly TextEdit _site = new TextEdit(), _part = new TextEdit(), _customer = new TextEdit(),
            _catalog = new TextEdit(), _carton = new TextEdit(), _pallet = new TextEdit();
        private readonly LookUpEdit _slot = new LookUpEdit();
        private readonly DateEdit _from = new DateEdit { DateTime = DateTime.Today };
        private readonly DateEdit _to = new DateEdit();
        private readonly CheckEdit _active = new CheckEdit { Checked = true, Text = "Đang dùng" };
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _gridView = FvnGridLocalizer.Attach(new GridView());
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

            _slot.Properties.NullText = string.Empty;
            _slot.Properties.Columns.Add(new LookUpColumnInfo("Display", "Kho FG"));
            _to.Properties.NullValuePrompt = "Không thời hạn";
            _to.EditValue = null;
            _grid.Dock = DockStyle.Fill;
            _grid.MainView = _gridView;
            _grid.ViewCollection.Add(_gridView);
            _gridView.OptionsBehavior.Editable = false;
            _gridView.OptionsView.ShowGroupPanel = false;
            _gridView.RowClick += (s, e) => Pick();
            Controls.Add(_grid);
            Controls.Add(fields);
            Shown += (s, e) => { if (_site.Text.Length > 0) Run(Reload); };
        }

        private static void Add(Control panel, string caption, Control editor)
        {
            var box = new FlowLayoutPanel { AutoSize = true, FlowDirection = FlowDirection.TopDown };
            box.Controls.Add(new LabelControl { Text = caption });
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

        private new string Site { get { return _site.Text.Trim().ToUpperInvariant(); } }

        private void Reload()
        {
            DataTable slots = ProductionOutputRepository.GetFgSlots(Site);
            slots.Columns.Add("Display", typeof(string), "LocationNo + ' | Slot ' + SlotId");
            _slot.Properties.DataSource = slots;
            _slot.Properties.DisplayMember = "Display";
            _slot.Properties.ValueMember = "SlotId";
            _slot.EditValue = null;
            _grid.DataSource = ProductionOutputRepository.GetDestinationRules(Site);
            _gridView.PopulateColumns();
            _ruleId = null;
        }

        private void Pick()
        {
            DataRow view = _gridView.GetFocusedDataRow();
            if (view == null) return;
            _ruleId = Convert.ToInt64(view["RuleId"]);
            _part.Text = Convert.ToString(view["PartNo"]);
            _customer.Text = Convert.ToString(view["CustomerNo"]);
            _catalog.Text = Convert.ToString(view["CatalogNo"]);
            _slot.EditValue = view["DestinationSlotId"];
            _carton.Text = Convert.ToString(view["QtyPerCarton"]);
            _pallet.Text = Convert.ToString(view["QtyPerPallet"]);
            _from.DateTime = Convert.ToDateTime(view["EffectiveFrom"]);
            _to.EditValue = view["EffectiveTo"] == DBNull.Value ? null : view["EffectiveTo"];
            _active.Checked = Convert.ToBoolean(view["IsActive"]);
        }

        private static string Text0(TextEdit box)
        {
            return string.IsNullOrWhiteSpace(box.Text) ? null : box.Text.Trim();
        }

        private static int? Number(TextEdit box)
        {
            return string.IsNullOrWhiteSpace(box.Text) ? (int?)null : int.Parse(box.Text.Trim());
        }

        private void Save()
        {
            if (_slot.EditValue == null) throw new InvalidOperationException("Bấm TẢI rồi chọn kho FG.");
            ProductionOutputRepository.SaveDestinationRule(_ruleId, Site, Text0(_part), Text0(_customer), Text0(_catalog),
                Convert.ToInt32(_slot.EditValue), Number(_carton), Number(_pallet), _from.DateTime.Date,
                _to.EditValue == null ? (DateTime?)null : _to.DateTime.Date, _active.Checked);
            Reload();
        }
    }
}
