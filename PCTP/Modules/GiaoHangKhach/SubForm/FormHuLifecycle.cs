using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Runtime.Versioning;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraReports.UI;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Modules.MesPlanning;
using PCTP.Shared.Common;
using PCTP.Shared.Helpers;
using PCTP.Shared.Labels;
using PCTP.Shared.MesControls;
using PCTP.Shared.Models;

namespace PCTP.Modules.GiaoHangKhach.SubForm
{
    /// <summary>
    /// Sổ vòng đời HU DÙNG CHUNG cho thành phẩm và linh kiện: cùng bố cục, cùng truy vấn (HuLifecycleService), chỉ khác HuDomain.
    /// Người gọi (menu) kiểm quyền HU.FG / HU.COMPONENT trước khi mở; form không tự kiểm quyền để không làm sập các luồng nhúng khác.
    /// </summary>
    [SupportedOSPlatform("windows")]
    public class FormHuLifecycle : XtraForm
    {
        private readonly string _site;
        private readonly PCTP.Shared.HuDomainProfile _profile;
        private readonly GridControl _huGrid = new GridControl();
        private readonly GridControl _eventGrid = new GridControl();
        private readonly GridView _huView;
        private readonly GridView _eventView;
        private readonly LabelControl _summary = new LabelControl();
        private DataTable _huRows;
        private DataTable _events;
        private DataTable _lineage;

        public FormHuLifecycle(PCTP.Shared.HuDomain domain, string site)
        {
            if (string.IsNullOrWhiteSpace(site)) throw new ArgumentException("Thiếu Site.", nameof(site));
            _profile = PCTP.Shared.HuDomainProfile.For(domain);
            _site = site.Trim();
            _huView = FvnGridLocalizer.Attach(new GridView(_huGrid));
            _eventView = FvnGridLocalizer.Attach(new GridView(_eventGrid));

            Text = "VÒNG ĐỜI THÙNG " + _profile.Title.ToUpperInvariant() + " — " + _site;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1050, 650);

            Configure(_huGrid, _huView);
            Configure(_eventGrid, _eventView);

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(4) };
            var refresh = new SimpleButton { Text = "LÀM MỚI", Width = 110, Height = 30 };
            refresh.Click += (s, e) => Reload();
            var history = new SimpleButton { Text = "LỊCH SỬ IN TEM HU ĐANG CHỌN", Width = 240, Height = 30 };
            history.Click += (s, e) => OpenSelectedPrintHistory();
            var allEvents = new SimpleButton { Text = "HIỆN TẤT CẢ SỰ KIỆN", Width = 175, Height = 30 };
            allEvents.Click += (s, e) =>
            {
                if (_events != null) _events.DefaultView.RowFilter = string.Empty;
                _summary.Text = "Đang xem toàn bộ sự kiện vòng đời HU " + _profile.Title + " tại Site " + _site + ".";
            };
            var close = new SimpleButton { Text = "ĐÓNG", Width = 100, Height = 30 };
            close.Click += (s, e) => Close();
            bar.Controls.Add(refresh);
            bar.Controls.Add(history);
            bar.Controls.Add(allEvents);
            bar.Controls.Add(close);

            // SplitContainer chưa có kích thước thực khi dựng form; gán SplitterDistance=300
            // tại đây có thể vượt Height mặc định và ném ArgumentOutOfRangeException.
            // Khởi tạo với khoảng cách mặc định hợp lệ, sau khi form hiển thị mới đặt kích thước.
            var split = new SplitContainer
            {
                Dock = DockStyle.Fill,
                Orientation = Orientation.Horizontal,
                Panel1MinSize = 0,
                Panel2MinSize = 0
            };
            split.Panel1.Controls.Add(_huGrid);
            split.Panel2.Controls.Add(_eventGrid);

            _summary.Dock = DockStyle.Bottom;
            _summary.Height = 36;
            _summary.Padding = new Padding(8, 4, 4, 4);
            _summary.Text = "Chọn một HU để xem các sự kiện của toàn bộ lineage. Mỗi lần tách/ghép tạo HU mới; QR cũ được giữ trong lịch sử.";

            this.Controls.Add(split);
            this.Controls.Add(_summary);
            this.Controls.Add(bar);
            _huView.FocusedRowChanged += (s, e) => FilterEventsForSelectedHu();
            _huView.DoubleClick += (s, e) => OpenSelectedPrintHistory();
            Shown += (s, e) =>
            {
                // Lúc Shown, Dock layout đã cấp kích thước thực cho SplitContainer.
                // Giữ tối thiểu 140 px cho mỗi vùng và đặt vùng HU phía trên khoảng 300 px.
                BeginInvoke((MethodInvoker)(() =>
                {
                    int minPane = 140;
                    int maxDistance = split.Height - split.SplitterWidth - minPane;
                    if (maxDistance < minPane) return;
                    split.SplitterDistance = Math.Max(minPane, Math.Min(300, maxDistance));
                    split.Panel1MinSize = minPane;
                    split.Panel2MinSize = minPane;
                }));
                Reload();
            };
        }

        private static void Configure(GridControl grid, GridView view)
        {
            grid.Dock = DockStyle.Fill;
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.GridControl = grid;
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ShowAutoFilterRow = true;
            view.OptionsView.ColumnAutoWidth = false;
            view.OptionsView.EnableAppearanceEvenRow = true;
            view.OptionsSelection.EnableAppearanceFocusedCell = false;
            view.OptionsFind.AlwaysVisible = true;
            view.OptionsFind.FindNullPrompt = "Nhập nội dung cần tìm...";
        }

        private void Reload()
        {
            try
            {
                DataSet data = HuLifecycleService.Load(_site, _profile.Domain);
                if (data == null || data.Tables.Count != 3)
                    throw new InvalidOperationException("Thiếu dữ liệu sổ HU, sự kiện hoặc lineage.");
                _huRows = data.Tables[0];
                _events = data.Tables[1];
                _lineage = data.Tables[2];
                _huGrid.DataSource = _huRows;
                _eventGrid.DataSource = _events;
                FvnGridLocalizer.Apply(_huView);
                FvnGridLocalizer.Apply(_eventView);
                _summary.Text = "Site " + _site + " | " + _huRows.Rows.Count + " HU " + _profile.Title + " | "
                    + _events.Rows.Count + " sự kiện | " + _lineage.Rows.Count + " liên kết lineage.";
                if (_huView.RowCount > 0)
                {
                    _huView.FocusedRowHandle = 0;
                    FilterEventsForSelectedHu();
                }
                else if (_events != null) _events.DefaultView.RowFilter = string.Empty;
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không tải được sổ vòng đời HU " + _profile.Title + ": " + ex.GetBaseException().Message,
                    Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void FilterEventsForSelectedHu()
        {
            if (_events == null || !_events.Columns.Contains("HandlingUnitId")) return;
            int row = _huView.FocusedRowHandle;
            if (row < 0)
            {
                _events.DefaultView.RowFilter = string.Empty;
                return;
            }
            object selected = _huView.GetRowCellValue(row, "HandlingUnitId");
            if (selected == null || selected == DBNull.Value) return;
            long selectedId = Convert.ToInt64(selected, CultureInfo.InvariantCulture);
            var related = new HashSet<long> { selectedId };
            bool changed;
            do
            {
                changed = false;
                if (_lineage == null) break;
                foreach (DataRow edge in _lineage.Rows)
                {
                    if (edge.IsNull("SourceHandlingUnitId") || edge.IsNull("OutputHandlingUnitId")) continue;
                    long source = Convert.ToInt64(edge["SourceHandlingUnitId"], CultureInfo.InvariantCulture);
                    long output = Convert.ToInt64(edge["OutputHandlingUnitId"], CultureInfo.InvariantCulture);
                    if (related.Contains(source) && related.Add(output)) changed = true;
                    if (related.Contains(output) && related.Add(source)) changed = true;
                }
            } while (changed);

            string ids = string.Join(",", related.OrderBy(x => x).Select(x => x.ToString(CultureInfo.InvariantCulture)));
            _events.DefaultView.RowFilter = ids.Length == 0 ? string.Empty : "[HandlingUnitId] IN (" + ids + ")";
            string qr = Convert.ToString(_huView.GetRowCellValue(row, "QrPayload"));
            _summary.Text = "HU " + selectedId + " | QR " + qr + " | " + related.Count
                + " HU trong lineage | " + _events.DefaultView.Count + " sự kiện liên quan.";
        }

        private void OpenSelectedPrintHistory()
        {
            int row = _huView.FocusedRowHandle;
            if (row < 0) return;
            string qr = Convert.ToString(_huView.GetRowCellValue(row, "QrPayload"));
            if (string.IsNullOrWhiteSpace(qr))
            {
                XtraMessageBox.Show(this, "HU đang chọn không có QR hợp lệ.", Text,
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            try
            {
                using (var form = new FormHandlingUnitLabelHistory(qr.Trim()))
                    form.ShowDialog(this);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, "Không mở được lịch sử in tem HU: " + ex.GetBaseException().Message,
                    "Lịch sử in tem", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
