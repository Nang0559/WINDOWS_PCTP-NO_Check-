using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Xem trước kế hoạch ghép LOT tự động trước khi đưa vào phiếu xuất. Chỉ hiển thị; DialogResult.OK = đồng ý đưa vào phiếu.</summary>
    internal sealed class FormGhepLotLinhKien : XtraForm
    {
        public FormGhepLotLinhKien(IList<ComponentLotLinePlan> plan)
        {
            Text = "Ghép LOT tự động theo phiếu yêu cầu";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 640);

            var lines = new DataTable();
            lines.Columns.Add("Mã linh kiện", typeof(string));
            lines.Columns.Add("Còn phải cấp", typeof(decimal));
            lines.Columns.Add("Ghép được", typeof(decimal));
            lines.Columns.Add("Thiếu", typeof(decimal));
            lines.Columns.Add("LOT ghép", typeof(string));
            lines.Columns.Add("Cảnh báo", typeof(string));

            var picks = new DataTable();
            picks.Columns.Add("Mã linh kiện", typeof(string));
            picks.Columns.Add("LOT", typeof(string));
            picks.Columns.Add("Mã thùng", typeof(string));
            picks.Columns.Add("Trong thùng", typeof(decimal));
            picks.Columns.Add("Lấy", typeof(decimal));
            picks.Columns.Add("Thao tác", typeof(string));

            foreach (ComponentLotLinePlan line in plan)
            {
                lines.Rows.Add(line.PartNo, line.Required, line.Planned, line.Shortage, line.LotChain, line.Warning);
                foreach (ComponentLotPick p in line.Picks)
                    picks.Rows.Add(p.PartNo, p.LotNo, p.ContainerCode, p.CartonQty, p.Qty,
                        p.NeedsSplit ? "Tách tem khi quét" : p.Qty < p.CartonQty ? "Lấy một phần thùng" : "Lấy nguyên thùng");
            }

            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(8) };
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 35));
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 65));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 48));
            layout.Controls.Add(Grid(lines), 0, 0);
            layout.Controls.Add(Grid(picks), 0, 1);

            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
            var close = new SimpleButton { Text = "ĐÓNG", Width = 110, Height = 34, DialogResult = DialogResult.Cancel };
            var apply = new SimpleButton
            {
                Text = "ĐƯA VÀO PHIẾU (chờ quét)",
                Width = 220,
                Height = 34,
                DialogResult = DialogResult.OK,
                Enabled = plan.Any(x => x.Picks.Count > 0)
            };
            bar.Controls.Add(close);
            bar.Controls.Add(apply);
            layout.Controls.Add(bar, 0, 2);
            Controls.Add(layout);
            CancelButton = close;
        }

        private static GridControl Grid(DataTable data)
        {
            var grid = new GridControl { Dock = DockStyle.Fill };
            var view = FvnGridLocalizer.Attach(new GridView(grid));
            grid.MainView = view;
            grid.DataSource = data;
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowGroupPanel = false;
            grid.HandleCreated += (s, e) => view.BestFitColumns();
            return grid;
        }
    }
}
