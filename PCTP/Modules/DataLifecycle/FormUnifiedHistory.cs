using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Common;

namespace PCTP.Modules.DataLifecycle
{
    /// <summary>
    /// Một điểm tra cứu lịch sử: Site / Mã hàng / LOT / QR quét giao / khoảng thời gian. Hệ thống tự gộp sổ cái và quét giao hàng
    /// (HOT / WARM / COLD) — người dùng không chọn vùng lưu trữ. Luôn có giới hạn thời gian hoặc khóa mạnh (LOT/QR).
    /// </summary>
    public sealed class FormUnifiedHistory : XtraForm
    {
        public const string FunctionCode = "SYSTEM.DATA_HISTORY";
        private readonly DataLifecycleRepository _repo = new DataLifecycleRepository();
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private readonly TextEdit _site = new TextEdit { Width = 70 };
        private readonly TextEdit _part = new TextEdit { Width = 130 };
        private readonly TextEdit _lot = new TextEdit { Width = 150 };
        private readonly TextEdit _qr = new TextEdit { Width = 220 };
        private readonly DateEdit _from = new DateEdit { Width = 110 };
        private readonly DateEdit _to = new DateEdit { Width = 110 };
        private readonly SpinEdit _max = new SpinEdit { Width = 70 };

        public FormUnifiedHistory()
        {
            AuthorizationGuard.Demand(FunctionCode, "VIEW");
            _view = new GridView(_grid);
            Text = "Tra cứu lịch sử thống nhất (sổ cái, quét giao, sự kiện vật tư, genealogy; HOT / WARM / COLD)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1250, 680);
            _site.Text = AppSettingsSiteContext.Default.SiteCode;
            _from.DateTime = DateTime.Today.AddDays(-7);
            _to.DateTime = DateTime.Today;
            _max.Value = 500; _max.Properties.MinValue = 1; _max.Properties.MaxValue = 5000;
            BuildUi();
        }

        private void BuildUi()
        {
            _grid.MainView = _view; _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowAutoFilterRow = true;
            _view.OptionsView.ColumnAutoWidth = false;
            _view.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                if (Convert.ToString(_view.GetRowCellValue(e.RowHandle, "OnHold")) == "True")
                    e.Appearance.BackColor = Color.FromArgb(255, 220, 220);
                else if (Convert.ToString(_view.GetRowCellValue(e.RowHandle, "Zone")) == "COLD")
                    e.Appearance.ForeColor = Color.DimGray;
            };

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 74, Padding = new Padding(6), WrapContents = true };
            var search = new SimpleButton { Text = "Tra cứu", Width = 90, Height = 28 };
            search.Click += (s, e) => Search();
            AddLabelled(bar, "Site:", _site); AddLabelled(bar, "Mã hàng:", _part); AddLabelled(bar, "LOT:", _lot);
            AddLabelled(bar, "QR quét giao:", _qr);
            AddLabelled(bar, "Từ ngày:", _from); AddLabelled(bar, "Đến ngày:", _to); AddLabelled(bar, "Tối đa:", _max);
            bar.Controls.Add(search);
            var traceDown = new SimpleButton { Text = "Truy vết xuống (thành phẩm)", Width = 190, Height = 28 };
            traceDown.ToolTip = "Từ LOT linh kiện: những LOT thành phẩm đã dùng nó (nhiều tầng).";
            traceDown.Click += (s, e) => Trace("DOWN");
            var traceUp = new SimpleButton { Text = "Truy vết lên (linh kiện)", Width = 170, Height = 28 };
            traceUp.ToolTip = "Từ LOT thành phẩm: những LOT linh kiện đã tiêu thụ (nhiều tầng).";
            traceUp.Click += (s, e) => Trace("UP");
            bar.Controls.Add(traceDown); bar.Controls.Add(traceUp);
            AcceptButton = null;

            Controls.Add(_grid); Controls.Add(bar); Controls.Add(_status);
            _status.Text = "Nhập LOT hoặc QR; hoặc mã hàng + khoảng ≤ 366 ngày; hoặc khoảng ≤ 31 ngày. Dòng đỏ = đang có Data hold.";
        }

        private static void AddLabelled(Control parent, string caption, Control editor)
        {
            parent.Controls.Add(new LabelControl { Text = caption, Margin = new Padding(8, 8, 3, 0) });
            parent.Controls.Add(editor);
        }

        private void Search()
        {
            try
            {
                Cursor = Cursors.WaitCursor;
                DateTime? from = _from.EditValue == null ? (DateTime?)null : _from.DateTime.Date.ToUniversalTime();
                DateTime? to = _to.EditValue == null ? (DateTime?)null : _to.DateTime.Date.AddDays(1).AddMilliseconds(-1).ToUniversalTime();
                int max = Convert.ToInt32(_max.Value);
                DataTable t = _repo.SearchHistory(_site.Text, _part.Text, _lot.Text, _qr.Text, from, to, max);
                _grid.DataSource = t;
                _view.PopulateColumns();
                Cap("SourceType", "Nguồn"); Cap("RecordId", "Mã bản ghi"); Cap("EventAtUtc", "Thời điểm (UTC)"); Cap("SiteCode", "Site");
                Cap("PartNo", "Mã hàng"); Cap("LotNo", "LOT"); Cap("MaterialLotId", "MaterialLotId"); Cap("EventType", "Loại / trạng thái");
                Cap("Quantity", "Số lượng"); Cap("Detail", "Chi tiết"); Cap("RelatedLotNo", "LOT liên quan"); Cap("Zone", "Vùng"); Cap("OnHold", "Data hold");
                _view.BestFitColumns();
                _status.Text = t.Rows.Count + " dòng" + (t.Rows.Count >= max ? " (đã chạm giới hạn — thu hẹp bộ lọc để thấy đủ)" : "")
                               + ". Thời gian hiển thị là UTC.";
            }
            catch (Exception ex)
            { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { Cursor = Cursors.Default; }
        }

        private void Trace(string direction)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(_lot.Text))
                { _status.Text = "Nhập LOT để truy vết."; return; }
                Cursor = Cursors.WaitCursor;
                DataTable t = _repo.TraceLot(_site.Text, _lot.Text, _part.Text, direction, 6, 2000);
                _grid.DataSource = t;
                _view.PopulateColumns();
                Cap("Lvl", "Tầng"); Cap("Direction", "Hướng"); Cap("SiteCode", "Site");
                Cap("FromPartNo", "Mã (từ)"); Cap("FromLotNo", "LOT (từ)"); Cap("ToPartNo", "Mã (đến)"); Cap("ToLotNo", "LOT (đến)");
                Cap("ProductionOrderId", "Lệnh SX"); Cap("ConsumedQty", "SL tiêu thụ"); Cap("LastAtUtc", "Lần cuối (UTC)");
                _view.BestFitColumns();
                _status.Text = t.Rows.Count + " liên kết (" + (direction == "DOWN" ? "xuống thành phẩm" : "lên linh kiện") +
                               ", tối đa 6 tầng). Bấm \"Tra cứu\" để quay lại lịch sử.";
            }
            catch (Exception ex)
            { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
            finally { Cursor = Cursors.Default; }
        }

        private void Cap(string column, string caption) { if (_view.Columns[column] != null) _view.Columns[column].Caption = caption; }
    }
}
