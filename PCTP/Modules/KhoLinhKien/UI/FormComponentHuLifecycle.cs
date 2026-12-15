using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Shared.Labels;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>
    /// Read-only genealogy for every HU associated with a component PO.
    /// The supplier-issued QR remains visible as the root identity; receipt/split/merge HUs are shown as descendants.
    /// </summary>
    public sealed class FormComponentHuLifecycle : XtraForm
    {
        private readonly string _poNo;
        private readonly GridControl _huGrid = new GridControl();
        private readonly GridControl _eventGrid = new GridControl();
        private readonly GridView _huView;
        private readonly GridView _eventView;
        private readonly LabelControl _summary = new LabelControl();
        private DataTable _huRows;
        private DataTable _events;

        public FormComponentHuLifecycle(string poNo, DataSet data)
        {
            if (data == null || data.Tables.Count != 2)
                throw new ArgumentException("Thiếu dữ liệu sổ HU và sự kiện vòng đời.", nameof(data));
            _poNo = poNo ?? string.Empty;
            _huView = new GridView(_huGrid);
            _eventView = new GridView(_eventGrid);

            Text = "VÒNG ĐỜI TỪNG TEM HU - PO " + _poNo;
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1050, 650);

            Configure(_huGrid, _huView);
            Configure(_eventGrid, _eventView);
            _huRows = data.Tables[0];
            _events = data.Tables[1];
            _huGrid.DataSource = _huRows;
            _eventGrid.DataSource = _events;
            SetCaptions(_huView, new[]
            {
                "HandlingUnitId|Mã HU","ContainerCode|Mã thùng","QrPayload|QR hiện tại",
                "HuRole|Vai trò HU","SupplierOriginalQr|QR gốc gửi NCC","ParentQr|QR HU cha",
                "PartNo|Mã hàng","InternalLotNo|LOT nội bộ","PackedQty|Số lượng hiện tại",
                "HandlingUnitStatus|Trạng thái vật lý","LifecycleState|Vòng đời",
                "StateChangedAtUtc|Thời điểm đổi trạng thái",
                "LastPrintPurpose|Loại in gần nhất","LastPrintStatus|Kết quả in gần nhất",
                "ReprintReason|Mã lý do in lại","PreviousLabelDisposition|Xử lý tem cũ",
                "LastPrintRequestedAtUtc|Thời điểm yêu cầu in",
                "ReceiptNo|Phiếu nhận gần nhất","ReceivedAtUtc|Thời điểm nhận",
                "LastReceiptSplitMode|Kiểu nhận","LastReceiptQty|SL nhận gần nhất",
                "LastReceiptRemainingAfterQty|SL còn lại trên HU nguồn",
                "InventoryTransactionId|Giao dịch kho","TargetSlotId|Slot ID",
                "LocationDisplay|Vị trí kho / Location IFS","CreatedBy|Người tạo HU","CreatedAtUtc|Ngày tạo HU"
            });
            SetCaptions(_eventView, new[]
            {
                "EventAtUtc|Thời điểm","EventType|Sự kiện","QrPayload|QR HU",
                "RelatedQrPayload|QR liên quan / QR cha","FromState|Trạng thái trước",
                "ToState|Trạng thái sau","QuantityBefore|SL trước","QuantityAfter|SL sau",
                "DocumentNo|Chứng từ","ActorCode|Người thao tác","Reason|Lý do / diễn giải",
                "PrintStatus|Trạng thái in","PrinterName|Máy in","WorkstationName|Máy trạm",
                "InventoryTransactionId|Giao dịch kho","LocationDisplay|Vị trí kho"
            });

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(4) };
            var history = new SimpleButton { Text = "LỊCH SỬ IN TEM HU ĐANG CHỌN", Width = 240, Height = 30 };
            history.Click += (s, e) => OpenSelectedPrintHistory();
            var allEvents = new SimpleButton { Text = "HIỆN TẤT CẢ SỰ KIỆN", Width = 175, Height = 30 };
            allEvents.Click += (s, e) =>
            {
                if (_events != null) _events.DefaultView.RowFilter = string.Empty;
                _summary.Text = "Đang xem toàn bộ sự kiện của PO " + _poNo + ". Chọn một HU để lọc theo lineage tem gốc.";
            };
            var close = new SimpleButton { Text = "ĐÓNG", Width = 100, Height = 30 };
            close.Click += (s, e) => Close();
            bar.Controls.Add(history);
            bar.Controls.Add(allEvents);
            bar.Controls.Add(close);

            var split = new SplitContainer
            {
                Size = new Size(1100, 650),
                Orientation = Orientation.Horizontal,
                Panel1MinSize = 180,
                Panel2MinSize = 180,
                SplitterDistance = 300,
                Dock = DockStyle.Fill
            };
            split.Panel1.Controls.Add(_huGrid);
            split.Panel2.Controls.Add(_eventGrid);

            _summary.Dock = DockStyle.Bottom;
            _summary.Height = 34;
            _summary.Padding = new Padding(8, 4, 4, 4);
            _summary.Text = "Sổ HU là danh sách định danh hiện tại; sự kiện vòng đời là append-only, còn trạng thái yêu cầu in được theo dõi riêng. Tách/ghép tạo HU con và không thay QR gốc gửi nhà cung cấp.";

            Controls.Add(split);
            Controls.Add(_summary);
            Controls.Add(bar);
            _huView.FocusedRowChanged += (s, e) => FilterEventsForSelectedSupplierLabel();
            _huView.DoubleClick += (s, e) => OpenSelectedPrintHistory();
            if (_huView.RowCount > 0)
            {
                _huView.FocusedRowHandle = 0;
                FilterEventsForSelectedSupplierLabel();
            }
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
        }

        private static void SetCaptions(GridView view, string[] definitions)
        {
            foreach (string definition in definitions)
            {
                string[] parts = definition.Split('|');
                if (parts.Length != 2 || view.Columns[parts[0]] == null) continue;
                view.Columns[parts[0]].Caption = parts[1];
                view.Columns[parts[0]].Visible = true;
            }
            view.BestFitColumns();
        }

        private void FilterEventsForSelectedSupplierLabel()
        {
            if (_events == null || !_events.Columns.Contains("QrPayload")) return;
            int row = _huView.FocusedRowHandle;
            if (row < 0)
            {
                _events.DefaultView.RowFilter = string.Empty;
                return;
            }
            string rootQr = Convert.ToString(_huView.GetRowCellValue(row, "SupplierOriginalQr"));
            if (string.IsNullOrWhiteSpace(rootQr))
                rootQr = Convert.ToString(_huView.GetRowCellValue(row, "QrPayload"));
            var qrs = new System.Collections.Generic.List<string>();
            foreach (DataRow hu in _huRows.Rows)
            {
                string huRoot = _huRows.Columns.Contains("SupplierOriginalQr") && !hu.IsNull("SupplierOriginalQr")
                    ? Convert.ToString(hu["SupplierOriginalQr"]) : Convert.ToString(hu["QrPayload"]);
                if (string.Equals(huRoot, rootQr, StringComparison.OrdinalIgnoreCase)
                    && !hu.IsNull("QrPayload"))
                    qrs.Add(Convert.ToString(hu["QrPayload"]));
            }
            if (qrs.Count == 0 && !string.IsNullOrWhiteSpace(rootQr)) qrs.Add(rootQr);
            var values = new System.Collections.Generic.List<string>();
            foreach (string qr in qrs)
                values.Add("'" + qr.Replace("'", "''") + "'");
            if (values.Count == 0)
            {
                _events.DefaultView.RowFilter = string.Empty;
                return;
            }
            string inList = string.Join(",", values);
            string filter = "[QrPayload] IN (" + inList + ")";
            if (_events.Columns.Contains("RelatedQrPayload"))
                filter += " OR [RelatedQrPayload] IN (" + inList + ")";
            _events.DefaultView.RowFilter = filter;
            _summary.Text = "Đang xem vòng đời tem gốc " + rootQr + ": " + qrs.Count +
                " HU trong cùng lineage, " + _events.DefaultView.Count + " sự kiện. Chọn HU khác để đổi lineage.";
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
                XtraMessageBox.Show(this,"Không mở được lịch sử in riêng của HU: "+ex.Message,
                    "Lịch sử in tem",MessageBoxButtons.OK,MessageBoxIcon.Warning);
            }
        }
    }
}
