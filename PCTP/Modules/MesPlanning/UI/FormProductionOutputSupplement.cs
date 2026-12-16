using System;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Text;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Columns;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Tăng LOT từ lần A lên lần B: ghi nhận một bản ghi bổ sung MỚI trên cùng LOT (cùng LotNo),
    /// không sửa lần A. Chỉ cộng thêm vào các cặp LOT + khách hàng + kho nhận đã có; Pallet đánh số
    /// nối tiếp theo từng cặp. Ghi nhận xong tự bàn giao kho, tạo thùng/HU và in tem.
    /// </summary>
    public sealed class FormProductionOutputSupplement : XtraForm
    {
        private const string AddQtyColumn = "AddQty";
        private const string PreviewColumn = "Dự kiến Pallet";

        private readonly string _siteCode;
        private readonly long _productionLotId;
        private readonly string _actor;
        private readonly GridControl _gridControl = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _grid = FvnGridLocalizer.Attach(new GridView());
        private readonly TextEdit _reason = new TextEdit { Dock = DockStyle.Fill };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 52 };
        private readonly SimpleButton _record = new SimpleButton { Text = "GHI NHẬN BỔ SUNG, BÀN GIAO KHO & IN TEM", Width = 340, Height = 38 };
        private DataTable _lines;
        private string _idempotencyKey = "PROD-OUT-SUP-" + Guid.NewGuid().ToString("N");
        private long? _recordedSupplementId;

        public FormProductionOutputSupplement(string siteCode, long productionLotId, string actor)
        {
            if (string.IsNullOrWhiteSpace(siteCode) || productionLotId <= 0)
                throw new ArgumentException("Thông tin LOT không hợp lệ.");
            _siteCode = siteCode.Trim();
            _productionLotId = productionLotId;
            _actor = actor ?? string.Empty;

            Text = "TĂNG LOT – GHI NHẬN BỔ SUNG (CÙNG LOTNO, PALLET NỐI TIẾP)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 620);
            MinimumSize = new Size(900, 480);
            BuildUi();
            LoadLines();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(14), ColumnCount = 1, RowCount = 4 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 56));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 40));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 52));

            root.Controls.Add(new LabelControl
            {
                Text = "Nhập số lượng bổ sung (lần B) vào đúng dòng LOT + khách hàng + kho nhận đã có. " +
                       "LotNo giữ nguyên lần A; số Pallet nối tiếp theo từng cặp. Lần A không bị sửa.",
                Dock = DockStyle.Fill,
                Appearance = { ForeColor = Color.DarkGreen, Font = new Font("Tahoma", 9.5F, FontStyle.Bold), TextOptions = { WordWrap = DevExpress.Utils.WordWrap.Wrap } }
            }, 0, 0);

            var reasonRow = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1 };
            reasonRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 120));
            reasonRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            reasonRow.Controls.Add(new LabelControl { Text = "Lý do tăng LOT", Dock = DockStyle.Fill }, 0, 0);
            _reason.Properties.NullValuePrompt = "Bắt buộc: vì sao sản lượng LOT tăng thêm";
            reasonRow.Controls.Add(_reason, 1, 0);
            root.Controls.Add(reasonRow, 0, 1);

            _gridControl.MainView = _grid;
            _gridControl.ViewCollection.Add(_grid);
            _grid.OptionsView.ShowGroupPanel = false;
            _grid.OptionsBehavior.Editable = true;
            _grid.CellValueChanged += (s, e) => { if (e.Column.FieldName == AddQtyColumn) UpdatePreview(e.RowHandle); };
            root.Controls.Add(_gridControl, 0, 2);

            var footer = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.LeftToRight };
            _record.Appearance.Font = new Font("Tahoma", 9F, FontStyle.Bold);
            _record.Click += (s, e) => RecordAndPrint();
            var close = new SimpleButton { Text = "ĐÓNG", Width = 120, Height = 38 };
            close.Click += (s, e) => Close();
            footer.Controls.Add(_record);
            footer.Controls.Add(close);
            root.Controls.Add(footer, 0, 3);

            _status.Appearance.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            Controls.Add(root);
            Controls.Add(_status);
        }

        private void LoadLines()
        {
            try
            {
                _lines = ProductionOutputRepository.GetSupplementContext(_productionLotId, _siteCode);
                if (_lines.Rows.Count == 0)
                    throw new InvalidOperationException("LOT chưa có dòng phân chia nào để bổ sung. Hãy ghi nhận lần đầu trước.");
                _lines.Columns.Add(AddQtyColumn, typeof(decimal));
                _lines.Columns.Add(PreviewColumn, typeof(string));
                foreach (DataRow row in _lines.Rows) row[AddQtyColumn] = 0m;
                _gridControl.DataSource = _lines;
                _grid.PopulateColumns();
                foreach (GridColumn column in _grid.Columns)
                    column.OptionsColumn.AllowEdit = column.FieldName == AddQtyColumn;
                HideColumn("BaseDistributionLineId");
                HideColumn("QtyPerCarton");
                HideColumn("QtyPerPallet");
                if (_grid.Columns[AddQtyColumn] != null) _grid.Columns[AddQtyColumn].Caption = "SL bổ sung (PCS)";
                _grid.BestFitColumns();
                _status.Text = "Chọn dòng và nhập SL bổ sung. Cột 'Dự kiến Pallet' cho biết dãy số Pallet của lần B.";
            }
            catch (Exception ex)
            {
                _record.Enabled = false;
                _status.Text = ex.Message;
            }
        }

        private void HideColumn(string name)
        {
            GridColumn column = _grid.Columns[name];
            if (column != null) column.Visible = false;
        }

        private void UpdatePreview(int rowHandle)
        {
            DataRow row = _grid.GetDataRow(rowHandle);
            if (row == null) return;
            decimal qty = row[AddQtyColumn] == DBNull.Value ? 0m : Convert.ToDecimal(row[AddQtyColumn]);
            decimal perPallet = Convert.ToDecimal(row["QtyPerPallet"]);
            if (qty <= 0m || perPallet <= 0m) { row[PreviewColumn] = string.Empty; return; }
            int next = Convert.ToInt32(row["Pallet tiếp theo"]);
            int count = (int)decimal.Ceiling(qty / perPallet);
            row[PreviewColumn] = count == 1 ? "Pallet " + next : "Pallet " + next + " → " + (next + count - 1);
        }

        private void RecordAndPrint()
        {
            try
            {
                if (!_recordedSupplementId.HasValue)
                {
                    string reason = (_reason.Text ?? string.Empty).Trim();
                    if (reason.Length == 0) throw new InvalidOperationException("Phải nhập lý do tăng LOT.");
                    string json = BuildLinesJson(out decimal total);
                    if (XtraMessageBox.Show(this,
                            "Ghi nhận bổ sung " + total.ToString("N0") + " PCS cho cùng LotNo và bàn giao kho ngay?\n" +
                            "Thao tác này tạo phiếu/Pallet/HU mới; lần A không bị thay đổi.",
                            "Xác nhận tăng LOT", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                        return;
                    _recordedSupplementId = ProductionOutputRepository.RecordSupplement(
                        _productionLotId, _siteCode, json, reason, _idempotencyKey);
                    _grid.OptionsBehavior.Editable = false;
                    _reason.Enabled = false;
                    _record.Text = "THỬ LẠI / IN LẠI TEM BỔ SUNG";
                }

                using (var printer = new FormProductionOutputDistribution(_recordedSupplementId.Value, _siteCode, _actor))
                    printer.BuildAndPrintSupplementPackages();
                _status.Text = "Đã ghi nhận bổ sung và tạo tem. Kho FG sẽ thấy phiếu mới trong danh sách lệnh chờ nhập (Lần 2).";
            }
            catch (Exception ex)
            {
                _status.Text = (_recordedSupplementId.HasValue
                    ? "Đã ghi nhận bổ sung nhưng chưa hoàn tất tem; bấm lại để thử lại: "
                    : "Chưa ghi nhận: ") + ex.Message;
            }
        }

        private string BuildLinesJson(out decimal total)
        {
            total = 0m;
            var json = new StringBuilder("[");
            bool first = true;
            for (int i = 0; i < _grid.DataRowCount; i++)
            {
                DataRow row = _grid.GetDataRow(i);
                decimal qty = row[AddQtyColumn] == DBNull.Value ? 0m : Convert.ToDecimal(row[AddQtyColumn]);
                if (qty <= 0m) continue;
                if (qty != decimal.Truncate(qty))
                    throw new InvalidOperationException("Số lượng bổ sung phải là số nguyên PCS.");
                if (!first) json.Append(',');
                first = false;
                json.Append("{\"baseDistributionLineId\":")
                    .Append(Convert.ToInt64(row["BaseDistributionLineId"]).ToString(CultureInfo.InvariantCulture))
                    .Append(",\"qty\":").Append(qty.ToString(CultureInfo.InvariantCulture)).Append('}');
                total += qty;
            }
            if (first) throw new InvalidOperationException("Nhập số lượng bổ sung cho ít nhất một dòng.");
            return json.Append(']').ToString();
        }
    }
}
