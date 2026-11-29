using System;
using System.ComponentModel;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.Helpers;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// QUẢN LÝ LUỒNG DỮ LIỆU KHO THÀNH PHẨM - cùng khuôn với "Quản lý linh kiện MES":
    /// sơ đồ 6 làn (<see cref="MesFgFlowMapControl"/>) + danh sách sự kiện + khối ACTIVE CONTEXT
    /// (phiếu giao, khách hàng, ngày giao, PartNo, LotNo, số lượng, vị trí kho, trạng thái) và 3 nút XUẤT GIAO / IN TEM / LÀM MỚI.
    /// Bước đầu CHỈ ĐỌC: dữ liệu từ MES.usp_FVN_FgFlow_Grid; không có đường ghi mới. XUẤT GIAO chỉ mở lại màn hình giao hàng
    /// hiện có (Hàng chờ giao / Phiếu giao hàng theo khách) — các màn đó tự kiểm quyền SHIPPING.DISPATCH.
    /// Quyền xem: SHIPPING.FG_TOWER / VIEW.
    /// </summary>
    public sealed class FormMesFgFlowConsole : XtraForm
    {
        private readonly IFgFlowService _service;
        private readonly FvnSiteDateRangeFilterControl _filters = new FvnSiteDateRangeFilterControl();
        private readonly TextEdit _customerFilter = new TextEdit();
        private readonly MesFgFlowMapControl _flowMap = new MesFgFlowMapControl();
        private readonly FvnDepartmentTaskGridControl _grid = new FvnDepartmentTaskGridControl();
        private readonly BackgroundWorker _worker = new BackgroundWorker();
        private readonly TextEdit _ctxDoc = ReadOnlyBox(), _ctxCustomer = ReadOnlyBox(), _ctxDate = ReadOnlyBox(),
            _ctxPart = ReadOnlyBox(), _ctxLot = ReadOnlyBox(), _ctxQty = ReadOnlyBox(), _ctxLocation = ReadOnlyBox(),
            _ctxState = ReadOnlyBox();
        private readonly SimpleButton _btnIssue = new SimpleButton();
        private readonly SimpleButton _btnPrint = new SimpleButton();
        private readonly SimpleButton _btnRefresh = new SimpleButton();
        private FvnConsoleScreenFrame _frame;
        private DataTable _data = new DataTable();
        private string _pendingSite, _pendingDocKey, _pendingRowKey;

        public FormMesFgFlowConsole()
            : this(MesFgFlowComposition.Create())
        {
        }

        public FormMesFgFlowConsole(IFgFlowService service)
        {
            AuthorizationGuard.Demand(FgFlowService.Function, "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            Text = "QUẢN LÝ LUỒNG DỮ LIỆU KHO TP - Finished Goods Flow Console";
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            MinimumSize = new Size(1280, 720);
            _filters.RefreshRequested += (s, e) => StartLoad();
            _filters.SiteChanged += (s, e) => StartLoad();
            BuildUi();
            ConfigureWorker();
            Load += (s, e) =>
            {
                _filters.LoadSites(FgFlowService.Function, _pendingSite);
                if (!string.IsNullOrEmpty(_filters.SiteLoadError)) _frame.SetStatus(_filters.SiteLoadError, true);
                StartLoad();
            };
        }

        private static TextEdit ReadOnlyBox()
        {
            return new TextEdit { Properties = { ReadOnly = true }, Dock = DockStyle.Fill };
        }

        /// <summary>Nhận ngữ cảnh từ Control Tower: Site + khóa phiếu / dòng để chọn lại đúng dòng sau khi nạp.</summary>
        public void PreloadContext(string siteCode, string docKey, string rowKey, string partNo, string lotNo, string flowStage)
        {
            _pendingSite = siteCode;
            _pendingDocKey = docKey;
            _pendingRowKey = rowKey;
        }

        private void BuildUi()
        {
            _customerFilter.Width = 140;
            _customerFilter.Properties.NullValuePrompt = "Mã khách hàng";
            _customerFilter.EditValueChanged += (s, e) => ApplyCustomerFilter();
            _filters.Width = 700;
            var filterCard = FvnConsoleScreen.CreateFilterCard(_filters, FvnConsoleScreen.Caption("Khách hàng"), _customerFilter);

            _grid.Dock = DockStyle.Fill;
            _grid.View.FocusedRowChanged += (s, e) => UpdateContext();
            _grid.View.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0 || e.RowHandle == _grid.View.FocusedRowHandle) return;
                var row = _grid.View.GetDataRow(e.RowHandle);
                if (row != null && row.Table.Columns.Contains("IsLate") && !row.IsNull("IsLate") && Convert.ToBoolean(row["IsLate"]))
                {
                    e.Appearance.BackColor = Color.FromArgb(255, 243, 214);
                    e.Appearance.Options.UseBackColor = true;
                }
            };

            var body = new TableLayoutPanel { ColumnCount = 1, RowCount = 3, BackColor = FvnConsoleTheme.Background };
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 62));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 38));
            body.RowStyles.Add(new RowStyle(SizeType.Absolute, 150));
            _flowMap.Dock = DockStyle.Fill;
            body.Controls.Add(_flowMap, 0, 0);
            body.Controls.Add(_grid, 0, 1);
            body.Controls.Add(BuildContextPanel(), 0, 2);

            _frame = FvnConsoleScreen.Compose(this, "QUẢN LÝ LUỒNG DỮ LIỆU KHO TP",
                "Sơ đồ luồng giao hàng thành phẩm: đơn giao → FIFO → hàng chờ giao → xuất giao → kết quả → tồn TP | Chỉ đọc",
                filterCard, FvnConsoleScreen.FilterCardHeight, body);
            _frame.SetRuntime("Kho thành phẩm (FG)", true);
        }

        private Control BuildContextPanel()
        {
            var grid = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 9, RowCount = 2, Padding = new Padding(8, 4, 8, 4) };
            for (int i = 0; i < 8; i++)
                grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, i % 2 == 0 ? 8 : 16));
            grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 460));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            grid.RowStyles.Add(new RowStyle(SizeType.Percent, 50));

            Action<string, Control, int, int> field = (caption, box, col, row) =>
            {
                grid.Controls.Add(new LabelControl { Text = caption, Dock = DockStyle.Fill }, col, row);
                grid.Controls.Add(box, col + 1, row);
            };
            field("Phiếu giao", _ctxDoc, 0, 0);
            field("Khách hàng", _ctxCustomer, 2, 0);
            field("Ngày giao", _ctxDate, 4, 0);
            field("PartNo", _ctxPart, 6, 0);
            field("LotNo", _ctxLot, 0, 1);
            field("Số lượng", _ctxQty, 2, 1);
            field("Vị trí kho", _ctxLocation, 4, 1);
            field("Trạng thái", _ctxState, 6, 1);

            var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, WrapContents = false, Padding = new Padding(0, 6, 0, 0) };
            FvnConsoleScreen.StyleButton(_btnIssue, "XUẤT GIAO", 130, (s, e) => IssueDelivery(),
                UserSession.Current.HasPermission("SHIPPING.DISPATCH", "CONFIRM"));
            _btnIssue.ToolTip = "Mở lại màn hình giao hàng hiện có (cần SHIPPING.DISPATCH / CONFIRM). Màn hình này không tự ghi.";
            // IN TEM: tem giao hàng hiện in trong UF_TACHLOT (tách lot) chứ không có lệnh in độc lập -> chưa nối, tránh tạo đường in mới.
            FvnConsoleScreen.StyleButton(_btnPrint, "IN TEM", 110, null, false);
            _btnPrint.ToolTip = "Chưa nối: tem giao hàng đang in trong màn hình Tách lot của phiếu giao.";
            FvnConsoleScreen.StyleButton(_btnRefresh, "LÀM MỚI", 110, (s, e) => StartLoad());
            actions.Controls.Add(_btnIssue);
            actions.Controls.Add(_btnPrint);
            actions.Controls.Add(_btnRefresh);
            grid.Controls.Add(actions, 8, 0);
            grid.SetRowSpan(actions, 2);

            return new GroupControl { Text = "THÔNG TIN PHIẾU GIAO && THAO TÁC NHANH (ACTIVE CONTEXT)", Dock = DockStyle.Fill, Controls = { grid } };
        }

        // ------------------------------------------------------------------ nạp dữ liệu
        private void ConfigureWorker()
        {
            _worker.DoWork += (s, e) =>
            {
                var a = (LoadArgs)e.Argument;
                e.Result = _service.GetSnapshot(a.Site, a.From, a.To);
            };
            _worker.RunWorkerCompleted += (s, e) =>
            {
                _filters.SetBusy(false);
                if (e.Error != null)
                {
                    _frame.SetStatus("Không tải được luồng kho thành phẩm: " + e.Error.GetBaseException().Message, true);
                    _frame.StatusBar.IsConnected = false;
                    return;
                }
                _frame.StatusBar.IsConnected = true;
                _data = ((FgFlowSnapshot)e.Result).Grid ?? new DataTable();
                if (!_data.Columns.Contains("StageText")) _data.Columns.Add("StageText", typeof(string));
                foreach (DataRow row in _data.Rows) row["StageText"] = FormMesFgControlTower.StageName(Convert.ToString(row["FlowStage"]));
                _grid.Bind(_data);
                ConfigureColumns();
                ApplyCustomerFilter();
                SelectPendingRow();
                UpdateContext();
                _frame.SetStatus("Đang hiển thị " + _data.Rows.Count.ToString("N0") + " sự kiện giao hàng. Màn hình chỉ đọc.", false);
            };
        }

        private void StartLoad()
        {
            if (_worker.IsBusy) return;
            if (string.IsNullOrWhiteSpace(_filters.SiteCode))
            {
                _frame.SetStatus("Không tìm thấy Site trong phạm vi được cấp cho tài khoản.", true);
                return;
            }
            _filters.SetBusy(true);
            _worker.RunWorkerAsync(new LoadArgs { Site = _filters.SiteCode, From = _filters.FromDate, To = _filters.ToDate });
        }

        private void ConfigureColumns()
        {
            var view = _grid.View;
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in view.Columns) column.Visible = false;
            string[,] layout =
            {
                { "StageText", "Chặng", "140" }, { "RowKey", "Mã phiếu / khóa", "200" }, { "CustomerNo", "Khách hàng", "110" },
                { "PartNo", "PartNo", "150" }, { "LotNo", "LotNo", "150" }, { "Qty", "Số lượng", "90" },
                { "DeliveryDate", "Ngày giao", "100" }, { "StatusText", "Trạng thái", "150" },
                { "DocOkPercent", "% dòng OK", "80" }, { "Warning", "Cảnh báo", "260" }
            };
            for (int i = 0; i < layout.GetLength(0); i++)
            {
                var column = view.Columns[layout[i, 0]];
                if (column == null) continue;
                column.Caption = layout[i, 1];
                column.Width = int.Parse(layout[i, 2]);
                column.Visible = true;
                column.VisibleIndex = i;
            }
            var date = view.Columns["DeliveryDate"];
            if (date != null)
            {
                date.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
                date.DisplayFormat.FormatString = "dd/MM/yyyy";
            }
        }

        private void ApplyCustomerFilter()
        {
            string customer = (_customerFilter.Text ?? string.Empty).Trim().Replace("'", "''");
            _grid.View.ActiveFilterString = customer.Length == 0 || !_data.Columns.Contains("CustomerNo")
                ? string.Empty : "[CustomerNo] LIKE '%" + customer + "%'";
        }

        private void SelectPendingRow()
        {
            if (string.IsNullOrEmpty(_pendingRowKey) || !_data.Columns.Contains("RowKey")) return;
            for (int i = 0; i < _grid.View.RowCount; i++)
            {
                var row = _grid.View.GetDataRow(i);
                if (row != null && Convert.ToString(row["RowKey"]) == _pendingRowKey)
                {
                    _grid.View.FocusedRowHandle = i;
                    break;
                }
            }
            _pendingRowKey = null;
            _pendingDocKey = null;
        }

        // ------------------------------------------------------------------ Active Context (chỉ hiển thị)
        private void UpdateContext()
        {
            DataRow row = _grid.View.FocusedRowHandle < 0 ? null : _grid.View.GetFocusedDataRow();
            Func<string, string> text = column =>
                row != null && row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;

            _ctxDoc.Text = text("RowKey");
            _ctxCustomer.Text = text("CustomerNo");
            DateTime date;
            _ctxDate.Text = DateTime.TryParse(text("DeliveryDate"), out date) ? date.ToString("dd/MM/yyyy") : string.Empty;
            _ctxPart.Text = text("PartNo");
            _ctxLot.Text = text("LotNo");
            decimal qty;
            _ctxQty.Text = decimal.TryParse(text("Qty"), out qty) ? qty.ToString("#,##0.###") : string.Empty;
            _ctxLocation.Text = text("LocationText");
            _ctxState.Text = text("StatusText");

            string stage = text("FlowStage");
            string statusCode = text("StatusCode");
            bool late = text("IsLate") == "True";
            // Nhãn "Giao thành công" chỉ sáng khi MỌI dòng của phiếu OK (DocOkLines = DocLines); NG khi có dòng NG.
            string docState = null;
            if (stage == "ORDER" || stage == "ISSUED")
                docState = statusCode == "NG" ? "NG"
                    : (text("DocLines").Length > 0 && text("DocLines") == text("DocOkLines")) ? "OK"
                    : statusCode == "ISSUED" ? "ISSUED" : "PENDING"; // ISSUED = đã lưu phiếu (FVN_LUUPHIEUGIAOHANG) = đã xuất kho
            _flowMap.ApplyRowState(stage, docState, late, text("FifoState") == "VIOLATION");

            bool queue = stage == "QUEUE";
            _flowMap.SetNode("order", FlowNodeVisual.Ready, true, "Đơn giao IFS trong ngày.");
            _flowMap.SetNode("fifo", FlowNodeVisual.Ready, true, "Kiểm FIFO theo cấu hình Site/PartNo.");
            _flowMap.SetNode("queue", queue ? FlowNodeVisual.Current : FlowNodeVisual.Ready, true, "Hàng chờ giao (pick LOT/QR).");
            _flowMap.SetNode("issue", _btnIssue.Enabled ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, _btnIssue.Enabled,
                "Mở màn hình giao hàng hiện có (cần SHIPPING.DISPATCH / CONFIRM).");
            _flowMap.SetNode("return", FlowNodeVisual.Ready, true, "Phiếu trả / xử lý bất thường đang mở.");
            _flowMap.SetNode("stock", FlowNodeVisual.Ready, true, "Tồn khả dụng kho FG.");
            _flowMap.SetNode("trace", FlowNodeVisual.Ready, true, "Truy vết LOT giao hàng.");
        }

        // ------------------------------------------------------------------ XUẤT GIAO = mở lại thao tác giao hàng hiện có
        private void IssueDelivery()
        {
            DataRow row = _grid.View.FocusedRowHandle < 0 ? null : _grid.View.GetFocusedDataRow();
            if (row == null)
            {
                XtraMessageBox.Show(this, "Hãy chọn một dòng trong danh sách trước.", "Xuất giao", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            try
            {
                AuthorizationGuard.Demand("SHIPPING.DISPATCH", "CONFIRM");
                string stage = Convert.ToString(row["FlowStage"]);
                if (stage == "QUEUE")
                {
                    FormWindowManager.ShowSingle(this, () => new PCTP.Modules.KhoVatLy.FormHangChoGiao(
                        PCTP.Modules.KhoVatLy.MainStockModuleFactory.Build().ExportService));
                    return;
                }
                string customer = row.IsNull("CustomerNo") ? string.Empty : Convert.ToString(row["CustomerNo"]).Trim();
                if (customer.Length == 0)
                {
                    XtraMessageBox.Show(this, "Dòng đang chọn không có mã khách hàng. Chọn dòng đơn giao (chặng 01) hoặc hàng chờ giao (chặng 03).",
                        "Xuất giao", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return;
                }
                PCTP.Common.WarehouseProcessNavigator.OpenGiaoHangHVN(this, customer);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Xuất giao", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private sealed class LoadArgs
        {
            public string Site;
            public DateTime? From;
            public DateTime? To;
        }
    }
}
