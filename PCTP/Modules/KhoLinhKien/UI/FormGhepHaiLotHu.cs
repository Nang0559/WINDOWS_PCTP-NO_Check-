using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Modules.MesPlanning;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>Chọn thùng LOT khác theo FIFO và số lượng ghép bù cho thùng đang chọn.</summary>
    internal sealed class FormGhepHaiLotHu : XtraForm
    {
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view = new GridView();
        private readonly SpinEdit _take = new SpinEdit { Width = 160 };
        private readonly LabelControl _info = new LabelControl { Dock = DockStyle.Fill, AutoSizeMode = LabelAutoSizeMode.None };
        private readonly SimpleButton _ok = new SimpleButton { Text = "Ghép và in tem", Width = 160, Height = 32 };
        private readonly DataTable _donors = new DataTable();
        private readonly string _baseLot, _baseCode;
        private readonly decimal _baseQty, _packQty;

        public string DonorQr { get; private set; }
        public decimal TakeQty { get; private set; }

        /// <param name="candidates">Kết quả usp_FVN_ComponentHU_ListIssueCandidates (đã xếp FIFO).</param>
        public FormGhepHaiLotHu(DataTable candidates, string baseQr, decimal packQty, IEnumerable<string> heldQrs)
        {
            var rows = candidates.Rows.Cast<DataRow>().ToList();
            // Thùng nhiều LOT xuất hiện nhiều dòng: không dùng làm nguồn ghép.
            var single = rows.GroupBy(r => Cell(r, "QrPayload"), StringComparer.OrdinalIgnoreCase)
                .Where(g => g.Count() == 1).Select(g => g.First()).ToList();
            bool Free(DataRow r) => Convert.ToInt32(r["CanSplit"]) == 1;

            DataRow source = single.FirstOrDefault(r => string.Equals(Cell(r, "QrPayload"), baseQr, StringComparison.OrdinalIgnoreCase));
            if (source == null || !Free(source))
                throw new InvalidOperationException("Thùng đang chọn không còn nguyên ở kho PART (đã cấp phát, đang giữ hoặc đã chứa nhiều LOT).");
            _baseLot = Cell(source, "LotNo");
            _baseCode = Cell(source, "ContainerCode");
            _baseQty = Convert.ToDecimal(source["PartNotIssuedQty"]);
            _packQty = packQty;
            if (packQty <= 0M) throw new InvalidOperationException("Mã hàng chưa khai báo quy cách đóng gói nên không thể ghép.");
            if (_baseQty >= packQty)
                throw new InvalidOperationException("Thùng đang chọn đã đủ quy cách (" + Qty(packQty) + ") nên không được ghép.");

            var held = new HashSet<string>(heldQrs, StringComparer.OrdinalIgnoreCase);
            foreach (string name in new[] { "LotNo", "ContainerCode", "QrPayload" }) _donors.Columns.Add(name);
            _donors.Columns.Add("Qty", typeof(decimal));
            _donors.Columns.Add("FifoAt", typeof(DateTime));
            // Khác LOT: thùng nguyên cũng được lấy một phần. Cùng LOT: chỉ thùng lẻ (không mở thùng nguyên để bù). Không tự ghép với chính nó.
            foreach (DataRow r in single.Where(r => Free(r) && !held.Contains(Cell(r, "QrPayload"))
                && !string.Equals(Cell(r, "QrPayload"), baseQr, StringComparison.OrdinalIgnoreCase)
                && (!string.Equals(Cell(r, "LotNo"), _baseLot, StringComparison.OrdinalIgnoreCase)
                    || CartonMergeRules.IsPartial(Convert.ToDecimal(r["PartNotIssuedQty"]), packQty))))
                _donors.Rows.Add(Cell(r, "LotNo"), Cell(r, "ContainerCode"), Cell(r, "QrPayload"),
                    Convert.ToDecimal(r["PartNotIssuedQty"]),
                    r["FirstReceiptAtUtc"] == DBNull.Value ? (object)DBNull.Value : Convert.ToDateTime(r["FirstReceiptAtUtc"]).ToLocalTime());
            if (_donors.Rows.Count == 0) throw new InvalidOperationException("Không còn thùng khả dụng để ghép cho mã hàng này (khác LOT, hoặc thùng lẻ cùng LOT).");

            Text = "Ghép bù thùng lẻ (FIFO)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(900, 620);

            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowGroupPanel = false;
            // Giữ đúng thứ tự FIFO của CSDL.
            _view.OptionsCustomization.AllowSort = false;
            _grid.DataSource = _donors;
            _view.PopulateColumns();
            foreach (var column in new[] { "LotNo|LOT", "ContainerCode|Mã thùng", "Qty|SL còn", "FifoAt|Ngày nhập (FIFO)", "QrPayload|QR" })
            {
                string[] p = column.Split('|');
                _view.Columns[p[0]].Caption = p[1];
            }
            _view.Columns["FifoAt"].DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
            _view.Columns["FifoAt"].DisplayFormat.FormatString = "dd/MM/yyyy HH:mm";

            _take.Properties.MinValue = 0;
            _take.Properties.MaxValue = 999999999;
            _take.Properties.Mask.EditMask = "n6";

            var bar = new FlowLayoutPanel { Dock = DockStyle.Fill };
            var cancel = new SimpleButton { Text = "Đóng", Width = 90, Height = 32, DialogResult = DialogResult.Cancel };
            bar.Controls.Add(new LabelControl { Text = "Số lượng lấy từ LOT đã chọn:", Margin = new Padding(3, 10, 3, 3) });
            bar.Controls.Add(_take);
            bar.Controls.Add(_ok);
            bar.Controls.Add(cancel);
            CancelButton = cancel;

            var layout = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 3, Padding = new Padding(8) };
            layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 100));
            layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 46));
            layout.Controls.Add(_grid, 0, 0);
            layout.Controls.Add(_info, 0, 1);
            layout.Controls.Add(bar, 0, 2);
            Controls.Add(layout);

            _view.FocusedRowChanged += (s, e) => SelectDonor();
            _take.EditValueChanged += (s, e) => Recompute();
            _ok.Click += (s, e) => Confirm();
            Load += (s, e) => SelectDonor();
        }

        private DataRow Donor => _view.GetFocusedDataRow();

        private void SelectDonor()
        {
            DataRow donor = Donor;
            if (donor != null) _take.Value = Math.Min((decimal)donor["Qty"], _packQty - _baseQty);
            Recompute();
        }

        private string Error(DataRow donor) => donor == null ? "Chọn một LOT trong danh sách." :
            ComponentTemSplitCombineRules.ValidateTopUp(_baseLot, _baseQty, (string)donor["LotNo"], (decimal)donor["Qty"], _take.Value, _packQty);

        private void Recompute()
        {
            DataRow donor = Donor;
            string error = Error(donor);
            _ok.Enabled = error == null;
            string text = "LOT 1: " + _baseLot + " | " + _baseCode + " | lấy hết " + Qty(_baseQty) + "  (quy cách " + Qty(_packQty) + ")";
            if (donor != null)
                text += Environment.NewLine + "LOT 2: " + donor["LotNo"] + " | " + donor["ContainerCode"] + " | có " + Qty((decimal)donor["Qty"]) +
                    ", lấy " + Qty(_take.Value) + Environment.NewLine + "Thùng ghép: " + Qty(_baseQty + _take.Value) +
                    "   |   Thùng LOT 2 còn lại: " + Qty((decimal)donor["Qty"] - _take.Value);
            _info.Text = text + (error == null ? string.Empty : Environment.NewLine + error);
        }

        private void Confirm()
        {
            DataRow donor = Donor;
            if (Error(donor) != null) return;
            DonorQr = (string)donor["QrPayload"];
            TakeQty = _take.Value;
            DialogResult = DialogResult.OK;
        }

        private static string Qty(decimal value) => ComponentTemSplitCombineRules.FormatQty(value);

        private static string Cell(DataRow row, string name) =>
            row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]).Trim();
    }
}
