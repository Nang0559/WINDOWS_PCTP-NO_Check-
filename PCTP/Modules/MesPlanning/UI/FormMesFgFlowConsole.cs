using System;
using System.ComponentModel;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using System.Collections.Generic;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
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
        // Form theo Site: mọi lệnh gọi service truyền Site tường minh và quyền kiểm theo đúng Site đó (AuthorizationGuard.DemandScope),
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly FvnSiteDateRangeFilterControl _filters = new FvnSiteDateRangeFilterControl { SyncActiveSite = false };
        private readonly LookUpEdit _customerFilter = new LookUpEdit();
        private readonly Panel _body = new Panel { BackColor = FvnConsoleTheme.Background };
        private Control _contextPanel;
        private readonly Dictionary<string, string> _customerNames = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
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
                LayoutBody();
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
            // Khách hàng lấy từ IFS (IFS.FVN_Customer) đã khai báo trong MES.FVN_CustomerMap; chọn "Tất cả" để bỏ lọc.
            _customerFilter.Width = 260;
            _customerFilter.Properties.NullText = "Tất cả khách hàng";
            _customerFilter.Properties.ShowHeader = false;
            _customerFilter.Properties.ShowFooter = false;
            _customerFilter.Properties.DisplayMember = "DisplayText";
            _customerFilter.Properties.ValueMember = "CustomerNo";
            _customerFilter.Properties.Columns.Add(new LookUpColumnInfo("DisplayText", "Khách hàng"));
            _customerFilter.Properties.AllowNullInput = DevExpress.Utils.DefaultBoolean.True;
            _customerFilter.EditValueChanged += (s, e) => ApplyCustomerFilter();
            // Ô lọc Site/ngày cần ~735px (6 control + lề); 700px làm nút LÀM MỚI bị cắt.
            _filters.Width = 780;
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

            // Bố cục DOCK thay cho TableLayoutPanel phần trăm: sơ đồ (Top) + Active Context (Bottom) có chiều cao tính sẵn,
            // lưới (Fill) luôn nhận phần còn lại nên không thể bị sơ đồ đè (sơ đồ có MinimumSize cao 340px).
            // Thứ tự Add: Fill trước rồi Top / Bottom (Fill được xếp sau cùng).
            _grid.Dock = DockStyle.Fill;
            _contextPanel = BuildContextPanel();
            _contextPanel.Dock = DockStyle.Bottom;
            _flowMap.Dock = DockStyle.Top;
            _flowMap.MinimumSize = new Size(0, 0);
            _flowMap.NodeClicked += FlowNodeClicked;
            _body.Controls.Add(_grid);
            _body.Controls.Add(_contextPanel);
            _body.Controls.Add(_flowMap);
            _body.Resize += (s, e) => LayoutBody();
            var body = _body;

            _frame = FvnConsoleScreen.Compose(this, "QUẢN LÝ LUỒNG DỮ LIỆU KHO TP",
                "Sơ đồ luồng giao hàng thành phẩm: đơn giao → FIFO → hàng chờ giao → xuất giao → kết quả → tồn TP | Chỉ đọc",
                filterCard, FvnConsoleScreen.FilterCardHeight, body);
            _frame.SetRuntime("Kho thành phẩm (FG)", true);
        }

        /// <summary>
        /// Chia chiều cao body: Active Context cao theo font (2 dòng ô nhập + tiêu đề), sơ đồ theo tỉ lệ canvas nhưng không quá 52% phần còn lại,
        /// lưới nhận phần dư và luôn còn tối thiểu 180px.
        /// </summary>
        private void LayoutBody()
        {
            if (_body.ClientSize.Height <= 0 || _body.ClientSize.Width <= 0) return;
            int rowHeight = Math.Max(40, Font.Height + 22);
            int contextHeight = rowHeight * 2 + 56;
            int available = _body.ClientSize.Height - contextHeight;
            int byWidth = (int)(_body.ClientSize.Width * (MesFlowCanvasControl.CanvasHeight / MesFlowCanvasControl.CanvasWidth));
            int flow = Math.Min(byWidth, (int)(available * 0.52));
            flow = Math.Min(flow, available - 180);
            flow = Math.Max(flow, 0);
            _contextPanel.Height = contextHeight;
            _flowMap.Height = flow;
            _flowMap.Visible = flow >= 160;   // màn quá thấp: ẩn sơ đồ, giữ lưới + Active Context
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
            // IN TEM: chức năng tách LOT / in tem ghép (UF_TACHLOT) đã bị bỏ, hiện chưa có lệnh in độc lập -> chưa nối, tránh tạo đường in mới.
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
                var result = new LoadResult { Snapshot = _service.GetSnapshot(a.Site, a.From, a.To) };
                try { result.Customers = _service.GetCustomers(a.Site); }
                catch (Exception ex) { result.CustomerError = ex.GetBaseException().Message; }   // chưa chạy migration 089: vẫn xem được lưới
                e.Result = result;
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
                var loaded = (LoadResult)e.Result;
                BindCustomers(loaded.Customers);
                _data = loaded.Snapshot.Grid ?? new DataTable();
                if (!_data.Columns.Contains("StageText")) _data.Columns.Add("StageText", typeof(string));
                if (!_data.Columns.Contains("CustomerName")) _data.Columns.Add("CustomerName", typeof(string));
                foreach (DataRow row in _data.Rows)
                {
                    row["StageText"] = FormMesFgControlTower.StageName(Convert.ToString(row["FlowStage"]));
                    row["CustomerName"] = CustomerNameOf(_data.Columns.Contains("CustomerNo") ? Convert.ToString(row["CustomerNo"]) : null);
                }
                _grid.Bind(_data);
                ConfigureColumns();
                ApplyCustomerFilter();
                SelectPendingRow();
                UpdateContext();
                string orderWarning = loaded.Snapshot.OrderWarning;
                _frame.SetStatus("Đang hiển thị " + _data.Rows.Count.ToString("N0") + " sự kiện giao hàng. Màn hình chỉ đọc."
                    + (loaded.CustomerError != null
                        ? " Chưa nạp được danh sách khách hàng IFS (cần migration 089 + đồng bộ CUSTOMER): " + loaded.CustomerError
                        : string.Empty)
                    + (string.IsNullOrEmpty(orderWarning) ? string.Empty : " " + orderWarning),
                    loaded.CustomerError != null || !string.IsNullOrEmpty(orderWarning));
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
                { "StageText", "Chặng", "140" }, { "RowKey", "Mã phiếu / khóa", "200" }, { "CustomerNo", "Khách hàng", "100" }, { "CustomerName", "Tên khách hàng", "200" },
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
            string customer = Convert.ToString(_customerFilter.EditValue ?? string.Empty).Trim().Replace("'", "''");
            // FIFO / hàng chờ / tồn kho / XLBT không gắn khách hàng (CustomerNo NULL): giữ lại để lọc khách không làm mất các chặng đó.
            _grid.View.ActiveFilterString = customer.Length == 0 || !_data.Columns.Contains("CustomerNo")
                ? string.Empty : "[CustomerNo] = '" + customer + "' OR [CustomerNo] Is Null";
            UpdateBadges();
        }

        // ------------------------------------------------------------------ Badge đếm trên node
        private static readonly Color BadgeBlue = Color.FromArgb(46, 110, 190);
        private static readonly Color BadgeRed = Color.FromArgb(190, 50, 50);
        private static readonly Color BadgeGreen = Color.FromArgb(34, 139, 84);
        private static readonly Color BadgePurple = Color.FromArgb(96, 84, 170);
        private static readonly Color BadgeOrange = Color.FromArgb(214, 122, 0);
        private static readonly Color BadgeGray = Color.FromArgb(130, 140, 155);
        private readonly Dictionary<string, string> _badgeInfo = new Dictionary<string, string>();

        private static string Cell(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private void SetBadge(string key, int count, Color color, string info)
        {
            _flowMap.SetNodeAlert(key, count > 99 ? "99+" : count.ToString(), count == 0 ? BadgeGray : color);
            _badgeInfo[key] = info;
        }

        /// <summary>
        /// Đếm từ chính lưới đã nạp (cùng khoảng ngày + Site). Dòng có CustomerNo chỉ đếm theo khách đang lọc;
        /// dòng không gắn khách (FIFO, hàng chờ, tồn FG, XLBT) đếm theo cả Site.
        /// </summary>
        private void UpdateBadges()
        {
            string customer = Convert.ToString(_customerFilter.EditValue ?? string.Empty).Trim();
            var docs = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var queue = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            int orderLines = 0, late = 0, ng = 0, fifoBad = 0, fifoOk = 0, issued = 0, returns = 0, stockLots = 0;
            decimal available = 0;
            foreach (DataRow row in _data.Rows)
            {
                string rowCustomer = Cell(row, "CustomerNo");
                if (customer.Length > 0 && rowCustomer.Length > 0 && !string.Equals(rowCustomer, customer, StringComparison.OrdinalIgnoreCase)) continue;
                switch (Cell(row, "FlowStage"))
                {
                    case "ORDER":
                        orderLines++;
                        docs.Add(Cell(row, "DocKey"));
                        if (Cell(row, "IsLate") == "True") late++;
                        if (Cell(row, "StatusCode") == "NG") ng++;
                        break;
                    case "FIFO":
                        if (Cell(row, "FifoState") == "VIOLATION") fifoBad++; else fifoOk++;
                        break;
                    case "QUEUE": queue.Add(Cell(row, "RowKey")); break;
                    case "ISSUED": issued++; break;
                    case "RETURN": returns++; break;
                    case "STOCK":
                        stockLots++;
                        decimal a;
                        if (decimal.TryParse(Cell(row, "AvailableQty"), out a)) available += a;
                        break;
                }
            }
            string scope = customer.Length > 0 ? "khách " + customer : "mọi khách";
            SetBadge("order", orderLines, late > 0 ? BadgeRed : BadgeBlue,
                orderLines + " dòng đơn giao / " + docs.Count + " phiếu (" + scope + "), trễ giờ: " + late + ", NG: " + ng);
            SetBadge("fifo", fifoBad > 0 ? fifoBad : fifoOk, fifoBad > 0 ? BadgeRed : BadgeGreen,
                "Sai thứ tự LOT: " + fifoBad + " / đạt FIFO: " + fifoOk + " (theo Site)");
            SetBadge("queue", queue.Count, BadgePurple, queue.Count + " phiếu đang chờ giao (theo Site)");
            SetBadge("issue", issued, BadgeBlue, issued + " dòng đã lưu phiếu giao (" + scope + ")");
            SetBadge("return", returns, returns > 0 ? BadgeOrange : BadgeBlue, returns + " phiếu trả / xử lý bất thường đang mở");
            SetBadge("stock", stockLots, BadgeGreen, stockLots + " LOT trong kho FG, khả dụng " + available.ToString("#,##0.###") + " (theo Site)");
            _flowMap.SetNodeAlert("trace", string.Empty, BadgeBlue);   // chưa có màn truy vết riêng: giữ biểu tượng "i"
            UpdateContext();   // làm mới tooltip node có kèm số đếm
        }

        private string Tip(string key, string text)
        {
            string info;
            return _badgeInfo.TryGetValue(key, out info) ? text + "\n" + info : text;
        }

        /// <summary>Nạp danh sách khách hàng IFS vào ô lọc, giữ lại lựa chọn hiện tại (nếu còn) và ghi nhớ tên để hiển thị trong lưới.</summary>
        private void BindCustomers(DataTable customers)
        {
            if (customers == null) return;
            object keep = _customerFilter.EditValue;
            _customerNames.Clear();
            foreach (DataRow row in customers.Rows) _customerNames[Convert.ToString(row["CustomerNo"])] = Convert.ToString(row["DisplayName"]);
            _customerFilter.Properties.DataSource = customers;
            if (keep != null && _customerNames.ContainsKey(Convert.ToString(keep))) _customerFilter.EditValue = keep;
            else _customerFilter.EditValue = null;
        }

        private string CustomerNameOf(string customerNo)
        {
            string name;
            return !string.IsNullOrWhiteSpace(customerNo) && _customerNames.TryGetValue(customerNo.Trim(), out name) ? name : string.Empty;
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
            string customerNo = text("CustomerNo");
            string customerName = CustomerNameOf(customerNo);
            _ctxCustomer.Text = customerName.Length == 0 ? customerNo : customerNo + " - " + customerName;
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
            // Node có màn đích thì bấm được; node chỉ mô tả bước (chưa có màn đích) enabled=false để không "bấm không phản hồi".
            const string info = " (chỉ mô tả bước, chưa có màn thao tác riêng)";
            bool canDispatch = UserSession.Current.HasPermission("SHIPPING.DISPATCH", "CONFIRM");
            _flowMap.SetNode("order", canDispatch ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, canDispatch,
                Tip("order", "Đơn giao IFS trong ngày: mở màn Phiếu giao hàng của khách đang chọn."));
            _flowMap.SetNode("fifo", canDispatch ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, canDispatch,
                Tip("fifo", "FIFO được kiểm khi pick LOT: mở màn Hàng chờ giao."));
            _flowMap.SetNode("queue", queue ? FlowNodeVisual.Current : FlowNodeVisual.Ready, true,
                Tip("queue", "Hàng chờ giao (pick LOT/QR): mở màn Hàng chờ giao."));
            _flowMap.SetNode("issue", _btnIssue.Enabled ? FlowNodeVisual.Ready : FlowNodeVisual.Disabled, _btnIssue.Enabled,
                Tip("issue", "Mở màn hình giao hàng hiện có (cần SHIPPING.DISPATCH / CONFIRM)."));
            _flowMap.SetNode("return", FlowNodeVisual.Ready, true,
                Tip("return", "Phiếu trả / xử lý bất thường đang mở: mở màn Quản lý tiến trình hàng lỗi."));
            _flowMap.SetNode("stock", FlowNodeVisual.Ready, true, Tip("stock", "Tồn khả dụng kho FG: mở Bản đồ kho."));
            // Chưa có màn truy vết LOT giao hàng riêng -> không bấm được (tránh bấm không phản hồi).
            _flowMap.SetNode("trace", FlowNodeVisual.Ready, false, "Truy vết LOT giao hàng (chỉ mô tả bước, chưa có màn thao tác riêng).");
        }

        /// <summary>Bấm node = mở đúng màn nghiệp vụ hiện có (cùng quyền, cùng hộp xác nhận ở màn đích); màn này không tự ghi.</summary>
        private void FlowNodeClicked(object sender, FlowNodeEventArgs e)
        {
            if (!e.Enabled)
            {
                _frame.SetStatus(string.IsNullOrWhiteSpace(e.Tooltip) ? "Node này chưa đủ điều kiện thao tác." : e.Tooltip, false);
                return;
            }
            try
            {
                switch (e.Key)
                {
                    case "issue":
                        IssueDelivery();
                        break;
                    case "order":
                        OpenDeliveryOfCustomer();
                        break;
                    case "fifo":
                    case "queue":
                        AuthorizationGuard.Demand("SHIPPING.DISPATCH", "CONFIRM");
                        FormWindowManager.ShowSingle(this, () => new PCTP.Modules.KhoVatLy.FormHangChoGiao(
                            PCTP.Modules.KhoVatLy.MainStockModuleFactory.Build().ExportService));
                        break;
                    case "return":
                        PCTP.Common.WarehouseProcessNavigator.OpenQuanLyTienTrinhHangLoi(this);
                        break;
                    case "stock":
                        PCTP.Common.WarehouseProcessNavigator.OpenBanDoKho(this);
                        break;
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Luồng kho TP", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        /// <summary>Node "Đơn giao theo ngày": mở Phiếu giao hàng của khách đang lọc (hoặc khách của dòng đang chọn).</summary>
        private void OpenDeliveryOfCustomer()
        {
            AuthorizationGuard.Demand("SHIPPING.DISPATCH", "CONFIRM");
            string customer = Convert.ToString(_customerFilter.EditValue ?? string.Empty).Trim();
            if (customer.Length == 0 && _grid.View.FocusedRowHandle >= 0)
            {
                DataRow row = _grid.View.GetFocusedDataRow();
                if (row != null) customer = Cell(row, "CustomerNo");
            }
            if (customer.Length == 0)
            {
                XtraMessageBox.Show(this, "Hãy chọn một khách hàng ở ô lọc (hoặc một dòng đơn giao) trước khi mở phiếu giao.",
                    "Đơn giao theo ngày", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            PCTP.Common.WarehouseProcessNavigator.OpenGiaoHangHVN(this, customer);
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

        private sealed class LoadResult
        {
            public FgFlowSnapshot Snapshot;
            public DataTable Customers;
            public string CustomerError;
        }

        private sealed class LoadArgs
        {
            public string Site;
            public DateTime? From;
            public DateTime? To;
        }
    }
}
