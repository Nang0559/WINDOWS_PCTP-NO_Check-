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
    /// <summary>Khai báo rule: (Site, Khách hàng, Mã tồn/mã sản xuất) thuộc luồng 20-PART → slot FG đích.</summary>
    public sealed class FormCustomerOrderPartRules : XtraForm
    {
        private readonly CustomerOrderPartService _svc = new CustomerOrderPartService();
        private readonly string _site = AppSettingsSiteContext.Default.SiteCode;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private readonly TextEdit _filterCustomer = new TextEdit { Width = 110 };
        private readonly TextEdit _filterPart = new TextEdit { Width = 150 };
        private readonly TextEdit _customer = new TextEdit { Width = 110 };
        private readonly TextEdit _part = new TextEdit { Width = 170 };
        private readonly ComboBoxEdit _slot = new ComboBoxEdit { Width = 220 };
        private readonly CheckEdit _active = new CheckEdit { Text = "Đang dùng", Checked = true, Width = 90 };
        private DataTable _slots = new DataTable();

        public FormCustomerOrderPartRules()
        {
            _svc.DemandView(CustomerOrderPartService.RuleFn, _site);
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Rule PART → FG theo khách hàng (đơn hàng khách)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 620);
            BuildUi();
            Shown += (s, e) => { LoadSlots(); Reload(); };
        }

        private void BuildUi()
        {
            _grid.MainView = _view; _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.FocusedRowChanged += (s, e) => FillEditorFromRow();
            _slot.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;

            var filter = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 40, Padding = new Padding(6) };
            var reload = new SimpleButton { Text = "Tải lại", Width = 90, Height = 28 };
            reload.Click += (s, e) => Reload();
            filter.Controls.Add(new LabelControl { Text = "Khách:", Margin = new Padding(3, 8, 3, 0) });
            filter.Controls.Add(_filterCustomer);
            filter.Controls.Add(new LabelControl { Text = "Mã tồn:", Margin = new Padding(10, 8, 3, 0) });
            filter.Controls.Add(_filterPart);
            filter.Controls.Add(reload);

            var edit = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 46, Padding = new Padding(6) };
            var save = new SimpleButton { Text = "Lưu rule", Width = 100, Height = 28 };
            save.Click += (s, e) => Save();
            var fgDirect = new SimpleButton { Text = "Giao từ tồn FG", Width = 120, Height = 28 };
            fgDirect.ToolTip = "Đánh dấu mã này KHÔNG lấy từ 20-PART (giao thẳng từ tồn FG): dòng đơn sẽ ra FG_DIRECT thay vì NO_RULE.";
            fgDirect.Click += (s, e) => SaveFgDirect(true);
            var fgDirectOff = new SimpleButton { Text = "Bỏ \"giao từ FG\"", Width = 120, Height = 28 };
            fgDirectOff.Click += (s, e) => SaveFgDirect(false);
            edit.Controls.Add(new LabelControl { Text = "Khách:", Margin = new Padding(3, 8, 3, 0) });
            edit.Controls.Add(_customer);
            edit.Controls.Add(new LabelControl { Text = "Mã tồn (mã sản xuất):", Margin = new Padding(10, 8, 3, 0) });
            edit.Controls.Add(_part);
            edit.Controls.Add(new LabelControl { Text = "Slot FG đích:", Margin = new Padding(10, 8, 3, 0) });
            edit.Controls.Add(_slot);
            edit.Controls.Add(_active);
            edit.Controls.Add(save);
            edit.Controls.Add(fgDirect);
            edit.Controls.Add(fgDirectOff);

            Controls.Add(_grid); Controls.Add(edit); Controls.Add(filter); Controls.Add(_status);
        }

        private void LoadSlots()
        {
            try
            {
                _slots = _svc.ListFgSlots(_site);
                _slot.Properties.Items.Clear();
                foreach (DataRow r in _slots.Rows)
                    _slot.Properties.Items.Add(Convert.ToString(r["LocationNo"]) + " / Slot " + Convert.ToString(r["SlotNumber"]) + "  [#" + Convert.ToString(r["SlotId"]) + "]");
            }
            catch (Exception ex) { _status.Text = "Không tải được danh sách slot FG: " + ex.GetBaseException().Message; }
        }

        private int SelectedSlotId()
        {
            int idx = _slot.SelectedIndex;
            return idx >= 0 && idx < _slots.Rows.Count ? Convert.ToInt32(_slots.Rows[idx]["SlotId"]) : 0;
        }

        private void Reload()
        {
            try
            {
                DataTable t = _svc.ListRules(_site, _filterCustomer.Text, _filterPart.Text);
                _grid.DataSource = t;
                Cap("CustomerNo", "Khách"); Cap("CustomerName", "Tên khách"); Cap("PartNo", "Mã tồn"); Cap("PartDescription", "Mô tả");
                Cap("SlotNumber", "Slot"); Cap("DestinationSlotId", "SlotId FG"); Cap("IsActive", "Đang dùng");
                Cap("EffectiveFrom", "Hiệu lực từ"); Cap("UpdatedBy", "Người sửa"); Cap("UpdatedAtUtc", "Sửa lúc (UTC)");
                if (_view.Columns["SourceAreaCode"] != null) _view.Columns["SourceAreaCode"].Caption = "Khu nguồn";
                _view.BestFitColumns();
                _status.Text = t.Rows.Count + " rule. Chọn một dòng để sửa; mã tồn là mã sản xuất (đã qua liên kết mã khách → mã bán → mã sản xuất).";
            }
            catch (Exception ex) { _status.Text = "Không tải được rule: " + ex.GetBaseException().Message; }
        }

        private void FillEditorFromRow()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) return;
            _customer.Text = Convert.ToString(row["CustomerNo"]);
            _part.Text = Convert.ToString(row["PartNo"]);
            _active.Checked = row["IsActive"] != DBNull.Value && Convert.ToBoolean(row["IsActive"]);
            int slotId = row["DestinationSlotId"] == DBNull.Value ? 0 : Convert.ToInt32(row["DestinationSlotId"]);
            for (int i = 0; i < _slots.Rows.Count; i++)
                if (Convert.ToInt32(_slots.Rows[i]["SlotId"]) == slotId) { _slot.SelectedIndex = i; break; }
        }

        private void Save()
        {
            try
            {
                string customer = (_customer.Text ?? string.Empty).Trim(), part = (_part.Text ?? string.Empty).Trim();
                int slotId = SelectedSlotId();
                if (customer.Length == 0 || part.Length == 0 || slotId <= 0)
                { XtraMessageBox.Show(this, "Nhập khách hàng, mã tồn và chọn slot FG đích.", Text, MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
                _svc.SaveRule(_site, customer, part, slotId, _active.Checked);
                Reload();
                _status.Text = "Đã lưu rule " + customer + " / " + part + ". Upload lại đơn để tạo yêu cầu cho các dòng đang báo NO_RULE.";
            }
            catch (Exception ex)
            { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void SaveFgDirect(bool active)
        {
            try
            {
                string customer = (_customer.Text ?? string.Empty).Trim(), part = (_part.Text ?? string.Empty).Trim();
                if (customer.Length == 0 || part.Length == 0)
                { XtraMessageBox.Show(this, "Nhập khách hàng và mã tồn (mã sản xuất).", Text, MessageBoxButtons.OK, MessageBoxIcon.Information); return; }
                _svc.SaveSourcePolicy(_site, customer, part, active);
                _status.Text = (active ? "Đã đánh dấu giao từ tồn FG: " : "Đã bỏ đánh dấu giao từ tồn FG: ") + customer + " / " + part +
                               ". Upload lại đơn để cập nhật kết quả kiểm tra.";
            }
            catch (Exception ex)
            { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void Cap(string column, string caption) { if (_view.Columns[column] != null) _view.Columns[column].Caption = caption; }
    }
}
