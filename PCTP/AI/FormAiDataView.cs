using DevExpress.Utils;
using DevExpress.XtraCharts;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;

namespace PCTP.AI
{
    /// <summary>Thẻ KPI + biểu đồ + bảng cho một báo cáo của trợ lý (chỉ đọc), có nút xuất Excel.</summary>
    internal sealed class FormAiDataView : XtraForm
    {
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

            var split = new SplitContainerControl { Dock = DockStyle.Fill, Horizontal = false, SplitterPosition = 420 };
            split.Panel1.Controls.Add(CreateChart(report));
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
            if (report.Kpis != null && report.Kpis.Count > 0) Controls.Add(CreateKpis(report.Kpis));
        }

        private static Control CreateKpis(IList<KeyValuePair<string, string>> kpis)
        {
            var panel = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 72, AutoScroll = true, WrapContents = false };
            foreach (var kpi in kpis)
                panel.Controls.Add(new Label
                {
                    Text = kpi.Key + "\r\n" + kpi.Value,
                    Size = new Size(180, 52),
                    Margin = new Padding(8),
                    TextAlign = ContentAlignment.MiddleCenter,
                    BorderStyle = BorderStyle.FixedSingle,
                    Font = new Font("Segoe UI", 11F, FontStyle.Bold)
                });
            return panel;
        }

        internal static ChartControl CreateChart(AiReport report)
        {
            int maxRows = report.MaxChartRows > 0 ? report.MaxChartRows : 20;
            DataTable top = report.Table.Clone();
            foreach (DataRow row in report.Table.Rows.Cast<DataRow>().Take(maxRows)) top.ImportRow(row);
            var chart = new ChartControl { Dock = DockStyle.Fill };
            ViewType type = report.ChartType switch
            {
                "line" => ViewType.Line, "pie" => ViewType.Pie, "donut" => ViewType.Doughnut, "area" => ViewType.Area,
                "stacked" => ViewType.StackedBar, _ => ViewType.Bar
            };
            bool round = type == ViewType.Pie || type == ViewType.Doughnut;
            string[] percent = report.PercentColumns ?? new string[0];

            // Biểu đồ tròn chỉ có một chuỗi số. Cột % vẽ sau, thành đường trên trục phụ.
            foreach (string column in report.ChartColumns.Where(c => !percent.Contains(c)).Take(round ? 1 : 8))
            {
                var series = new Series(column, type) { DataSource = top, ArgumentDataMember = report.ArgumentColumn };
                series.ValueDataMembers.AddRange(column);
                if (round) series.LegendTextPattern = "{A}: {V}";
                chart.Series.Add(series);
            }
            if (!round && percent.Length > 0 && chart.Diagram is XYDiagram diagram)
            {
                var axis = new SecondaryAxisY("%");
                diagram.SecondaryAxesY.Add(axis);
                foreach (string column in percent)
                {
                    var series = new Series(column, ViewType.Line) { DataSource = top, ArgumentDataMember = report.ArgumentColumn };
                    series.ValueDataMembers.AddRange(column);
                    chart.Series.Add(series);
                    var line = (LineSeriesView)series.View;
                    line.AxisY = axis;
                    line.MarkerVisibility = DefaultBoolean.True;
                }
            }
            chart.Legend.Visibility = DefaultBoolean.True;
            chart.Titles.Add(new ChartTitle
            {
                Text = report.Table.Rows.Count > maxRows ? report.Title + " (" + maxRows + " dòng đầu)" : report.Title
            });
            return chart;
        }
    }

    /// <summary>Nhiều báo cáo trên một màn: mỗi ô một biểu đồ, nhấp đúp để mở bảng số liệu.</summary>
    internal sealed class FormAiDashboard : XtraForm
    {
        public FormAiDashboard(IList<AiReport> reports)
        {
            Text = "Dashboard PCTP (nhấp đúp biểu đồ để xem số liệu)";
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            int rows = (reports.Count + 1) / 2;
            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = rows };
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            layout.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            for (int i = 0; i < rows; i++) layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100f / rows));
            for (int i = 0; i < reports.Count; i++)
            {
                AiReport report = reports[i];
                ChartControl chart = FormAiDataView.CreateChart(report);
                chart.DoubleClick += (s, e) => new FormAiDataView(report).Show(this);
                layout.Controls.Add(chart, i % 2, i / 2);
            }
            Controls.Add(layout);
        }
    }
}
