using PCTP.Infrastructure.Security;
using PCTP.Security;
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
    /// Danh sách phiếu yêu cầu linh kiện do sản xuất đã GỬI (MES.FVN_ComponentRequest, migration 183/184).
    /// Lưới trên = phiếu yêu cầu đang mở; lưới dưới = dòng linh kiện của phiếu (BOM − tồn WIP, đã tính lúc gửi), chỉ để xem.
    /// Bấm đúp một phiếu (hoặc nút XUẤT LINH KIỆN) mở màn hình "Xuất linh kiện sản xuất" kiểu Bravo (<see cref="FormXuatLinhKienSanXuat"/>):
    /// QR thùng được quét và kiểm tra điều kiện ngay tại màn hình đó, rồi xuất PART → WIP theo phiếu.
    /// Kế hoạch FIRM chưa gửi yêu cầu KHÔNG hiển thị ở đây (xem màn Điều hành sản xuất, công đoạn 02 Cấp linh kiện).
    /// </summary>
    public sealed class FormYeuCauVaXuatLinhKien : XtraForm
    {
        private readonly IComponentDemandService _service;
        private readonly IComponentRequestService _requests = MesComponentRequestComposition.Create();
        private readonly GridControl _plans = new GridControl();
        private readonly GridControl _demands = new GridControl();
        private readonly GridView _planView;
        private readonly GridView _demandView;
        // Form theo Site: mọi lệnh gọi service truyền Site tường minh và quyền kiểm theo đúng Site đó (AuthorizationGuard.DemandScope),
        // nên đổi ô Site ở đây KHÔNG được ghi vào Site làm việc của cả phiên (tránh buộc đóng các màn khác).
        private readonly FvnSiteLookupEdit _site = new FvnSiteLookupEdit { SyncActiveSite = false };
        private FvnConsoleScreenFrame _frame;

        public FormYeuCauVaXuatLinhKien()
            : this(new ComponentDemandService(new ComponentDemandRepository()))
        {
        }

        public FormYeuCauVaXuatLinhKien(IComponentDemandService service)
        {
            AuthorizationGuard.Demand("MES.COMPONENT_DEMAND", "VIEW");
            AuthorizationGuard.Demand("MES.COMPONENT_ISSUE", "VIEW");
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _planView = FvnGridLocalizer.Attach(new GridView(_plans));
            _demandView = FvnGridLocalizer.Attach(new GridView(_demands));
            Text = "Yêu cầu linh kiện và điều chuyển PART → WIP";
            StartPosition = FormStartPosition.CenterParent;
            WindowState = FormWindowState.Maximized;
            Size = new Size(1360, 850);
            MinimumSize = new Size(1050, 680);
            BuildUi();
            Load += (s, e) =>
            {
                // Site chuẩn: dbo.vFVN_Site ∩ phạm vi của cả nhu cầu linh kiện lẫn xuất PART → WIP.
                _site.LoadForFunctions(new[] { "MES.COMPONENT_DEMAND", "MES.COMPONENT_ISSUE" });
                if (_site.SiteCount == 0)
                {
                    SetStatus(string.IsNullOrEmpty(_site.LastError)
                        ? "Không tìm thấy Site trong phạm vi được cấp cho tài khoản."
                        : _site.LastError, true);
                    return;
                }
                LoadPlans();
            };
        }

        private void BuildUi()
        {
            _site.Width = 150;
            _site.SiteChanged += (s, e) => LoadPlans();
            var reload = new SimpleButton();
            FvnConsoleScreen.StyleButton(reload, "TẢI PHIẾU YÊU CẦU", 160, (s, e) => LoadPlans());
            var reconcile = new SimpleButton();
            FvnConsoleScreen.StyleButton(reconcile, "ĐỒNG BỘ YÊU CẦU BOM", 190, GenerateClick,
                UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "CREATE"));
            var board = new SimpleButton();
            FvnConsoleScreen.StyleButton(board, "PHIẾU YÊU CẦU TỪ SX", 190, (s, e) => OpenRequestBoard(),
                UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_DEMAND", "VIEW"));
            var open = new SimpleButton();
            FvnConsoleScreen.StyleButton(open, "XUẤT LINH KIỆN", 170, (s, e) => OpenIssueScreen(),
                UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "VIEW"));
            bool canConfirmIssue = UserSession.Current != null && UserSession.Current.HasPermission("MES.COMPONENT_ISSUE", "CONFIRM");
            var manualCombine = new SimpleButton();
            FvnConsoleScreen.StyleButton(manualCombine, "GHÉP LOT THỦ CÔNG", 170, (s, e) => OpenManualCombine(), canConfirmIssue);
            var splitTem = new SimpleButton();
            FvnConsoleScreen.StyleButton(splitTem, "TÁCH TEM", 110, (s, e) => OpenSplitTem(), canConfirmIssue);
            var filter = FvnConsoleScreen.CreateFilterCard(
                FvnConsoleScreen.Caption("Site"), _site, reload, reconcile, board, open, manualCombine, splitTem);

            ConfigureGrid(_plans, _planView);
            ConfigureGrid(_demands, _demandView);
            _planView.SelectionChanged += (s, e) => LoadDemand();
            // Bấm đúp vào dòng phiếu (không phải tiêu đề cột) = mở màn hình xuất linh kiện của phiếu đó.
            _plans.DoubleClick += (s, e) =>
            {
                var hit = _planView.CalcHitInfo(_plans.PointToClient(Control.MousePosition));
                if (hit.InRow || hit.InRowCell) OpenIssueScreen();
            };
            _planView.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.SuppressKeyPress = true;
                OpenIssueScreen();
            };

            var body = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, BackColor = FvnConsoleTheme.Background };
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            body.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            body.Controls.Add(Card(_plans), 0, 0);
            body.Controls.Add(Card(_demands), 0, 1);

            _frame = FvnConsoleScreen.Compose(this,
                "YÊU CẦU LINH KIỆN & XUẤT PART → WIP",
                "Sản xuất gửi yêu cầu (BOM − tồn WIP) → bấm đúp phiếu để mở màn hình Xuất linh kiện sản xuất, quét QR thùng và xuất PART → WIP | Site theo phạm vi tài khoản",
                filter, FvnConsoleScreen.FilterCardHeight, body);
        }

        private static Control Card(Control grid)
        {
            var card = new FvnCardPanel { Dock = DockStyle.Fill, Padding = new Padding(1), Margin = new Padding(0, 0, 0, 8) };
            card.Controls.Add(grid);
            return card;
        }

        private void SetStatus(string text, bool warning)
        {
            if (_frame != null) _frame.SetStatus(text, warning);
        }

        private static readonly Dictionary<string, string> PlanCaptions = new Dictionary<string, string>
        {
            { "ComponentRequestId", "Mã phiếu" }, { "RequestNo", "Số phiếu yêu cầu" }, { "SiteCode", "Site" },
            { "Status", "Trạng thái" }, { "ProductionPlanLineId", "Mã dòng kế hoạch" }, { "PlanNo", "Số kế hoạch" },
            { "ProductPartNo", "Mã thành phẩm" }, { "ProductDescription", "Mô tả thành phẩm" },
            { "ProductionLineCode", "Chuyền sản xuất" }, { "PlannedQty", "SL kế hoạch" },
            { "NeededAtUtc", "Cần lúc (UTC)" }, { "RequestedBy", "Người yêu cầu" }, { "RequestedAtUtc", "Yêu cầu lúc (UTC)" },
            { "Note", "Ghi chú" }, { "ClosedAtUtc", "Đóng lúc (UTC)" }, { "CancelReason", "Lý do hủy" },
            { "LineCount", "Số dòng" }, { "RequestedQty", "SL yêu cầu" }, { "IssuedQty", "SL đã xuất" },
            { "OpenQty", "SL còn lại" }, { "RequestType", "Loại phiếu" }, { "NgReturnNo", "Số phiếu trả NG" },
            { "DefectTicketNo", "Số phiếu lỗi" }
        };

        private static readonly Dictionary<string, string> DemandCaptions = new Dictionary<string, string>
        {
            { "ComponentRequestLineId", "Mã dòng phiếu" }, { "ComponentDemandLineId", "Mã dòng nhu cầu" },
            { "ComponentPartNo", "Mã linh kiện" }, { "ComponentDescription", "Mô tả linh kiện" }, { "UomCode", "ĐVT" },
            { "RequestedQty", "SL yêu cầu" }, { "IssuedQty", "SL đã xuất" }, { "OpenQty", "SL còn lại" },
            { "PartStockQty", "Tồn kho PART" }, { "OperationNo", "Công đoạn" }, { "SupplyMode", "Nguồn cấp" },
            { "SourceAreaCode", "Khu vực nguồn" }, { "OutstandingQty", "SL còn phải cấp" }
        };

        private static void ApplyViewCaptions(GridView view, IDictionary<string, string> captions)
        {
            view.PopulateColumns();
            FvnConsoleTheme.ApplyCaptions(view, captions);
        }

        private static string StatusText(string code)
        {
            switch ((code ?? "").Trim().ToUpperInvariant())
            {
                case "REQUESTED": return "Đã yêu cầu";
                case "PARTIAL": return "Xuất một phần";
                case "ISSUED": return "Đã xuất đủ";
                case "CANCELLED": return "Đã hủy";
                default: return code;
            }
        }

        private static string RequestTypeText(string code)
        {
            switch ((code ?? "").Trim().ToUpperInvariant())
            {
                case "NORMAL": return "Thông thường";
                case "REPLACEMENT": return "Giao bù (NG)";
                default: return code;
            }
        }

        private static string SupplyModeText(string code)
        {
            switch ((code ?? "").Trim().ToUpperInvariant())
            {
                case "BUY": return "Mua ngoài";
                case "MAKE": return "Tự sản xuất";
                default: return code;
            }
        }

        private static void ConfigureGrid(GridControl grid, GridView view)
        {
            FvnConsoleScreen.StyleGrid(grid, view);
            view.CustomColumnDisplayText += (s, e) =>
            {
                if (e.Value == null || e.Value == DBNull.Value) return;
                switch (e.Column.FieldName)
                {
                    case "Status": e.DisplayText = StatusText(Convert.ToString(e.Value)); break;
                    case "RequestType": e.DisplayText = RequestTypeText(Convert.ToString(e.Value)); break;
                    case "SupplyMode": e.DisplayText = SupplyModeText(Convert.ToString(e.Value)); break;
                }
            };
        }

        private static long CellLong(DataRow row, string name)
        {
            return row == null || row[name] == DBNull.Value ? 0 : Convert.ToInt64(row[name]);
        }

        private static decimal CellDecimal(DataRow row, string name)
        {
            return row == null || row[name] == DBNull.Value ? 0 : Convert.ToDecimal(row[name]);
        }

        private static string CellText(DataRow row, string name)
        {
            return row == null || row[name] == DBNull.Value ? "" : Convert.ToString(row[name]);
        }

        private DataRow SelectedPlan() => _planView.GetFocusedDataRow();
        private DataRow SelectedDemand() => _demandView.GetFocusedDataRow();

        private void LoadPlans(long keepRequestId = 0)
        {
            try
            {
                if (string.IsNullOrWhiteSpace(_site.SiteCode))
                    throw new InvalidOperationException("Chọn Site để tải đúng phạm vi phiếu yêu cầu được phân quyền.");
                // Chỉ phiếu SX đã gửi và còn mở (REQUESTED / PARTIAL); nhu cầu BOM chưa gửi nằm ở màn Điều hành sản xuất.
                _plans.DataSource = _requests.List(_site.SiteCode, null);
                ApplyViewCaptions(_planView, PlanCaptions);
                _planView.BestFitColumns();
                if (keepRequestId > 0)
                {
                    for (int i = 0; i < _planView.RowCount; i++)
                    {
                        var row = _planView.GetDataRow(i);
                        if (CellLong(row, "ComponentRequestId") == keepRequestId) { _planView.FocusedRowHandle = i; break; }
                    }
                }
                _frame.SetRuntime("Site " + _site.SiteCode, true);
                SetStatus(_planView.RowCount == 0
                    ? "Chưa có phiếu yêu cầu linh kiện nào đang mở. Sản xuất gửi yêu cầu ở màn Điều hành sản xuất → công đoạn 02 Cấp linh kiện → YÊU CẦU LINH KIỆN."
                    : "Phiếu yêu cầu linh kiện do sản xuất gửi (đã trừ tồn WIP). Bấm đúp phiếu (hoặc XUẤT LINH KIỆN) → quét QR thùng → XUẤT PART → WIP.", false);
                LoadDemand();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void GenerateClick(object sender, EventArgs e)
        {
            try
            {
                var row = SelectedPlan();
                var id = CellLong(row, "ProductionPlanLineId");
                if (id <= 0) throw new InvalidOperationException("Chọn một phiếu yêu cầu.");
                var demandId = _service.GenerateDemand(id, CellText(row, "SiteCode"), Environment.UserName);
                SetStatus("✔  Đã kiểm tra/đồng bộ yêu cầu BOM #" + demandId + ". Thao tác có tính idempotent.", false);
                LoadDemand();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void LoadDemand()
        {
            try
            {
                var plan = SelectedPlan();
                long requestId = CellLong(plan, "ComponentRequestId");
                DataTable lines = requestId > 0
                    ? _requests.GetLines(CellText(plan, "SiteCode"), requestId)
                    : new DataTable();
                // Dòng phiếu luôn là linh kiện BUY lấy từ kho PART; OutstandingQty = số còn phải cấp của phiếu.
                if (lines.Columns.Count > 0)
                {
                    if (!lines.Columns.Contains("SupplyMode")) lines.Columns.Add("SupplyMode", typeof(string), "'BUY'");
                    if (!lines.Columns.Contains("SourceAreaCode")) lines.Columns.Add("SourceAreaCode", typeof(string), "'PART'");
                    if (!lines.Columns.Contains("OutstandingQty")) lines.Columns.Add("OutstandingQty", typeof(decimal), "OpenQty");
                }
                _demands.DataSource = lines;
                ApplyViewCaptions(_demandView, DemandCaptions);
                _demandView.BestFitColumns();
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void OpenRequestBoard()
        {
            try
            {
                string site = _site.SiteCode;
                if (string.IsNullOrWhiteSpace(site)) throw new InvalidOperationException("Chọn Site.");
                new FormComponentRequestBoard(site).Show(this);
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void OpenIssueScreen()
        {
            try
            {
                var plan = SelectedPlan();
                long requestId = CellLong(plan, "ComponentRequestId");
                if (plan == null || requestId <= 0) throw new InvalidOperationException("Chọn một phiếu yêu cầu.");
                AuthorizationGuard.Demand("MES.COMPONENT_ISSUE", "VIEW");
                using (var form = new FormXuatLinhKienSanXuat(_service, _requests, ComponentIssueRequestInfo.FromRow(plan)))
                    form.ShowDialog(this);
                LoadPlans(requestId);   // đã xuất / còn phải cấp của phiếu có thể đã đổi
            }
            catch (Exception ex) { ShowError(ex); }
        }

        /// <summary>Ghép LOT thủ công theo Site (mọi mã linh kiện); tem FVNG|id quét ở màn hình Xuất linh kiện sản xuất.</summary>
        private void OpenManualCombine()
        {
            try
            {
                string site = _site.SiteCode;
                if (string.IsNullOrWhiteSpace(site)) throw new InvalidOperationException("Chọn Site.");
                AuthorizationGuard.Demand("MES.COMPONENT_ISSUE", "VIEW");
                using (var form = new FormGhepLotLinhKienThuCong(_service, site))
                    form.ShowDialog(this);
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void OpenSplitTem()
        {
            try
            {
                string site = _site.SiteCode;
                if (string.IsNullOrWhiteSpace(site)) throw new InvalidOperationException("Chọn Site.");
                AuthorizationGuard.Demand("MES.COMPONENT_ISSUE", "VIEW");
                using (var form = new FormTachTemLinhKien(_service, site))
                    form.ShowDialog(this);
            }
            catch (Exception ex) { ShowError(ex); }
        }

        private void ShowError(Exception ex)
        {
            SetStatus(ex.Message, true);
            XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}
