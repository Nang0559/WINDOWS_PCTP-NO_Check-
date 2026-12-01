using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using PCTP.Modules.GiaoHangKhach.Models;

namespace PCTP.Modules.GiaoHangKhach.HVN.Controls
{
    internal sealed class DeliverySessionPickerForm : Form
    {
        private readonly DataGridView _grid = new DataGridView();
        private DeliverySessionSelection _selected;

        private DeliverySessionPickerForm(DataTable sessions)
        {
            Text = "Chọn MES Delivery Session";
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(900, 420);
            Size = new Size(1100, 560);
            _grid.Dock = DockStyle.Fill;
            _grid.ReadOnly = true;
            _grid.AllowUserToAddRows = false;
            _grid.AllowUserToDeleteRows = false;
            _grid.MultiSelect = false;
            _grid.SelectionMode = DataGridViewSelectionMode.FullRowSelect;
            _grid.AutoGenerateColumns = true;
            _grid.DataSource = sessions ?? new DataTable();
            _grid.AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.DisplayedCells;
            _grid.SelectionChanged += (s, e) => ReadSelection();
            var footer = new Panel { Dock = DockStyle.Bottom, Height = 48 };
            var choose = new Button { Text = "Mở session", Width = 130, Height = 30, Anchor = AnchorStyles.Right | AnchorStyles.Top, Left = 790, Top = 8 };
            var cancel = new Button { Text = "Hủy", Width = 90, Height = 30, Anchor = AnchorStyles.Right | AnchorStyles.Top, Left = 930, Top = 8, DialogResult = DialogResult.Cancel };
            choose.Click += (s, e) => { ReadSelection(); if (_selected.HasValue) DialogResult = DialogResult.OK; };
            footer.Controls.Add(choose);
            footer.Controls.Add(cancel);
            Controls.Add(_grid);
            Controls.Add(footer);
            AcceptButton = choose;
            CancelButton = cancel;
            if (_grid.Rows.Count > 0) _grid.Rows[0].Selected = true;
            ReadSelection();
        }

        public static DeliverySessionSelection ShowPicker(IWin32Window owner, DataTable sessions)
        {
            if (sessions == null || sessions.Rows.Count == 0)
            {
                MessageBox.Show(owner, "Không có MES session OPEN/PREPARING trong Site/khách/ngày/MP-SP đã chọn.",
                    "MES Session", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return null;
            }
            using (var form = new DeliverySessionPickerForm(sessions))
                return form.ShowDialog(owner) == DialogResult.OK ? form._selected : null;
        }

        private void ReadSelection()
        {
            _selected = null;
            if (_grid.CurrentRow == null || _grid.CurrentRow.IsNewRow) return;
            object value = _grid.CurrentRow.Cells["DeliverySessionId"].Value;
            Guid id;
            if (value == null || !Guid.TryParse(Convert.ToString(value), out id) || id == Guid.Empty) return;
            DataRow row = (_grid.CurrentRow.DataBoundItem as DataRowView)?.Row;
            if (row == null) return;
            _selected = new DeliverySessionSelection(id,
                Convert.ToString(row["SiteCode"]), Convert.ToString(row["CustomerNo"]),
                Convert.ToDateTime(row["SessionDate"]), Convert.ToString(row["DeliveryMode"]));
        }
    }
}
