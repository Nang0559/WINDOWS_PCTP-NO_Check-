using PCTP.Shared.MesControls;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Windows.Forms;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Đối soát tồn kho linh kiện theo từng mã (migration 196): Tồn thực tế (PART + WIP + quarantine) phải bằng
    /// Tổng nhập − Tiêu hao − Phế − Xuất khác. Mã lệch (DiffQty ≠ 0) được liệt kê để kho xử lý ngay.
    /// </summary>
    public sealed class FormDoiSoatTonLinhKien : XtraForm
    {
        private readonly IWarehouseVoucherRepository _repo;
        private readonly string _site;
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view;
        private readonly CheckEdit _onlyMismatch = new CheckEdit();
        private FvnConsoleScreenFrame _frame;

        public FormDoiSoatTonLinhKien(IWarehouseVoucherRepository repo, string siteCode)
        {
            _repo = repo ?? throw new ArgumentNullException(nameof(repo));
            _site = siteCode;
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Đối soát tồn linh kiện - " + siteCode;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1200, 700);
            MinimumSize = new Size(900, 520);

            _onlyMismatch.Text = "Chỉ hiện mã lệch";
            _onlyMismatch.Checked = true;
            _onlyMismatch.Width = 140;
            _onlyMismatch.CheckedChanged += (s, e) => LoadData();
            var reload = new SimpleButton();
            FvnConsoleScreen.StyleButton(reload, "TẢI LẠI", 100, (s, e) => LoadData());
            var filter = FvnConsoleScreen.CreateFilterCard(FvnConsoleScreen.Caption("Site " + siteCode), _onlyMismatch, reload);

            FvnConsoleScreen.StyleGrid(_grid, _view);
            var card = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1) };
            card.Controls.Add(_grid);
            _frame = FvnConsoleScreen.Compose(this, "ĐỐI SOÁT TỒN LINH KIỆN",
                "Tồn thực tế (PART + WIP + quarantine) = Tổng nhập − tiêu hao − phế − xuất khác; lệch ≠ 0 là cần kiểm tra",
                filter, FvnConsoleScreen.FilterCardHeight, card);
            Load += (s, e) => LoadData();
        }

        private void LoadData()
        {
            try
            {
                DataTable data = _repo.Reconcile(_site, _onlyMismatch.Checked);
                _grid.DataSource = data;
                _view.PopulateColumns();
                var captions = new Dictionary<string, string>
                {
                    { "SiteCode", "Site" }, { "PartNo", "Mã linh kiện" }, { "PartDescription", "Mô tả" }, { "PartQty", "Tồn PART" },
                    { "WipQty", "Tồn WIP" }, { "QuarantineQty", "Tồn quarantine" }, { "OnHandQty", "Tồn thực tế" },
                    { "ReceivedQty", "Tổng nhập" }, { "ConsumedQty", "Tiêu hao" }, { "ScrapQty", "Phế" }, { "OtherOutQty", "Xuất khác" },
                    { "ExpectedOnHandQty", "Tồn theo sổ" }, { "DiffQty", "Chênh lệch" }
                };
                foreach (KeyValuePair<string, string> c in captions)
                    if (_view.Columns[c.Key] != null) _view.Columns[c.Key].Caption = c.Value;
                _view.BestFitColumns();
                _frame.SetRuntime("Site " + _site, true);
                _frame.SetStatus(data.Rows.Count == 0
                    ? "Không có mã nào lệch."
                    : data.Rows.Count + " mã " + (_onlyMismatch.Checked ? "đang lệch tồn." : "trong phạm vi đối soát."), data.Rows.Count > 0 && _onlyMismatch.Checked);
            }
            catch (Exception ex)
            {
                _frame.SetStatus(ex.Message, true);
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
