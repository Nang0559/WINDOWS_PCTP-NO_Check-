using System;
using System.Data;
using System.Drawing;
using System.Globalization;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Modules.MesPlanning;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Kho linh kiện nhận hàng NCC giao bù: đăng ký các lần nhập vào một đợt giao bù (một phiếu giao có thể bù nhiều lỗi),
    /// rồi phân bổ vào dòng hàng lỗi còn nợ. Form không ghi tồn kho; hàng bù nhập kho bằng phiếu nhập PO hiện có.
    /// </summary>
    public sealed class FormComponentSupplierReplacement : XtraForm
    {
        private readonly IComponentSupplierReplacementService _service;
        private readonly TextEdit _site = new TextEdit();
        private readonly TextEdit _supplier = new TextEdit();
        private readonly TextEdit _deliveryNote = new TextEdit();
        private readonly TextEdit _qty = new TextEdit();
        private readonly TextEdit _reason = new TextEdit();
        private readonly LabelControl _status = new LabelControl();
        private readonly GridControl _candidatesGrid = new GridControl();
        private readonly GridView _candidates = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _debtGrid = new GridControl();
        private readonly GridView _debt = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _receiptsGrid = new GridControl();
        private readonly GridView _receipts = FvnGridLocalizer.Attach(new GridView());
        private readonly GridControl _allocationsGrid = new GridControl();
        private readonly GridView _allocations = FvnGridLocalizer.Attach(new GridView());
        private long _batchId;

        public FormComponentSupplierReplacement(string siteCode)
        {
            _service = new ComponentSupplierReplacementService();
            Text = "MES - Nhập giao bù từ NCC và phân bổ vào dòng hàng lỗi";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1360, 840);
            MinimumSize = new Size(1100, 700);
            BuildUi();
            _site.Text = siteCode ?? string.Empty;
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10), ColumnCount = 1, RowCount = 4 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 74));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 96));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 30));

            var header = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 7, RowCount = 2 };
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 70));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 18));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 70));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 24));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 120));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 28));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 110));
            header.Controls.Add(new LabelControl { Text = "Site", Dock = DockStyle.Fill }, 0, 0);
            _site.Dock = DockStyle.Fill; _site.Properties.NullValuePrompt = "SWARM / VN2W / VN4W"; header.Controls.Add(_site, 1, 0);
            header.Controls.Add(new LabelControl { Text = "Mã NCC", Dock = DockStyle.Fill }, 2, 0);
            _supplier.Dock = DockStyle.Fill; header.Controls.Add(_supplier, 3, 0);
            header.Controls.Add(new LabelControl { Text = "Số phiếu giao NCC", Dock = DockStyle.Fill }, 4, 0);
            _deliveryNote.Dock = DockStyle.Fill; header.Controls.Add(_deliveryNote, 5, 0);
            var load = new SimpleButton { Text = "TẢI", Dock = DockStyle.Fill };
            load.Click += (s, e) => Safe(Reload); header.Controls.Add(load, 6, 0);
            var info = new LabelControl
            {
                Text = "NCC giao bù một lượt cho nhiều lỗi: nhập kho bằng phiếu nhập PO → đăng ký vào đợt → phân bổ (FIFO hoặc tay). Chỉ nối lot gốc ↔ lot bù khi đã phân bổ.",
                Dock = DockStyle.Fill
            };
            info.Appearance.ForeColor = Color.DarkSlateBlue;
            header.Controls.Add(info, 0, 1); header.SetColumnSpan(info, 7);

            var grids = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2 };
            grids.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            grids.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            grids.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            grids.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            grids.Controls.Add(Group("1. Phiếu nhập của NCC chưa đăng ký (chọn 1 dòng)", _candidatesGrid, _candidates), 0, 0);
            grids.Controls.Add(Group("2. Hàng lỗi đã trả NCC còn nợ", _debtGrid, _debt), 1, 0);
            grids.Controls.Add(Group("3. Các dòng nhập trong đợt giao bù", _receiptsGrid, _receipts), 0, 1);
            grids.Controls.Add(Group("4. Phân bổ (đã hủy hiển thị trạng thái hủy)", _allocationsGrid, _allocations), 1, 1);

            var actions = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 6, RowCount = 2, Padding = new Padding(2) };
            for (int i = 0; i < 6; i++) actions.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100f / 6f));
            var register = new SimpleButton { Text = "ĐĂNG KÝ DÒNG NHẬP (1) VÀO ĐỢT", Dock = DockStyle.Fill };
            register.Click += (s, e) => Safe(RegisterSelected);
            var fifo = new SimpleButton { Text = "PHÂN BỔ FIFO CẢ ĐỢT", Dock = DockStyle.Fill };
            fifo.Click += (s, e) => Safe(AllocateFifo);
            var manual = new SimpleButton { Text = "PHÂN BỔ TAY (3) → (2)", Dock = DockStyle.Fill };
            manual.Click += (s, e) => Safe(AllocateManual);
            var cancel = new SimpleButton { Text = "HỦY PHÂN BỔ ĐANG CHỌN (4)", Dock = DockStyle.Fill };
            cancel.Click += (s, e) => Safe(VoidSelected);
            actions.Controls.Add(register, 0, 0); actions.SetColumnSpan(register, 2);
            actions.Controls.Add(fifo, 2, 0); actions.SetColumnSpan(fifo, 2);
            actions.Controls.Add(new LabelControl { Text = "SL phân bổ tay (trống = tối đa có thể)", Dock = DockStyle.Fill }, 4, 0);
            _qty.Dock = DockStyle.Fill; actions.Controls.Add(_qty, 5, 0);
            actions.Controls.Add(manual, 0, 1); actions.SetColumnSpan(manual, 2);
            actions.Controls.Add(cancel, 2, 1); actions.SetColumnSpan(cancel, 2);
            actions.Controls.Add(new LabelControl { Text = "Lý do hủy / ghi chú", Dock = DockStyle.Fill }, 4, 1);
            _reason.Dock = DockStyle.Fill; actions.Controls.Add(_reason, 5, 1);

            _status.Dock = DockStyle.Fill; _status.Text = "Nhập Site, mã NCC (và số phiếu giao) rồi bấm TẢI.";

            root.Controls.Add(header, 0, 0);
            root.Controls.Add(grids, 0, 1);
            root.Controls.Add(actions, 0, 2);
            root.Controls.Add(_status, 0, 3);
            Controls.Add(root);
        }

        private static GroupControl Group(string title, GridControl grid, GridView view)
        {
            var g = new GroupControl { Text = title, Dock = DockStyle.Fill };
            grid.Dock = DockStyle.Fill; grid.MainView = view; grid.ViewCollection.Add(view);
            view.GridControl = grid; view.OptionsBehavior.Editable = false; view.OptionsView.ShowGroupPanel = false;
            view.OptionsView.ShowAutoFilterRow = true; view.OptionsView.ColumnAutoWidth = false;
            g.Controls.Add(grid);
            return g;
        }

        private new string Site() { return (_site.Text ?? string.Empty).Trim(); }
        private string Supplier() { return (_supplier.Text ?? string.Empty).Trim(); }
        private string Note() { return (_deliveryNote.Text ?? string.Empty).Trim(); }

        private void Reload()
        {
            string site = Site();
            if (site.Length == 0) throw new ArgumentException("Nhập Site.");
            string supplier = Supplier();
            _debtGrid.DataSource = _service.ListDebt(site, supplier.Length == 0 ? null : supplier, true);
            _candidatesGrid.DataSource = supplier.Length == 0 ? null : _service.ListCandidateReceipts(site, supplier, null);
            _batchId = 0;
            if (supplier.Length > 0 && Note().Length > 0)
            {
                DataSet ds = _service.GetBatch(site, supplier, Note());
                if (ds.Tables.Count >= 3)
                {
                    if (ds.Tables[0].Rows.Count > 0) _batchId = Convert.ToInt64(ds.Tables[0].Rows[0]["BatchId"]);
                    _receiptsGrid.DataSource = ds.Tables[1];
                    _allocationsGrid.DataSource = ds.Tables[2];
                }
            }
            else
            {
                _receiptsGrid.DataSource = null; _allocationsGrid.DataSource = null;
            }
            _status.Text = _batchId > 0
                ? "Đợt giao bù #" + _batchId + " | NCC " + supplier + " | phiếu giao " + Note()
                : "Chưa có đợt giao bù cho NCC + số phiếu giao này; đăng ký dòng nhập đầu tiên sẽ tạo đợt.";
        }

        private void RegisterSelected()
        {
            DataRow r = Focused(_candidates, "Chọn một phiếu nhập ở bảng 1.");
            if (Supplier().Length == 0 || Note().Length == 0) throw new ArgumentException("Nhập mã NCC và số phiếu giao trước khi đăng ký.");
            string text = "Đăng ký nhập " + Convert.ToString(r["PartNo"]) + " / LOT " + Convert.ToString(r["LotNo"]) +
                " SL " + Convert.ToDecimal(r["Quantity"]).ToString("N0") + " vào đợt " + Note() + "?";
            if (XtraMessageBox.Show(this, text, "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            _service.RegisterReceipt(Site(), Supplier(), Note(), Convert.ToInt64(r["ReceiptTransactionId"]), _reason.Text);
            Reload();
        }

        private void AllocateFifo()
        {
            if (_batchId <= 0) throw new ArgumentException("Chưa có đợt giao bù. Đăng ký dòng nhập trước.");
            if (XtraMessageBox.Show(this, "Phân bổ FIFO: dòng lỗi cũ nhất được bù trước, cùng PartNo và cùng NCC. Tiếp tục?",
                    "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            DataTable t = _service.AllocateFifo(Site(), _batchId);
            Reload();
            _status.Text = "Đã tạo " + (t.Rows.Count > 0 ? Convert.ToString(t.Rows[0][0]) : "0") + " dòng phân bổ FIFO. " + _status.Text;
        }

        private void AllocateManual()
        {
            DataRow receipt = Focused(_receipts, "Chọn một dòng nhập ở bảng 3.");
            DataRow debt = Focused(_debt, "Chọn một dòng hàng lỗi còn nợ ở bảng 2.");
            decimal pending = Convert.ToDecimal(receipt["PendingQty"]);
            decimal outstanding = Convert.ToDecimal(debt["OutstandingQty"]);
            decimal max = Math.Min(pending, outstanding);
            decimal qty = max;
            if (!string.IsNullOrWhiteSpace(_qty.Text) && !TryParseQty(_qty.Text, out qty)) throw new ArgumentException("Số lượng không hợp lệ.");
            if (qty <= 0 || qty > max) throw new ArgumentException("Số lượng phải trong khoảng 0 – " + max.ToString("N0") + " (chờ phân bổ " + pending.ToString("N0") + ", còn nợ " + outstanding.ToString("N0") + ").");
            string text = "Phân bổ " + qty.ToString("N0") + " của LOT bù " + Convert.ToString(receipt["LotNo"]) + " cho LOT lỗi " +
                Convert.ToString(debt["LotNo"]) + " (phiếu NG " + Convert.ToString(debt["NgReturnNo"]) + ")?";
            if (XtraMessageBox.Show(this, text, "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            _service.Allocate(Site(), Convert.ToInt64(receipt["BatchReceiptId"]), Convert.ToInt64(debt["NgReturnLineId"]), qty);
            _qty.Text = string.Empty;
            Reload();
        }

        private void VoidSelected()
        {
            DataRow a = Focused(_allocations, "Chọn một dòng phân bổ ở bảng 4.");
            if (a["VoidedAtUtc"] != DBNull.Value) throw new ArgumentException("Dòng phân bổ này đã hủy.");
            if (string.IsNullOrWhiteSpace(_reason.Text)) throw new ArgumentException("Nhập lý do hủy phân bổ.");
            if (XtraMessageBox.Show(this, "Hủy phân bổ #" + Convert.ToString(a["AllocationId"]) + "? Số lượng sẽ trở lại trạng thái còn nợ / chờ phân bổ.",
                    "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
            _service.Void(Site(), Convert.ToInt64(a["AllocationId"]), _reason.Text);
            _reason.Text = string.Empty;
            Reload();
        }

        private static new DataRow Focused(GridView view, string message)
        {
            DataRow row = view.GetFocusedDataRow();
            if (row == null) throw new ArgumentException(message);
            return row;
        }

        private static bool TryParseQty(string text, out decimal qty)
        {
            return decimal.TryParse(text.Trim(), NumberStyles.Number, CultureInfo.CurrentCulture, out qty)
                || decimal.TryParse(text.Trim(), NumberStyles.Number, CultureInfo.InvariantCulture, out qty);
        }

        private void Safe(Action action)
        {
            try { action(); }
            catch (Exception ex)
            {
                _status.Text = ex.GetBaseException().Message;
                XtraMessageBox.Show(this, ex.GetBaseException().Message, "Giao bù NCC", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
