using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using PCTP.Security;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Quy cách thùng / palet của THÀNH PHẨM (MES.FVN_ProductionPackSpec, theo Site + PartNo), là nguồn mà màn phân chia đọc.
    /// Không phải MES.FVN_PackagingSpec của màn "Quy cách đóng gói" linh kiện.
    /// </summary>
    public sealed class FormProductionPackSpecDialog : XtraForm
    {
        private readonly string _site;
        private readonly string _part;
        private readonly SpinEdit _carton = new SpinEdit();
        private readonly SpinEdit _pallet = new SpinEdit();

        public FormProductionPackSpecDialog(string siteCode, string partNo, string customer, string salesPart, string destination)
        {
            _site = (siteCode ?? string.Empty).Trim();
            _part = (partNo ?? string.Empty).Trim();
            if (_site.Length == 0 || _part.Length == 0) throw new ArgumentException("Thiếu Site hoặc PartNo.");

            Text = "Quy cách đóng gói thành phẩm";
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ClientSize = new Size(560, 340);

            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 9, Padding = new Padding(12) };
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 140));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            for (int i = 0; i < 7; i++) grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            grid.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));

            AddRow(grid, 0, "Site", ReadOnlyText(_site));
            AddRow(grid, 1, "Mã hàng (PartNo)", ReadOnlyText(_part));
            AddRow(grid, 2, "Khách hàng", ReadOnlyText(customer));
            AddRow(grid, 3, "Sales Part", ReadOnlyText(salesPart));
            AddRow(grid, 4, "Kho nhận", ReadOnlyText(destination));
            foreach (SpinEdit edit in new[] { _carton, _pallet })
            {
                edit.Properties.IsFloatValue = false;
                edit.Properties.MinValue = 0;
                edit.Properties.MaxValue = 9999;
            }
            AddRow(grid, 5, "SL / thùng *", _carton);
            AddRow(grid, 6, "SL / palet (0 = không)", _pallet);

            var note = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None };
            note.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            note.Appearance.ForeColor = Color.Firebrick;
            note.Text = "Quy cách áp cho mã hàng tại Site, dùng chung cho mọi khách hàng / kho nhận " +
                "(trừ đích có quy cách riêng trong Destination Rule).";
            grid.Controls.Add(note, 0, 7);
            grid.SetColumnSpan(note, 2);

            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
            var cancel = new SimpleButton { Text = "Đóng", Width = 100, DialogResult = DialogResult.Cancel };
            var save = new SimpleButton { Text = "Lưu", Width = 100 };
            save.Enabled = UserSession.Current != null && UserSession.Current.HasPermission("MES.PRODUCTION_EXECUTION", "APPROVE");
            if (!save.Enabled) note.Text += " Cần quyền MES.PRODUCTION_EXECUTION / APPROVE để lưu.";
            save.Click += (s, e) => Save();
            bar.Controls.Add(cancel);
            bar.Controls.Add(save);
            grid.Controls.Add(bar, 0, 8);
            grid.SetColumnSpan(bar, 2);
            Controls.Add(grid);
            AcceptButton = save;
            CancelButton = cancel;

            Load += (s, e) => LoadSpec();
        }

        private void LoadSpec()
        {
            try
            {
                DataRow row = ProductionConsoleRepository.GetPackSpec(_site, _part);
                if (row == null) return;
                _carton.Value = Convert.ToInt32(row["QtyPerCarton"]);
                _pallet.Value = row["QtyPerPallet"] == DBNull.Value ? 0 : Convert.ToInt32(row["QtyPerPallet"]);
            }
            catch (Exception ex) { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text); }
        }

        private void Save()
        {
            int carton = Convert.ToInt32(_carton.Value);
            int pallet = Convert.ToInt32(_pallet.Value);
            if (carton <= 0 || (pallet > 0 && pallet < carton))
            {
                XtraMessageBox.Show(this, "SL / thùng phải > 0; SL / palet (nếu có) không được nhỏ hơn SL / thùng.", Text,
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            try
            {
                ProductionConsoleRepository.SavePackSpec(_site, _part, carton, pallet > 0 ? (int?)pallet : null);
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private static TextEdit ReadOnlyText(string value)
        {
            var edit = new TextEdit { Text = value ?? string.Empty };
            edit.Properties.ReadOnly = true;
            return edit;
        }

        private static void AddRow(TableLayoutPanel grid, int row, string caption, Control editor)
        {
            grid.Controls.Add(new LabelControl { Text = caption, Anchor = AnchorStyles.Left }, 0, row);
            editor.Dock = DockStyle.Fill;
            grid.Controls.Add(editor, 1, row);
        }
    }
}
