using System;
using System.Collections.Generic;
using System.Data;
using System.Configuration;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Modules.KhoLinhKien;
using PCTP.Modules.MesPlanning;
using PCTP.Modules.MesPlanning.UI;
using PCTP.Infrastructure.Security;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.KhoLinhKien.UI
{
    /// <summary>Hồ sơ nghiệp vụ riêng của một PO linh kiện. Không tạo dữ liệu giả; mọi danh sách lấy từ read model PO/HU hiện hành.</summary>
    public sealed class FormComponentPurchaseOrderDetail : XtraForm
    {
        private readonly IComponentPurchaseOrderService _po;
        private readonly long _id;
        private readonly string _site, _poNo, _supplierCode, _supplierName, _createdBy;
        private readonly DateTime _orderDate;
        private readonly int _status;
        private readonly XtraTabControl _tabs = new XtraTabControl();
        private readonly GridControl _linesGrid = new GridControl(), _planGrid = new GridControl(), _scheduleGrid = new GridControl(), _receiptGrid = new GridControl(),
            _huGrid = new GridControl(), _packGrid = new GridControl(), _splitGrid = new GridControl(), _stockGrid = new GridControl(), _historyGrid = new GridControl();
        private readonly GridView _linesView, _planView, _scheduleView, _receiptView, _huView, _packView, _splitView, _stockView, _historyView;
        private readonly LabelControl _summary = new LabelControl();
        private XtraTabPage _receiptPage;
        private readonly GridControl _packSumGrid = new GridControl(), _huSumGrid = new GridControl(), _lotStockGrid = new GridControl();
        private DataTable _lines, _lots, _events, _schedules;
        private readonly ComponentPoDeliveryScheduleRepository _scheduleRepository = new ComponentPoDeliveryScheduleRepository();

        public FormComponentPurchaseOrderDetail(IComponentPurchaseOrderService po, long purchaseOrderId,
            string site, string poNo, string supplierCode, string supplierName, DateTime orderDate,
            int status, string createdBy)
        {
            _po = po ?? throw new ArgumentNullException(nameof(po));
            if (purchaseOrderId <= 0) throw new ArgumentOutOfRangeException(nameof(purchaseOrderId));
            _id = purchaseOrderId; _site = site ?? ""; _poNo = poNo ?? "";
            _supplierCode = supplierCode ?? ""; _supplierName = supplierName ?? "";
            _orderDate = orderDate; _status = status; _createdBy = createdBy ?? "";
            _linesView = FvnGridLocalizer.Attach(new GridView(_linesGrid)); _planView = FvnGridLocalizer.Attach(new GridView(_planGrid)); _scheduleView = FvnGridLocalizer.Attach(new GridView(_scheduleGrid)); _receiptView = FvnGridLocalizer.Attach(new GridView(_receiptGrid));
            _huView = FvnGridLocalizer.Attach(new GridView(_huGrid)); _packView = FvnGridLocalizer.Attach(new GridView(_packGrid)); _splitView = FvnGridLocalizer.Attach(new GridView(_splitGrid)); _stockView = FvnGridLocalizer.Attach(new GridView(_stockGrid)); _historyView = FvnGridLocalizer.Attach(new GridView(_historyGrid));
            Text = "HỒ SƠ PO LINH KIỆN - " + _poNo;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1280, 820); MinimumSize = new Size(1000, 650);
            BuildUi();
            Load += (s, e) => Reload();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10), ColumnCount = 1, RowCount = 3 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 112));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            var header = new GroupControl { Text = "Hồ sơ PO - Thông tin đơn đặt hàng", Dock = DockStyle.Fill };
            var info = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 2, Padding = new Padding(8) };
            for (int i=0;i<4;i++) info.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,25));
            info.Controls.Add(Info("Số PO", _poNo),0,0); info.Controls.Add(Info("Nhà cung cấp", _supplierCode+" - "+_supplierName),1,0);
            info.Controls.Add(Info("Site",_site),2,0); info.Controls.Add(Info("Trạng thái",ComponentPoStatus.Text(_status)),3,0);
            info.Controls.Add(Info("Ngày đặt",_orderDate.ToString("dd/MM/yyyy")),0,1);
            info.Controls.Add(Info("Người tạo",_createdBy),1,1);
            info.Controls.Add(Info("Mã PO nội bộ",_id.ToString()),2,1);
            info.Controls.Add(Info("Nguồn dữ liệu","PO / IFS đồng bộ"),3,1);
            header.Controls.Add(info); root.Controls.Add(header,0,0);

            AddPage("Thông tin PO / dòng hàng", _linesGrid);
            AddPage("Phát hành & in tem PO (16/A4)", WithLotSummary(BuildPackPage(), _packSumGrid));
            AddPage("Kế hoạch nhận hàng", BuildPlanPage());
            _receiptPage = AddPage("Nhận hàng thực tế (luồng QR chuẩn)", BuildActionPage(_receiptGrid, "MỞ KIỂM KÊ HÀNG VỀ (QR)", OpenReceipt));
            AddPage("Tem đã phát hành / số tem HU", WithLotSummary(BuildActionPage(_huGrid, "IN LẠI TEM HU ĐANG CHỌN", () => PrintSelectedHu(_huView)), _huSumGrid));
            AddPage("Vòng đời HU", BuildSplitMergePage());
            AddPage("Đối soát nhập kho (chỉ đọc)", BuildStockPage());
            AddPage("Lịch sử PO", BuildHistoryPage());
            _tabs.Dock = DockStyle.Fill;                                  // thiếu Dock thì TableLayoutPanel giữ kích thước mặc định nhỏ
            _tabs.MultiLine = DevExpress.Utils.DefaultBoolean.True;       // 8 tab hiện thành nhiều dòng thay vì phải cuộn
            root.Controls.Add(_tabs,0,1);
            _summary.Dock = DockStyle.Fill;
            _summary.AutoSizeMode = LabelAutoSizeMode.Vertical;
            _summary.Text = "Dữ liệu được tải từ PO và lịch sử nhận hàng thực tế. Thao tác ghi nhận luôn được kiểm tra quyền ở dịch vụ.";
            root.Controls.Add(_summary,0,2);
            Controls.Add(root);
            Configure(_linesGrid,_linesView); Configure(_planGrid,_planView); Configure(_scheduleGrid,_scheduleView); Configure(_receiptGrid,_receiptView);
            Configure(_huGrid,_huView); Configure(_packGrid,_packView); Configure(_splitGrid,_splitView); Configure(_stockGrid,_stockView); Configure(_historyGrid,_historyView);
            _huView.OptionsView.ShowAutoFilterRow = true;
            _stockView.OptionsView.ShowAutoFilterRow = true;
            _historyView.OptionsView.ShowAutoFilterRow = true;
            _historyView.OptionsFind.AlwaysVisible = true;
            _splitView.OptionsSelection.MultiSelect = true;
            _splitView.OptionsSelection.MultiSelectMode = GridMultiSelectMode.RowSelect;
            _splitView.OptionsSelection.EnableAppearanceFocusedCell = false;
            _planView.FocusedRowChanged += (s,e) => LoadSchedulesForSelectedLine();
            _huView.DoubleClick += (s,e) => PrintSelectedHu(_huView);
        }

        private static Control Info(string label,string value)
        {
            return new LabelControl { Text = label + ": " + value, AutoSizeMode = LabelAutoSizeMode.Vertical,
                Appearance = { Font = new Font("Tahoma",9F,FontStyle.Regular) } };
        }

        private XtraTabPage AddPage(string caption, Control content, bool add=true)
        {
            var page = new XtraTabPage { Text = caption };
            page.Controls.Add(content);
            if(add) _tabs.TabPages.Add(page);
            return page;
        }

        public void SelectReceivingTab()
        {
            if (_receiptPage != null) _tabs.SelectedTabPage = _receiptPage;
        }

        private Control BuildPlanPage()
        {
            var panel = new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=1, RowCount=3, Padding=new Padding(4) };
            panel.RowStyles.Add(new RowStyle(SizeType.Percent,48));
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,46));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent,52));
            var bar = new FlowLayoutPanel { Dock=DockStyle.Fill, WrapContents=false, Padding=new Padding(2) };
            var add = new SimpleButton { Text="THÊM ĐỢT GIAO", Width=150, Height=30 };
            add.Click += (s,e) => { try { EditDeliverySchedule(); } catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"Kế hoạch nhận",MessageBoxButtons.OK,MessageBoxIcon.Warning); } };
            var edit = new SimpleButton { Text="SỬA ĐỢT GIAO", Width=140, Height=30 };
            edit.Click += (s,e) => { try { EditFocusedDeliverySchedule(); } catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"Kế hoạch nhận",MessageBoxButtons.OK,MessageBoxIcon.Warning); } };
            var cancel = new SimpleButton { Text="HỦY ĐỢT GIAO", Width=140, Height=30 };
            cancel.Click += (s,e) => { try { CancelFocusedDeliverySchedule(); } catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"Kế hoạch nhận",MessageBoxButtons.OK,MessageBoxIcon.Warning); } };
            var refresh = new SimpleButton { Text="TẢI LẠI LỊCH", Width=120, Height=30 };
            refresh.Click += (s,e) => Reload();
            bar.Controls.Add(add); bar.Controls.Add(edit); bar.Controls.Add(cancel); bar.Controls.Add(refresh);
            panel.Controls.Add(_planGrid,0,0); panel.Controls.Add(bar,0,1); panel.Controls.Add(_scheduleGrid,0,2);
            return panel;
        }

        private Control BuildPackPage()
        {
            var panel = new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=1, RowCount=2 };
            panel.RowStyles.Add(new RowStyle(SizeType.AutoSize));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent,100));
            var bar = new FlowLayoutPanel { Dock=DockStyle.Fill, AutoSize=true, AutoSizeMode=AutoSizeMode.GrowAndShrink, Padding=new Padding(4) };
            var packSpec = new SimpleButton { Text="QUY CÁCH ĐÓNG GÓI", Width=190, Height=32,
                Enabled=_status==ComponentPoStatus.Draft || _status==ComponentPoStatus.Validated,
                ToolTip="Khai báo số lượng/thùng trước khi phát hành PO. Sau phát hành, số HU đã cấp không tự thay đổi." };
            packSpec.Click += (s,e) => { using(var form=new PCTP.Shared.Labels.FormFvnPackagingSpec(_site)) form.ShowDialog(this); Reload(); };
            var issue = new SimpleButton { Text="PHÁT HÀNH TEM HU", Width=170, Height=32,
                Enabled=_status==ComponentPoStatus.Released || _status==ComponentPoStatus.PartiallyReceived,
                ToolTip="Tạo HU chờ nhận (có LabelId, QR v3) cho phần tem còn thiếu của PO đã phát hành. Chưa in; bấm IN BỘ TEM để in 16 tem/A4." };
            issue.Click += (s,e) =>
            {
                try
                {
                    int created=new ComponentPoLabelService(new ComponentPoLabelRepository()).IssueMissing(_id);
                    XtraMessageBox.Show(this,created>0?"Đã phát hành "+created+" tem HU cho PO "+_poNo+". Bấm IN BỘ TEM HU để in.":"PO "+_poNo+" đã phát hành đủ tem HU.","Phát hành tem HU",MessageBoxButtons.OK,MessageBoxIcon.Information);
                    Reload();
                }
                catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"Phát hành tem HU",MessageBoxButtons.OK,MessageBoxIcon.Warning); }
            };
            var printSelected = new SimpleButton { Text="IN TEM HU ĐANG CHỌN", Width=190, Height=32,
                Enabled=_status==ComponentPoStatus.Released || _status==ComponentPoStatus.PartiallyReceived || _status==ComponentPoStatus.Received };
            printSelected.Click += (s,e) => { try { PrintSelectedSupplierHu(); } catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"In tem HU",MessageBoxButtons.OK,MessageBoxIcon.Warning); } };
            var print = new SimpleButton { Text="IN BỘ TEM HU GỬI NHÀ CUNG CẤP (16 TEM/A4)", Width=360, Height=32, Enabled=_status==ComponentPoStatus.Released || _status==ComponentPoStatus.PartiallyReceived || _status==ComponentPoStatus.Received };
            print.Click += (s,e) =>
            {
                try
                {
                    string result = ComponentPoLabelFlow.PrintSupplierSet(this,_id,_poNo);
                    if (!string.IsNullOrWhiteSpace(result))
                        XtraMessageBox.Show(this,result,"Tem HU gửi nhà cung cấp",MessageBoxButtons.OK,MessageBoxIcon.Information);
                    Reload();
                }
                catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"In tem HU",MessageBoxButtons.OK,MessageBoxIcon.Warning); }
            };
            var refresh = new SimpleButton { Text="TẢI LẠI", Width=100, Height=32 };
            refresh.Click += (s,e) => Reload();
            bar.Controls.Add(packSpec); bar.Controls.Add(issue); bar.Controls.Add(printSelected); bar.Controls.Add(print); bar.Controls.Add(refresh);
            panel.Controls.Add(bar,0,0); panel.Controls.Add(_packGrid,0,1);
            return panel;
        }

        private Control BuildSplitMergePage()
        {
            var panel = new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=1, RowCount=3, Padding=new Padding(4) };
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,48));
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,58));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent,100));

            var heading = new LabelControl
            {
                Dock=DockStyle.Fill,
                AutoSizeMode=LabelAutoSizeMode.None,
                Appearance={ TextOptions={ VAlignment=DevExpress.Utils.VertAlignment.Center, WordWrap=DevExpress.Utils.WordWrap.Wrap } },
                Text="SỔ HU ĐANG HIỆU LỰC CỦA PO. Chọn một HU để tách; chọn 2–20 HU cùng mã hàng để ghép. Tách/ghép tạo QR HU mới, tem nguồn chuyển RETIRED sau khi tem mới in thành công; không ghi tăng/giảm tồn kho."
            };

            var bar = new FlowLayoutPanel { Dock=DockStyle.Fill, WrapContents=false, Padding=new Padding(4) };
            var split = new SimpleButton { Text="TÁCH HU ĐANG CHỌN", Width=190, Height=34 };
            split.Click += (s,e) => { try { SplitSelectedHu(_splitView); } catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"Tách HU",MessageBoxButtons.OK,MessageBoxIcon.Warning); } };
            var merge = new SimpleButton { Text="GHÉP CÁC HU ĐÃ CHỌN", Width=210, Height=34 };
            merge.Click += (s,e) => { try { MergeSelectedHu(_splitView); } catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"Ghép HU",MessageBoxButtons.OK,MessageBoxIcon.Warning); } };
            var lifecycle = new SimpleButton { Text="SỔ VÒNG ĐỜI / LINEAGE", Width=210, Height=34 };
            var huSession = UserSession.Current;
            bool canHuSplit = huSession != null
                && huSession.HasPermission("HU.COMPONENT", "VIEW")
                && huSession.HasPermission("HU.COMPONENT.SPLIT", "CREATE")
                && huSession.HasPermission("HU.COMPONENT", "PRINT")
                && huSession.HasDataScope("HU.COMPONENT", "SITE", _site, _site)
                && huSession.HasDataScope("HU.COMPONENT.SPLIT", "SITE", _site, _site);
            bool canHuMerge = huSession != null
                && huSession.HasPermission("HU.COMPONENT", "VIEW")
                && huSession.HasPermission("HU.COMPONENT.MERGE", "CREATE")
                && huSession.HasPermission("HU.COMPONENT", "PRINT")
                && huSession.HasDataScope("HU.COMPONENT", "SITE", _site, _site)
                && huSession.HasDataScope("HU.COMPONENT.MERGE", "SITE", _site, _site);
            split.Enabled = canHuSplit;
            merge.Enabled = canHuMerge;
            lifecycle.Enabled = huSession != null && huSession.HasPermission("HU.COMPONENT", "VIEW")
                && huSession.HasDataScope("HU.COMPONENT", "SITE", _site, _site);
            lifecycle.Click += (s,e) => OpenHuLifecycle();
            var refresh = new SimpleButton { Text="TẢI LẠI", Width=105, Height=34 };
            refresh.Click += (s,e) => Reload();
            bar.Controls.Add(split);
            bar.Controls.Add(merge);
            bar.Controls.Add(lifecycle);
            bar.Controls.Add(refresh);

            panel.Controls.Add(heading,0,0);
            panel.Controls.Add(bar,0,1);
            panel.Controls.Add(_splitGrid,0,2);
            return panel;
        }

        private Control BuildStockPage()
        {
            var panel = new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=1, RowCount=2, Padding=new Padding(4) };
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,52));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent,100));
            // 1 hàng, 3 cột: ghi chú co giãn | nút Slot | nút Đối soát lại -> không còn nút bị chồng/khuất
            var top = new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=3, RowCount=1 };
            top.RowStyles.Add(new RowStyle(SizeType.Percent,100));
            top.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,100));
            top.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute,270));
            top.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute,160));
            var note = new LabelControl
            {
                Dock=DockStyle.Fill,
                AutoSizeMode=LabelAutoSizeMode.None,
                Appearance={ TextOptions={ WordWrap=DevExpress.Utils.WordWrap.Wrap, VAlignment=DevExpress.Utils.VertAlignment.Center } },
                Text="Đối soát nhập kho theo phiếu nhận. Tab 3 đã ghi nhận phiếu nhận + giao dịch tồn kho + Slot PART trong cùng transaction; không ghi sổ lần hai tại đây."
            };
            var map = new SimpleButton { Text="QUẢN LÝ SLOT / LOCATION IFS", Dock=DockStyle.Fill, Margin=new Padding(4,6,4,6) };
            map.Click += (s,e) => { try { OpenSlotMapping(); } catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"Vị trí kho linh kiện",MessageBoxButtons.OK,MessageBoxIcon.Warning); } };
            var refresh = new SimpleButton { Text="ĐỐI SOÁT LẠI", Dock=DockStyle.Fill, Margin=new Padding(4,6,4,6) };
            refresh.Click += (s,e) => Reload();
            top.Controls.Add(note,0,0);
            top.Controls.Add(map,1,0);
            top.Controls.Add(refresh,2,0);
            panel.Controls.Add(top,0,0);
            panel.Controls.Add(_stockGrid,0,1);
            panel.RowCount=4;
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,24));
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,170));
            panel.Controls.Add(new LabelControl { Text="TỒN LOT SO VỚI SỐ LƯỢNG TRÊN TEM (chỉ cảnh báo; Lệch > 0: hàng chưa có tem, Lệch < 0: tem vượt tồn)", Dock=DockStyle.Fill },0,2);
            InitSideGrid(_lotStockGrid);
            panel.Controls.Add(_lotStockGrid,0,3);
            return panel;
        }

        private Control BuildHistoryPage()
        {
            var panel = new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=1, RowCount=2, Padding=new Padding(4) };
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,38));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent,100));
            var bar = new FlowLayoutPanel { Dock=DockStyle.Fill, Padding=new Padding(2) };
            var refresh = new SimpleButton { Text="TẢI LẠI LỊCH SỬ", Width=150, Height=30 };
            refresh.Click += (s,e) => Reload();
            var clear = new SimpleButton { Text="XÓA BỘ LỌC", Width=120, Height=30 };
            clear.Click += (s,e) => { _historyView.ClearColumnsFilter(); _historyView.FindFilterText=string.Empty; };
            var lifecycle = new SimpleButton { Text="VÒNG ĐỜI TỪNG TEM HU", Width=210, Height=30 };
            lifecycle.Click += (s,e) => OpenHuLifecycle();
            bar.Controls.Add(refresh); bar.Controls.Add(clear); bar.Controls.Add(lifecycle);
            panel.Controls.Add(bar,0,0);
            panel.Controls.Add(_historyGrid,0,1);
            return panel;
        }

        private void OpenHuLifecycle()
        {
            try
            {
                AuthorizationGuard.DemandScope("HU.COMPONENT","SITE",_site,_site);
                DataSet lifecycle = _po.ListHuLifecycle(_id);
                if (lifecycle == null || lifecycle.Tables.Count != 3 || lifecycle.Tables[0].Rows.Count == 0)
                {
                    XtraMessageBox.Show(this,
                        "PO chưa có HU được cấp hoặc read model vòng đời chưa có dữ liệu. Kiểm tra migrations 327 và 331 cùng trạng thái phát hành PO.",
                        "Vòng đời tem HU",MessageBoxButtons.OK,MessageBoxIcon.Information);
                    return;
                }
                using(var form=new FormComponentHuLifecycle(_poNo,lifecycle))
                    form.ShowDialog(this);
            }
            catch(Exception ex)
            {
                XtraMessageBox.Show(this,"Không tải được vòng đời từng tem HU: "+ex.Message,
                    "Vòng đời tem HU",MessageBoxButtons.OK,MessageBoxIcon.Warning);
            }
        }

        private void OpenSlotMapping()
        {
            AuthorizationGuard.DemandScope(SlotMesLocationRepository.FunctionCode,"SITE",_site,_site);
            using(var form=new FormSlotMesLocation(_site)) form.ShowDialog(this);
            Reload();
        }

        private Control BuildActionPage(GridControl grid,string caption,Action action)
        {
            var panel = new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=1, RowCount=2 };
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,44));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent,100));
            var bar = new FlowLayoutPanel { Dock=DockStyle.Fill, Padding=new Padding(4) };
            var button = new SimpleButton { Text=caption, Width=300, Height=32 };
            button.Click += (s,e) => { try { action(); } catch(Exception ex) { XtraMessageBox.Show(this,ex.Message,"PO linh kiện",MessageBoxButtons.OK,MessageBoxIcon.Warning); } };
            bar.Controls.Add(button); panel.Controls.Add(bar,0,0); panel.Controls.Add(grid,0,1);
            return panel;
        }

        private static void Configure(GridControl grid,GridView view)
        {
            grid.MainView=view; grid.Dock=DockStyle.Fill;
            view.OptionsBehavior.Editable=false; view.OptionsView.ShowGroupPanel=false;
            view.OptionsView.ShowIndicator=true; view.OptionsSelection.EnableAppearanceFocusedCell=false;
            view.OptionsView.ColumnAutoWidth=false;
        }

        private void Reload()
        {
            try
            {
                _lines=_po.ListLines(_id); _lots=_po.ListLotReceipts(_id); _events=_po.ListEvents(_id);
                try { _schedules=_scheduleRepository.ListForPurchaseOrder(_id); }
                catch(Exception scheduleEx) { _schedules=new DataTable(); _summary.Text="Chưa tải được lịch giao (kiểm tra migration 326): "+scheduleEx.Message; }
                string temWarning=string.Empty;
                DataTable huBook=null;
                try { huBook=_po.ListHuLifecycle(_id).Tables["HandlingUnits"]; }
                catch(Exception bookEx) { temWarning=" Chưa tải được sổ tem (migration 338): "+bookEx.Message; }
                _linesGrid.DataSource=_lines; _planGrid.DataSource=BuildPlanRows(_lines,_schedules); _receiptGrid.DataSource=ReceiptRows(_lots); _huGrid.DataSource=ComponentPoTemRows.Sort(BuildHuRows(_lots),"PartNo","InternalLotNo","PlannedContainerCode"); _packGrid.DataSource=ComponentPoTemRows.Sort(UniqueLotRows(_lots),"PartNo","InternalLotNo","PlannedContainerCode"); _splitGrid.DataSource=huBook==null?ReceivedHuRows(_lots):ComponentPoTemRows.Workable(huBook,ReceivedQrs(_lots),LoadHeldQrs(ref temWarning)); _stockGrid.DataSource=StockRows(_lots); _historyGrid.DataSource=_events;
                Format(_linesView,new[]{ "LineNo|Dòng|55","PartNo|Mã hàng|160","PartDescription|Tên hàng|220","UnitCode|ĐVT|60","OrderQty|SL đặt|90","ReceivedQty|SL đã nhận|100","RemainingQty|SL còn lại|100" });
                Format(_planView,new[]{ "LineNo|Dòng|55","PartNo|Mã hàng|150","PartDescription|Tên hàng|190","NeedByDate|Hạn giao PO|110","NextDeliveryDate|Đợt giao kế tiếp|120","OrderQty|SL đặt|85","ScheduledQty|SL theo lịch|100","ScheduledReceivedQty|SL đã giao theo lịch|125","ReceivedQty|SL đã nhận|95","RemainingQty|SL còn lại|95","UnscheduledReceiptQty|SL ngoài lịch|105","VarianceQty|Chênh lệch|95","DelayDays|Trễ (ngày)|85","DeliveryStatus|Cảnh báo giao|130","LotCount|Số HU đã cấp|95","PlannedHuQty|SL đã chia HU|110","UnprintedHuCount|HU chưa in tem|110" });
                Format(_scheduleView,new[]{ "ScheduleNo|Đợt|55","PartNo|Mã hàng|130","ExpectedDeliveryDate|Ngày giao dự kiến|130","PlannedQty|SL kế hoạch|100","ActualQty|SL thực nhận|100","RemainingQty|SL còn phải giao|115","DeliveryStatus|Tình trạng|120","Remarks|Ghi chú|220" });
                Format(_receiptView,new[]{ "InternalLotNo|LOT|180","PartNo|Mã hàng|150","ReceiptNo|Phiếu nhận|150","ReceiptQty|SL lần nhận|90","ReceivedQty|Tổng đã nhận|100","ReceivedAtUtc|Ngày nhận (UTC)|140","DeliveryScheduleNo|Đợt giao|70","ScheduledDeliveryDate|Ngày giao dự kiến|130","TargetSlotDisplay|Kho / Khu vực / Vị trí|280","ReceivedHuQr|QR HU nhận thực tế|300","PrintStatus|Trạng thái tem|110","InventoryTransactionId|Giao dịch kho|130" });
                Format(_huView,new[]{ "PlannedContainerCode|Mã thùng HU|180","PartNo|Mã hàng|150","InternalLotNo|LOT|180","PlannedQty|SL cấp cho NCC|110","PlannedHuQr|QR HU gốc|300","PlannedHuStatus|Trạng thái vật lý|120","PlannedLifecycleState|Vòng đời|130","PlannedPrintStatus|Trạng thái tem|110","PlannedPrintedAtUtc|In lúc (UTC)|140","ReceivedHuQr|QR HU nhận thực tế|300","HandlingUnitStatus|Trạng thái nhận|130" });
                Format(_packView,new[]{ "PlannedContainerCode|Mã thùng HU dự kiến|180","PartNo|Mã hàng|150","InternalLotNo|LOT|180","PlannedQty|SL dự kiến|100","PackQty|SL / thùng theo quy cách|110","PackFillStatus|Đóng gói|130","PlannedHuQr|QR HU gửi NCC|300","PlannedHuStatus|Trạng thái vật lý|120","PlannedLifecycleState|Vòng đời HU|140","PlannedPrintStatus|Trạng thái in|110","PlannedPrintedAtUtc|In lúc (UTC)|140","ReceivedQty|SL đã nhận|100","LotStatus|Trạng thái LOT|120" });
                Format(_splitView,new[]{ "ContainerCode|Mã thùng HU|180","PartNo|Mã hàng|150","InternalLotNo|LOT|180","ReceiptQty|Số lượng nhận|100","ReceivedHuQr|QR HU hiện hành|320","LifecycleState|Vòng đời HU|120","HuRole|Nguồn gốc tem|200","ParentQr|Tem cha|260","HeldBy|Đang giữ bởi|140","TargetSlotDisplay|Vị trí kho|260" });
                Format(_stockView,new[]{ "ReceiptNo|Phiếu nhận|140","PartNo|Mã hàng|140","InternalLotNo|LOT|160","ReceiptQty|SL nhập kho|100","DeliveryScheduleNo|Đợt giao|70","ScheduledDeliveryDate|Ngày giao dự kiến|130","TargetSlotDisplay|Kho / Khu vực / Slot nhận|300","TargetLocationNo|Location IFS|120","InventoryTransactionId|Mã giao dịch kho|140","StockPostingStatus|Đối soát ghi sổ|140","ReceivedHuQr|QR HU đã nhận|280","LifecycleState|Trạng thái HU|120" });
                Format(_historyView,new[]{ "OccurredAtUtc|Thời gian (UTC)|140","ActionName|Thao tác|150","FromStatus|Trạng thái trước|110","ToStatus|Trạng thái sau|110","ActorCode|Người thực hiện|130","Reason|Ghi chú|260" });
                BindLotSummary(_packSumGrid,huBook); BindLotSummary(_huSumGrid,huBook);
                BindLotStock(ref temWarning);
                LoadSchedulesForSelectedLine();
                _summary.Text="Đã tải "+_lines.Rows.Count+" dòng PO, "+_lots.Rows.Count+" dòng LOT/nhận hàng, "+(_schedules==null?0:_schedules.Rows.Count)+" đợt giao. HU đã cấp: "+CountPlannedHu(_lots)+", HU đã nhận: "+CountHu(_lots)+", giao dịch kho đã ghi sổ: "+PostedStockRows(_lots).Rows.Count+", cần đối soát: "+PendingStockRows(_lots).Rows.Count+". Tab 7 chỉ kiểm tra chứng từ kho; ghi nhận tồn kho đã được thực hiện nguyên tử cùng phiếu nhận ở Tab 3."+temWarning;
            }
            catch(Exception ex) { _summary.Text="Không tải được hồ sơ PO: "+ex.Message; }
        }

        private static DataTable BuildPlanRows(DataTable source, DataTable schedules)
        {
            DataTable result=source==null?new DataTable():source.Copy();
            if(result.Columns.Count==0) return result;
            if(!result.Columns.Contains("VarianceQty")) result.Columns.Add("VarianceQty",typeof(decimal));
            if(!result.Columns.Contains("DelayDays")) result.Columns.Add("DelayDays",typeof(int));
            if(!result.Columns.Contains("DeliveryStatus")) result.Columns.Add("DeliveryStatus",typeof(string));
            if(!result.Columns.Contains("ScheduledQty")) result.Columns.Add("ScheduledQty",typeof(decimal));
            if(!result.Columns.Contains("ScheduledReceivedQty")) result.Columns.Add("ScheduledReceivedQty",typeof(decimal));
            if(!result.Columns.Contains("UnscheduledReceiptQty")) result.Columns.Add("UnscheduledReceiptQty",typeof(decimal));
            if(!result.Columns.Contains("NextDeliveryDate")) result.Columns.Add("NextDeliveryDate",typeof(DateTime));
            DateTime today=DateTime.Today;
            foreach(DataRow row in result.Rows)
            {
                decimal ordered=Value(row,"OrderQty"),received=Value(row,"ReceivedQty"),remaining=Value(row,"RemainingQty"),closed=Value(row,"ShortClosedQty");
                row["VarianceQty"]=received-ordered;
                long lineId=Convert.ToInt64(row["PurchaseOrderLineId"]);
                DataRow[] lineSchedules=schedules==null || !schedules.Columns.Contains("PurchaseOrderLineId")
                    ? new DataRow[0] : schedules.Select("PurchaseOrderLineId="+lineId.ToString(CultureInfo.InvariantCulture));
                decimal scheduled=0m,scheduledReceived=0m;
                DateTime? nextDue=null;
                foreach(DataRow schedule in lineSchedules)
                {
                    if(string.Equals(Convert.ToString(schedule["Status"]),"CANCELLED",StringComparison.OrdinalIgnoreCase)) continue;
                    scheduled+=Value(schedule,"PlannedQty");
                    scheduledReceived+=Value(schedule,"ActualQty");
                    if(Value(schedule,"RemainingQty")>0m && !schedule.IsNull("ExpectedDeliveryDate"))
                    {
                        DateTime d=Convert.ToDateTime(schedule["ExpectedDeliveryDate"]).Date;
                        if(!nextDue.HasValue || d<nextDue.Value) nextDue=d;
                    }
                }
                row["ScheduledQty"]=scheduled;
                row["ScheduledReceivedQty"]=scheduledReceived;
                row["UnscheduledReceiptQty"]=Math.Max(0m,received-scheduledReceived);
                row["NextDeliveryDate"]=nextDue.HasValue?(object)nextDue.Value:DBNull.Value;
                DateTime fallback;
                DateTime due=nextDue ?? (DateTime.TryParse(Convert.ToString(row["NeedByDate"]),out fallback)?fallback:DateTime.MinValue);
                int delay=due!=DateTime.MinValue && remaining>0 && due.Date<today?(today-due.Date).Days:0;
                row["DelayDays"]=delay;
                string status;
                if(received>ordered) status="GIAO DƯ";
                else if(closed>0 && remaining<=0) status="ĐÓNG THIẾU";
                else if(scheduled>0m && scheduledReceived>scheduled) status="GIAO DƯ LỊCH";
                else if(remaining<=0) status="ĐÃ ĐỦ";
                else if(delay>0 && scheduled>scheduledReceived && scheduled>0m) status="GIAO THIẾU / QUÁ HẠN";
                else if(delay>0) status="QUÁ HẠN";
                else if(scheduled>0m && scheduledReceived>=scheduled) status="ĐỦ LỊCH / CÒN PO";
                else if(received>0) status="ĐANG NHẬN";
                else if(scheduled>0m) status="ĐÃ LẬP LỊCH";
                else status="CHƯA LẬP LỊCH";
                row["DeliveryStatus"]=status;
            }
            return result;
        }

        private void LoadSchedulesForSelectedLine()
        {
            if(_planView==null || _planView.FocusedRowHandle<0)
            {
                _scheduleGrid.DataSource=new DataTable();
                return;
            }
            object id=_planView.GetFocusedRowCellValue("PurchaseOrderLineId");
            if(id==null || id==DBNull.Value)
            {
                _scheduleGrid.DataSource=new DataTable();
                return;
            }
            try
            {
                _scheduleGrid.DataSource=_scheduleRepository.ListForLine(Convert.ToInt64(id));
                Format(_scheduleView,new[]{ "ScheduleNo|Đợt|55","PartNo|Mã hàng|130","ExpectedDeliveryDate|Ngày giao dự kiến|130","PlannedQty|SL kế hoạch|100","ActualQty|SL thực nhận|100","RemainingQty|SL còn phải giao|115","DeliveryStatus|Tình trạng|120","Remarks|Ghi chú|220" });
            }
            catch(Exception ex)
            {
                _scheduleGrid.DataSource=new DataTable();
                _summary.Text="Chưa đọc được lịch giao. Kiểm tra migration 326: "+ex.Message;
            }
        }

        private long SelectedPlanLineId()
        {
            int row=_planView.FocusedRowHandle;
            if(row<0) throw new InvalidOperationException("Chọn một dòng PO ở bảng kế hoạch trước.");
            return Convert.ToInt64(_planView.GetRowCellValue(row,"PurchaseOrderLineId"));
        }

        private static bool TryScheduleDate(string value,out DateTime date)
        {
            return DateTime.TryParseExact((value??string.Empty).Trim(),
                new[]{"dd/MM/yyyy","d/M/yyyy","yyyy-MM-dd"},
                CultureInfo.GetCultureInfo("vi-VN"),DateTimeStyles.None,out date);
        }

        private static bool TryScheduleQty(string value,out decimal qty)
        {
            return decimal.TryParse((value??string.Empty).Trim(),NumberStyles.Number,
                       CultureInfo.GetCultureInfo("vi-VN"),out qty)
                || decimal.TryParse((value??string.Empty).Trim(),NumberStyles.Number,
                       CultureInfo.InvariantCulture,out qty);
        }

        private void EditFocusedDeliverySchedule()
        {
            int row=_scheduleView.FocusedRowHandle;
            if(row<0) throw new InvalidOperationException("Chọn một đợt giao cần sửa.");
            long scheduleId=Convert.ToInt64(_scheduleView.GetRowCellValue(row,"DeliveryScheduleId"));
            long lineId=Convert.ToInt64(_scheduleView.GetRowCellValue(row,"PurchaseOrderLineId"));
            EditDeliverySchedule(scheduleId,lineId,row);
        }

        private void EditDeliverySchedule(long? scheduleId=null,long? lineId=null,int scheduleRow=-1)
        {
            AuthorizationGuard.DemandActionAndScope(ComponentPoStatus.Function,
                scheduleId.HasValue?"CONFIRM":"CREATE","SITE",_site,_site);
            long targetLine=lineId ?? SelectedPlanLineId();
            DateTime due=DateTime.Today;
            decimal qty=0m;
            string remarks=string.Empty;
            if(scheduleRow>=0)
            {
                due=Convert.ToDateTime(_scheduleView.GetRowCellValue(scheduleRow,"ExpectedDeliveryDate")).Date;
                qty=Convert.ToDecimal(_scheduleView.GetRowCellValue(scheduleRow,"PlannedQty"));
                remarks=Convert.ToString(_scheduleView.GetRowCellValue(scheduleRow,"Remarks"));
            }
            else
            {
                object needBy=_planView.GetFocusedRowCellValue("NeedByDate");
                if(needBy!=null && needBy!=DBNull.Value) due=Convert.ToDateTime(needBy).Date;
            }
            string dateText=XtraInputBox.Show("Ngày giao dự kiến (dd/MM/yyyy):","Kế hoạch giao PO "+_poNo,due.ToString("dd/MM/yyyy"));
            if(string.IsNullOrWhiteSpace(dateText)) return;
            if(!TryScheduleDate(dateText,out due)) throw new InvalidOperationException("Ngày giao không hợp lệ. Dùng dd/MM/yyyy.");
            string qtyText=XtraInputBox.Show("Số lượng dự kiến của đợt giao:","Kế hoạch giao PO "+_poNo,
                qty>0?qty.ToString("0.###",CultureInfo.InvariantCulture):string.Empty);
            if(string.IsNullOrWhiteSpace(qtyText)) return;
            if(!TryScheduleQty(qtyText,out qty) || qty<=0m) throw new InvalidOperationException("Số lượng đợt giao phải lớn hơn 0.");
            remarks=XtraInputBox.Show("Ghi chú (không bắt buộc):","Kế hoạch giao PO "+_poNo,remarks) ?? string.Empty;
            _scheduleRepository.Save(_site,scheduleId,targetLine,due,qty,remarks,AuthorizationGuard.ActorCode);
            Reload();
        }

        private void CancelFocusedDeliverySchedule()
        {
            AuthorizationGuard.DemandActionAndScope(ComponentPoStatus.Function,"CANCEL","SITE",_site,_site);
            int row=_scheduleView.FocusedRowHandle;
            if(row<0) throw new InvalidOperationException("Chọn một đợt giao cần hủy.");
            long scheduleId=Convert.ToInt64(_scheduleView.GetRowCellValue(row,"DeliveryScheduleId"));
            string reason=XtraInputBox.Show("Lý do hủy đợt giao (bắt buộc):","Hủy lịch giao PO "+_poNo,string.Empty);
            if(string.IsNullOrWhiteSpace(reason)) return;
            _scheduleRepository.Cancel(_site,scheduleId,reason,AuthorizationGuard.ActorCode);
            Reload();
        }

        private static decimal Value(DataRow row,string column)
        {
            return row.Table.Columns.Contains(column) && !row.IsNull(column)
                ? Convert.ToDecimal(row[column]) : 0m;
        }

        private static DataTable ReceiptRows(DataTable source)
        {
            DataTable result=source==null?new DataTable():source.Clone();
            if(source==null || !source.Columns.Contains("ReceiptNo")) return result;
            foreach(DataRow row in source.Rows)
                if(!row.IsNull("ReceiptNo") && !string.IsNullOrWhiteSpace(Convert.ToString(row["ReceiptNo"])))
                    result.ImportRow(row);
            return result;
        }

        private static void InitSideGrid(GridControl grid)
        {
            var view=new GridView(grid);
            grid.MainView=view;
            view.OptionsBehavior.Editable=false;
            view.OptionsView.ShowGroupPanel=false;
            grid.Dock=DockStyle.Fill;
        }

        private static Control WithLotSummary(Control content,GridControl summary)
        {
            var panel=new TableLayoutPanel { Dock=DockStyle.Fill, ColumnCount=1, RowCount=2 };
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,110));
            panel.RowStyles.Add(new RowStyle(SizeType.Percent,100));
            InitSideGrid(summary);
            content.Dock=DockStyle.Fill;
            panel.Controls.Add(summary,0,0); panel.Controls.Add(content,0,1);
            return panel;
        }

        private static void BindLotSummary(GridControl grid,DataTable huBook)
        {
            grid.DataSource=ComponentPoTemRows.LotSummary(huBook);
            Format((GridView)grid.MainView,new[]{ "PartNo|Mã hàng|160","InternalLotNo|LOT|180","Issued|Đã phát|80","Printed|Đã in (lần cuối)|110","Active|Hiệu lực|80","Retired|Đã thay thế|100","Voided|Đã hủy|80" });
        }

        private static HashSet<string> ReceivedQrs(DataTable source) => new HashSet<string>(
            ReceivedHuRows(source).Rows.Cast<DataRow>().Select(r=>Convert.ToString(r["ReceivedHuQr"])),StringComparer.OrdinalIgnoreCase);

        private Dictionary<string,string> LoadHeldQrs(ref string warning)
        {
            var held=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                using(var cn=new SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
                using(var cmd=new SqlCommand("SELECT h.QrPayload,k.LotPlanId FROM MES.vw_FVN_LotPlanHeldHu k JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=k.HandlingUnitId WHERE h.SiteCode=@Site",cn))
                {
                    cmd.Parameters.Add("@Site",SqlDbType.NVarChar,30).Value=_site;
                    cn.Open();
                    using(var reader=cmd.ExecuteReader())
                        while(reader.Read()) held[reader.GetString(0)]="Kế hoạch #"+Convert.ToInt64(reader[1]);
                }
            }
            catch(SqlException ex) { warning+=" Chưa xem được thùng đang giữ (migration 359): "+ex.Message; }
            return held;
        }

        private void BindLotStock(ref string warning)
        {
            var table=new DataTable();
            var lots=_lots.Columns.Contains("InternalLotNo")
                ? _lots.Rows.Cast<DataRow>().Where(r=>!r.IsNull("InternalLotNo")).Select(r=>Convert.ToString(r["InternalLotNo"])).Distinct(StringComparer.OrdinalIgnoreCase).ToList()
                : new List<string>();
            try
            {
                if(lots.Count>0)
                {
                    using(var cn=new SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
                    using(var cmd=new SqlCommand())
                    {
                        cmd.Connection=cn;
                        var names=new List<string>();
                        for(int i=0;i<lots.Count;i++) { names.Add("@L"+i); cmd.Parameters.Add("@L"+i,SqlDbType.NVarChar,120).Value=lots[i]; }
                        cmd.Parameters.Add("@Site",SqlDbType.NVarChar,30).Value=_site;
                        cmd.CommandText="SELECT PartNo,LotNo,StockQty,TemQty,DiffQty,ActiveTem,PrintOverdueTem FROM MES.vw_FVN_LotStockVsTem WHERE Kind='COMPONENT' AND SiteCode=@Site AND LotNo IN("+string.Join(",",names)+") ORDER BY PartNo,LotNo";
                        using(var adapter=new SqlDataAdapter(cmd)) adapter.Fill(table);
                    }
                }
            }
            catch(SqlException ex) { warning+=" Chưa đối soát được tồn LOT với tem (migration 358): "+ex.Message; }
            _lotStockGrid.DataSource=table;
            Format((GridView)_lotStockGrid.MainView,new[]{ "PartNo|Mã hàng|160","LotNo|LOT|180","StockQty|Tồn LOT|100","TemQty|SL trên tem|100","DiffQty|Lệch|90","ActiveTem|Tem hiệu lực|100","PrintOverdueTem|Chờ in >24h|100" });
        }

        private static DataTable BuildHuRows(DataTable source)
        {
            DataTable result=source==null?new DataTable():source.Clone();
            if(source==null || !source.Columns.Contains("PlannedHuQr")) return result;
            var seen=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var groups=source.Rows.Cast<DataRow>()
                .GroupBy(r=>r.IsNull("PlannedHuQr")?string.Empty:Convert.ToString(r["PlannedHuQr"]));
            foreach(var group in groups)
            {
                DataRow latest=group.OrderByDescending(r=>r.IsNull("ReceivedAtUtc")?DateTime.MinValue:Convert.ToDateTime(r["ReceivedAtUtc"])).First();
                string planned=group.Key;
                if(planned.Length>0 && seen.Add(planned)) result.ImportRow(latest);

                foreach(DataRow row in group)
                {
                    string received=row.IsNull("ReceivedHuQr")?string.Empty:Convert.ToString(row["ReceivedHuQr"]);
                    if(received.Length==0 || !seen.Add(received)) continue;
                    DataRow actual=result.NewRow();
                    actual.ItemArray=(object[])row.ItemArray.Clone();
                    actual["PlannedHuQr"]=received;
                    if(result.Columns.Contains("PlannedContainerCode") && result.Columns.Contains("ContainerCode"))
                        actual["PlannedContainerCode"]=row.IsNull("ContainerCode")?DBNull.Value:row["ContainerCode"];
                    if(result.Columns.Contains("PlannedHuStatus") && result.Columns.Contains("HandlingUnitStatus"))
                        actual["PlannedHuStatus"]=row.IsNull("HandlingUnitStatus")?DBNull.Value:row["HandlingUnitStatus"];
                    if(result.Columns.Contains("PlannedLifecycleState") && result.Columns.Contains("LifecycleState"))
                        actual["PlannedLifecycleState"]=row.IsNull("LifecycleState")?DBNull.Value:row["LifecycleState"];
                    if(result.Columns.Contains("PlannedQty") && result.Columns.Contains("ReceiptQty"))
                        actual["PlannedQty"]=row.IsNull("ReceiptQty")?0m:row["ReceiptQty"];
                    if(result.Columns.Contains("PlannedPrintStatus") && result.Columns.Contains("PrintStatus"))
                        actual["PlannedPrintStatus"]=row.IsNull("PrintStatus")?DBNull.Value:row["PrintStatus"];
                    result.Rows.Add(actual);
                }
            }
            return result;
        }

        private static DataTable ReceivedHuRows(DataTable source)
        {
            DataTable result=source==null?new DataTable():source.Clone();
            if(source==null || !source.Columns.Contains("ReceivedHuQr")) return result;
            var seen=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach(DataRow row in source.Rows)
            {
                string qr=row.IsNull("ReceivedHuQr")?string.Empty:Convert.ToString(row["ReceivedHuQr"]);
                if(qr.Length>0 && seen.Add(qr)) result.ImportRow(row);
            }
            return result;
        }

        private static DataTable StockRows(DataTable source)
        {
            DataTable result=source==null?new DataTable():source.Clone();
            if(source==null || !source.Columns.Contains("ReceiptNo")) return result;
            if(!result.Columns.Contains("StockPostingStatus"))
                result.Columns.Add("StockPostingStatus",typeof(string));
            foreach(DataRow row in source.Rows)
            {
                if(row.IsNull("ReceiptNo") || string.IsNullOrWhiteSpace(Convert.ToString(row["ReceiptNo"]))) continue;
                result.ImportRow(row);
                DataRow copy=result.Rows[result.Rows.Count-1];
                long transactionId=copy.IsNull("InventoryTransactionId")?0:Convert.ToInt64(copy["InventoryTransactionId"]);
                copy["StockPostingStatus"]=transactionId>0?"ĐÃ GHI SỔ":"CHƯA GHI SỔ - CẦN ĐỐI SOÁT";
            }
            return result;
        }

        private static DataTable PostedStockRows(DataTable source)
        {
            DataTable result=source==null?new DataTable():source.Clone();
            if(source==null || !source.Columns.Contains("InventoryTransactionId")) return result;
            foreach(DataRow row in source.Rows)
                if(!row.IsNull("InventoryTransactionId") && Convert.ToInt64(row["InventoryTransactionId"])>0)
                    result.ImportRow(row);
            return result;
        }

        private static DataTable PendingStockRows(DataTable source)
        {
            DataTable result=source==null?new DataTable():source.Clone();
            if(source==null || !source.Columns.Contains("ReceiptNo")) return result;
            foreach(DataRow row in source.Rows)
                if(!row.IsNull("ReceiptNo") && !string.IsNullOrWhiteSpace(Convert.ToString(row["ReceiptNo"]))
                   && (row.IsNull("InventoryTransactionId") || Convert.ToInt64(row["InventoryTransactionId"])<=0))
                    result.ImportRow(row);
            return result;
        }

        private static DataTable UniqueLotRows(DataTable source)
        {
            if(source==null) return new DataTable();
            DataTable result=source.Clone();
            if(!source.Columns.Contains("ComponentLotId")) return result;
            foreach(DataRow row in source.Rows.Cast<DataRow>()
                .GroupBy(r=>Convert.ToInt64(r["ComponentLotId"]))
                .Select(g=>g.First()))
                result.ImportRow(row);
            return result;
        }

        private static int CountPlannedHu(DataTable table)
        {
            if(table==null || !table.Columns.Contains("PlannedHuQr")) return 0;
            return table.Rows.Cast<DataRow>()
                .Where(r=>!r.IsNull("PlannedHuQr") && Convert.ToString(r["PlannedHuQr"]).Length>0)
                .Select(r=>Convert.ToString(r["PlannedHuQr"]))
                .Distinct(StringComparer.OrdinalIgnoreCase).Count();
        }

        private static int CountHu(DataTable table)
        {
            if(table==null || !table.Columns.Contains("ContainerCode")) return 0;
            int n=0; foreach(DataRow row in table.Rows) if(!row.IsNull("ContainerCode") && Convert.ToString(row["ContainerCode"]).Length>0) n++;
            return n;
        }

        private static void Format(GridView view,string[] columns)
        {
            view.Columns.Clear();
            foreach(string spec in columns)
            {
                string[] p=spec.Split('|'); if(view.Columns.ColumnByFieldName(p[0])==null && view.GridControl.DataSource is DataTable dt && dt.Columns.Contains(p[0]))
                { var c=view.Columns.AddVisible(p[0],p[1]); c.Width=Convert.ToInt32(p[2]); }
            }
        }

        private void OpenReceipt()
        {
            if(_status!=ComponentPoStatus.Released && _status!=ComponentPoStatus.PartiallyReceived)
                throw new InvalidOperationException("PO phải được phát hành và còn số lượng cần nhận.");
            FormKiemKeHangVeScan.OpenForPurchaseOrder(this, _id, _site, _poNo, _orderDate, _createdBy);
            Reload();
        }

        private string SelectedQr(GridView view, string fieldName = "ReceivedHuQr")
        {
            int row=view.FocusedRowHandle;
            if(row<0) throw new InvalidOperationException("Chọn một thùng trong danh sách trước.");
            object value=view.GetRowCellValue(row,fieldName);
            string qr=value==null||value==DBNull.Value?string.Empty:Convert.ToString(value).Trim();
            if(qr.Length==0) throw new InvalidOperationException("Dòng đang chọn chưa có QR HU hợp lệ.");
            return qr;
        }

        private void PrintSelectedHu(GridView view)
        {
            int row=view.FocusedRowHandle;
            if(row<0) throw new InvalidOperationException("Chọn một HU trong danh sách trước.");
            string qr=Convert.ToString(view.GetRowCellValue(row,"PlannedHuQr"));
            if(string.IsNullOrWhiteSpace(qr))
                qr=Convert.ToString(view.GetRowCellValue(row,"ReceivedHuQr"));
            if(string.IsNullOrWhiteSpace(qr))
                throw new InvalidOperationException("Dòng đang chọn chưa có QR HU đã cấp hoặc QR HU nhận thực tế.");
            using(var form=new FormComponentHuLabelReprint(new[]{_site},qr.Trim())) form.ShowDialog(this);
            Reload();
        }

        private void PrintSelectedSupplierHu()
        {
            int row=_packView.FocusedRowHandle;
            if(row<0) throw new InvalidOperationException("Chọn một thùng HU dự kiến trong tab Tem đã phát hành.");
            object value=_packView.GetRowCellValue(row,"ComponentLotId");
            if(value==null || value==DBNull.Value) throw new InvalidOperationException("Không xác định được ComponentLotId của HU.");
            string result=ComponentPoLabelFlow.PrintSupplierSet(this,_id,_poNo,Convert.ToInt64(value));
            if(!string.IsNullOrWhiteSpace(result))
                XtraMessageBox.Show(this,result,"In tem HU gửi nhà cung cấp",MessageBoxButtons.OK,MessageBoxIcon.Information);
            Reload();
        }

        /// <summary>Ghép nhiều HU bằng cùng chứng từ lifecycle SPLIT/MERGE; không dùng tem ghép LOT thủ công.</summary>
        private void MergeSelectedHu(GridView view)
        {
            int[] selected = view.GetSelectedRows().Where(h => h >= 0).ToArray();
            if (selected.Length < 2 || selected.Length > 20)
                throw new InvalidOperationException("Chọn từ 2 đến 20 HU cần ghép.");

            AuthorizationGuard.DemandActionAndScope("HU.COMPONENT.MERGE","CREATE","SITE",_site,_site);

            var qrs = new List<string>();
            var held = new List<string>();
            string partNo = null;
            var descriptions = new List<string>();
            foreach (int handle in selected)
            {
                string qr = Convert.ToString(view.GetRowCellValue(handle,"ReceivedHuQr")).Trim();
                string part = Convert.ToString(view.GetRowCellValue(handle,"PartNo")).Trim();
                string container = Convert.ToString(view.GetRowCellValue(handle,"ContainerCode")).Trim();
                string heldBy = Convert.ToString(view.GetRowCellValue(handle,"HeldBy")).Trim();
                if (qr.Length == 0) throw new InvalidOperationException("Một dòng được chọn không có QR HU hiện hành.");
                if (part.Length == 0) throw new InvalidOperationException("Không xác định được mã hàng của HU " + qr + ".");
                if (partNo == null) partNo = part;
                else if (!string.Equals(partNo,part,StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Chỉ được ghép các HU cùng mã hàng.");
                if (heldBy.Length > 0) held.Add(container + " (" + heldBy + ")");
                qrs.Add(qr);
                descriptions.Add(container + " | " + qr);
            }
            if (qrs.Distinct(StringComparer.OrdinalIgnoreCase).Count() != qrs.Count)
                throw new InvalidOperationException("Danh sách đang chọn có QR trùng.");
            if (held.Count > 0)
                throw new InvalidOperationException("Không thể ghép HU đang bị giữ: " + string.Join(", ",held) + ".");

            // Kiểm tra nghiệp vụ tại service trước khi hiện hộp xác nhận hoặc tạo Draft:
            // cùng LOT chỉ được ghép các HU lẻ (mỗi HU phải nhỏ hơn PackQty).
            HandlingUnitOperationService.ValidateComponentMergeSelection(_site,qrs);

            string summary = string.Join(Environment.NewLine,descriptions);
            if (XtraMessageBox.Show(this,
                "Ghép " + qrs.Count + " HU cùng mã hàng " + partNo + " thành một HU mới?\r\n\r\n" + summary +
                "\r\n\r\nNếu khác LOT, hệ thống sẽ kiểm tra MULTILOT_HU_MODE và chính sách reader. Các HU nguồn chỉ RETIRED sau khi tem mới in thành công. Tồn kho không thay đổi.",
                "Xác nhận ghép HU",MessageBoxButtons.YesNo,MessageBoxIcon.Question) != DialogResult.Yes)
                return;

            string reason = Convert.ToString(XtraInputBox.Show("Lý do ghép HU (bắt buộc):","Ghép HU PO " + _poNo,"Ghép HU linh kiện theo yêu cầu kho"));
            if (string.IsNullOrWhiteSpace(reason)) return;

            var service = new ComponentDemandService(new ComponentDemandRepository());
            string template = PCTP.Shared.Labels.FvnLabelCatalog.CartonCode;
            HandlingUnitOperationDraft draft = HandlingUnitOperationService.DraftMerge(
                _site,qrs,reason.Trim(),"POHU-MERGE-" + Guid.NewGuid().ToString("N"),
                template,PCTP.Shared.Labels.LabelLayoutStore.GetVersion(template));

            if (!ComponentTemLabelPrinter.PrintAndPostDraft(this,service,_site,draft,"Tem HU ghép linh kiện",
                    "Tem ghép chưa in thành công; hủy chứng từ, giữ nguyên các HU nguồn."))
            {
                _summary.Text = "Chưa ghép HU: chứng từ đã hủy, các HU nguồn vẫn giữ nguyên.";
                return;
            }

            Reload();
            _summary.Text = "Đã ghép " + qrs.Count + " HU thành HU mới " + draft.Outputs[0].QrPayload +
                ". Các HU nguồn đã RETIRED; tồn kho không thay đổi.";
        }

        private void SplitSelectedHu(GridView view)
        {
            string qr=SelectedQr(view);
            var service=new ComponentDemandService(new ComponentDemandRepository());
            using(var form=new FormTachTemLinhKien(service,_site,qr))
            {
                form.ShowDialog(this);
            }
            Reload();
            _summary.Text="Đã mở chức năng tách tem. QR thùng được chọn: "+qr+". Nếu màn hình tách yêu cầu quét, hãy quét đúng QR này.";
        }
    }
}
