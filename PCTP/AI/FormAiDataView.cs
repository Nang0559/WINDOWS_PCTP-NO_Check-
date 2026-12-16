using DevExpress.Utils;
using DevExpress.XtraCharts;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;

namespace PCTP.AI
{
    /// <summary>Bảng + biểu đồ cột cho một báo cáo của trợ lý (chỉ đọc), có nút xuất Excel.</summary>
    internal sealed class FormAiDataView : XtraForm
    {
        private const int ChartRows = 20;

        public FormAiDataView(AiReport report)
        {
            Text = report.Title;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 760);

            var grid = new GridControl { Dock = DockStyle.Fill };
            var view = new GridView();
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowGroupPanel = false;
            grid.DataSource = report.Table;

            DataTable top = report.Table.Clone();
            foreach (DataRow row in report.Table.Rows.Cast<DataRow>().Take(ChartRows)) top.ImportRow(row);
            var chart = new ChartControl { Dock = DockStyle.Fill };
            ViewType type = report.ChartType switch
            {
                "line" => ViewType.Line, "pie" => ViewType.Pie, "area" => ViewType.Area,
                "stacked" => ViewType.StackedBar, _ => ViewType.Bar
            };
            // Biểu đồ tròn chỉ có một chuỗi số.
            foreach (string column in report.ChartColumns.Take(type == ViewType.Pie ? 1 : 8))
            {
                var series = new Series(column, type) { DataSource = top, ArgumentDataMember = report.ArgumentColumn };
                series.ValueDataMembers.AddRange(column);
                chart.Series.Add(series);
            }
            chart.Legend.Visibility = DefaultBoolean.True;
            chart.Titles.Add(new ChartTitle
            {
                Text = report.Table.Rows.Count > ChartRows ? report.Title + " (" + ChartRows + " dòng đầu)" : report.Title
            });

            var split = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = false, SplitterPosition = 420 };
            split.Panel1.Controls.Add(chart);
            split.Panel2.Controls.Add(grid);

            var export = new SimpleButton { Text = "Xuất Excel", Dock = DockStyle.Bottom, Height = 32 };
            export.Click += (s, e) =>
            {
                using (var dialog = new SaveFileDialog { Filter = "Excel (*.xlsx)|*.xlsx", FileName = "BaoCao-PCTP.xlsx" })
                    if (dialog.ShowDialog(this) == DialogResult.OK) view.ExportToXlsx(dialog.FileName);
            };
            // Báo cáo không có cột số để vẽ thì chỉ hiện bảng.
            if (report.ChartColumns.Length == 0) split.PanelVisibility = SplitPanelVisibility.Panel2;
            Controls.Add(split);
            Controls.Add(export);
        }
    }
}
