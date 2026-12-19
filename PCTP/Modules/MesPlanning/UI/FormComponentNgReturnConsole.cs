using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Modules.MesPlanning;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Console NG linh kiện gắn với phiếu xử lý bất thường chung.
    /// Tồn kho chỉ ghi qua MES canonical; không dùng SlotLot/StockTP.
    /// </summary>
    public sealed class FormComponentNgReturnConsole : XtraForm
    {
        private readonly IComponentNgReturnService _service;
        private readonly TextEdit _siteCode = new TextEdit();
        private readonly long? _planLineId;
        private readonly long? _orderId;
        private readonly long? _lotId;
        private readonly ComboBoxEdit _openTickets = new ComboBoxEdit();
        private readonly System.Collections.Generic.List<string> _openTicketNos = new System.Collections.Generic.List<string>();
        private bool _loadingTickets;
        private readonly TextEdit _ticket = new TextEdit();
        private readonly TextEdit _reason = new TextEdit();
        private readonly TextEdit _qr = new TextEdit();
        private readonly TextEdit _qty = new TextEdit();
        private readonly TextEdit _fromSlot = new TextEdit();
        private readonly TextEdit _quarantineSlot = new TextEdit();
        private readonly TextEdit _consumeEvent = new TextEdit();
        private readonly TextEdit _disposeSlot = new TextEdit();
        private readonly TextEdit _replacementId = new TextEdit();
        private readonly TextEdit _issueQr = new TextEdit();
        private readonly TextEdit _issueFrom = new TextEdit();
        private readonly TextEdit _issueTo = new TextEdit();
        private readonly TextEdit _issueQty = new TextEdit();
        private readonly TextEdit _scrapQty = new TextEdit();
        private readonly MemoEdit _note = new MemoEdit();
        private readonly ComboBoxEdit _disposition = new ComboBoxEdit();
        private readonly GridControl _grid = new GridControl();
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());
        private readonly LabelControl _status = new LabelControl();
        private long _ngReturnId;
        private long _componentRequestId;
        private string _requestStatus;
        private bool _changed;

        public FormComponentNgReturnConsole(string siteCode, long? productionPlanLineId, string defectTicketNo = null,
            long? productionOrderId = null, long? productionLotId = null)
        {
            _planLineId = productionPlanLineId.HasValue && productionPlanLineId.Value > 0 ? productionPlanLineId : null;
            _orderId = productionOrderId.HasValue && productionOrderId.Value > 0 ? productionOrderId : null;
            _lotId = productionLotId.HasValue && productionLotId.Value > 0 ? productionLotId : null;
            _service = new ComponentNgReturnService();
            Text = "MES - Xử lý linh kiện NG / cách ly PART / giao bù";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1320, 820);
            MinimumSize = new Size(1100, 700);
            BuildUi();
            _siteCode.Text = siteCode ?? string.Empty;
            _ticket.Text = defectTicketNo ?? string.Empty;
            if (!string.IsNullOrWhiteSpace(defectTicketNo) && !string.IsNullOrWhiteSpace(siteCode)) LoadTicket();
            else LoadContextTickets();
        }

        /// <summary>Liệt kê phiếu NG đang mở của dòng kế hoạch / lệnh đang chọn để người dùng chọn thay vì nhập tay mã phiếu.</summary>
        private void LoadContextTickets()
        {
            _openTicketNos.Clear();
            _openTickets.Properties.Items.Clear();
            if ((!_planLineId.HasValue && !_orderId.HasValue) || string.IsNullOrWhiteSpace(_siteCode.Text)) return;
            try
            {
                _loadingTickets = true;
                DataTable t = _service.ListByContext(CurrentSite(), _planLineId, _orderId, true);
                foreach (DataRow r in t.Rows)
                {
                    _openTicketNos.Add(Convert.ToString(r["DefectTicketNo"]));
                    _openTickets.Properties.Items.Add(Convert.ToString(r["DefectTicketNo"]) + " | " + Convert.ToString(r["NgReturnNo"]) +
                        " | " + Convert.ToString(r["NgStatus"]) + " | còn " + Convert.ToString(r["PendingLineCount"]) + " dòng chờ xử lý" +
                        (r["ReplacementStatus"] == DBNull.Value ? string.Empty : " | giao bù " + Convert.ToString(r["ReplacementStatus"])));
                }
                _status.Text = t.Rows.Count == 0
                    ? "Lệnh này chưa có phiếu NG linh kiện đang mở. Nhập mã phiếu xử lý bất thường rồi bấm MỞ / TẢI PHIẾU để tạo hồ sơ NG gắn với lệnh/LOT."
                    : "Lệnh này có " + t.Rows.Count + " phiếu NG linh kiện đang mở; chọn ở ô \"Phiếu NG đang mở\".";
            }
            catch (Exception ex) { _status.Text = "Không tải được danh sách phiếu NG theo lệnh: " + ex.GetBaseException().Message; }
            finally { _loadingTickets = false; }
        }

        /// <summary>Mở màn hình nhập giao bù từ NCC (đăng ký lô nhập vào đợt và phân bổ vào dòng hàng lỗi).</summary>
        private void OpenSupplierReplacement()
        {
            using (var form = new FormComponentSupplierReplacement(CurrentSite()))
                form.ShowDialog(this);
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(10), ColumnCount = 1, RowCount = 4 };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 82));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 220));
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 34));

            var header = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 6, RowCount = 2 };
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 135));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 40));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 95));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 60));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 130));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 110));
            header.Controls.Add(new LabelControl { Text = "Mã phiếu xử lý lỗi", Dock = DockStyle.Fill }, 0, 0);
            _ticket.Dock = DockStyle.Fill; _ticket.Properties.NullValuePrompt = "Nhập số phiếu bất thường"; header.Controls.Add(_ticket, 1, 0);
            header.Controls.Add(new LabelControl { Text = "Lý do NG", Dock = DockStyle.Fill }, 2, 0);
            _reason.Dock = DockStyle.Fill; _reason.Properties.NullValuePrompt = "Mô tả nguyên nhân / hiện tượng"; header.Controls.Add(_reason, 3, 0);
            var open = new SimpleButton { Text = "MỞ / TẢI PHIẾU", Dock = DockStyle.Fill };
            open.Click += (s, e) => Safe(OpenOrLoadTicket); header.Controls.Add(open, 4, 0);
            _siteCode.Dock = DockStyle.Fill;
            _siteCode.Properties.NullValuePrompt = "SiteCode (SWARM / VN2W / VN4W)";
            header.Controls.Add(_siteCode, 5, 0);
            var info = new LabelControl
            {
                Text = "NG còn ở WIP → quarantine tại PART | NG đã tiêu hao → SCRAP có genealogy, không hoàn tồn | Giao bù = ComponentRequest REPLACEMENT riêng",
                Dock = DockStyle.Fill
            };
            info.Appearance.ForeColor = Color.DarkSlateBlue;
            header.Controls.Add(info, 0, 1); header.SetColumnSpan(info, 4);
            _openTickets.Dock = DockStyle.Fill;
            _openTickets.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _openTickets.Properties.NullValuePrompt = "Phiếu NG đang mở của lệnh";
            _openTickets.SelectedIndexChanged += (s, e) =>
            {
                if (_loadingTickets) return;
                int i = _openTickets.SelectedIndex;
                if (i < 0 || i >= _openTicketNos.Count) return;
                _ticket.Text = _openTicketNos[i];
                Safe(LoadTicket);
            };
            header.Controls.Add(_openTickets, 4, 1); header.SetColumnSpan(_openTickets, 2);

            _grid.Dock = DockStyle.Fill; _grid.MainView = _view; _grid.ViewCollection.Add(_view);
            _view.GridControl = _grid; _view.OptionsBehavior.Editable = false; _view.OptionsView.ShowGroupPanel = false;
            _view.OptionsView.ShowAutoFilterRow = true; _view.OptionsView.ColumnAutoWidth = false;
            _view.FocusedRowChanged += (s, e) => UpdateSelectedLine();

            var actions = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 2 };
            actions.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            actions.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 50));
            actions.RowStyles.Add(new RowStyle(SizeType.Percent, 50));
            actions.RowStyles.Add(new RowStyle(SizeType.Percent, 50));

            var receive = new GroupControl { Text = "1. NG CHƯA TIÊU HAO - WIP → PART QUARANTINE", Dock = DockStyle.Fill };
            var r = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 2, Padding = new Padding(6) };
            for (int i=0;i<4;i++) r.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,25));
            AddField(r,0,0,"QR thùng FVN v3",_qr); AddField(r,1,0,"Số lượng NG",_qty);
            AddField(r,2,0,"Slot WIP nguồn",_fromSlot); AddField(r,3,0,"Slot PART cách ly",_quarantineSlot);
            var receiveBtn = new SimpleButton { Text = "TIẾP NHẬN & CÁCH LY", Dock = DockStyle.Fill };
            receiveBtn.Click += (s,e) => Safe(ReceiveWip);
            r.Controls.Add(receiveBtn,0,1); r.SetColumnSpan(receiveBtn,4); receive.Controls.Add(r);

            var consumed = new GroupControl { Text = "2. NG PHÁT HIỆN SAU TIÊU HAO - SCRAP GENEALOGY", Dock = DockStyle.Fill };
            var c = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 3, RowCount = 2, Padding = new Padding(6) };
            c.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,40)); c.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,30)); c.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,30));
            AddField(c,0,0,"ConsumeEventId",_consumeEvent); AddField(c,1,0,"Số lượng NG",_scrapQty);
            var scrap = new SimpleButton { Text = "GHI SCRAP TRUY VẾT", Dock = DockStyle.Fill };
            scrap.Click += (s,e) => Safe(ScrapConsumed); c.Controls.Add(scrap,2,0);
            var replacement = new SimpleButton { Text = "TẠO REQUEST GIAO BÙ RIÊNG", Dock = DockStyle.Fill };
            replacement.Click += (s,e) => Safe(CreateReplacement); c.Controls.Add(replacement,0,1); c.SetColumnSpan(replacement,3);
            consumed.Controls.Add(c);

            var dispose = new GroupControl { Text = "3. QUYẾT ĐỊNH QC / KHO CHO DÒNG ĐANG CHỌN", Dock = DockStyle.Fill };
            var d = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 4, RowCount = 2, Padding = new Padding(6) };
            for (int i=0;i<4;i++) d.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,25));
            _disposition.Properties.Items.AddRange(new object[] { "RETURN_SUPPLIER", "SCRAP", "RELEASE" }); _disposition.SelectedIndex = 0;
            AddField(d,0,0,"Disposition",_disposition); AddField(d,1,0,"Slot PART nhận lại (RELEASE)",_disposeSlot);
            var disposeBtn = new SimpleButton { Text = "XÁC NHẬN XỬ LÝ DÒNG NG", Dock = DockStyle.Fill };
            disposeBtn.Click += (s,e) => Safe(DisposeSelected); d.Controls.Add(disposeBtn,2,0); d.SetColumnSpan(disposeBtn,2);
            var noteLabel = new LabelControl { Text = "Ghi chú / lý do", Dock = DockStyle.Fill }; d.Controls.Add(noteLabel,0,1);
            _note.Dock = DockStyle.Fill; d.Controls.Add(_note,1,1); d.SetColumnSpan(_note,3); dispose.Controls.Add(d);

            var issue = new GroupControl { Text = "4. KHO PART GIAO BÙ - QR thùng, PART → WIP", Dock = DockStyle.Fill };
            var iPanel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 5, RowCount = 2, Padding = new Padding(6) };
            for (int i=0;i<5;i++) iPanel.ColumnStyles.Add(new ColumnStyle(SizeType.Percent,20));
            AddField(iPanel,0,0,"ComponentRequestId",_replacementId); AddField(iPanel,1,0,"QR thùng FVN v3",_issueQr);
            AddField(iPanel,2,0,"Slot PART",_issueFrom); AddField(iPanel,3,0,"Slot WIP",_issueTo); AddField(iPanel,4,0,"Số lượng",_issueQty);
            var issueBtn = new SimpleButton { Text = "KHO XUẤT GIAO BÙ", Dock = DockStyle.Fill };
            issueBtn.Click += (s,e) => Safe(IssueReplacement); iPanel.Controls.Add(issueBtn,0,1); iPanel.SetColumnSpan(issueBtn,2);
            var closeBtn = new SimpleButton { Text = "ĐÓNG REQUEST (SX ĐÃ DÙNG)", Dock = DockStyle.Fill };
            closeBtn.Click += (s,e) => Safe(CloseReplacement); iPanel.Controls.Add(closeBtn,2,1); iPanel.SetColumnSpan(closeBtn,3);
            issue.Controls.Add(iPanel);

            var bottom = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2 };
            bottom.RowStyles.Add(new RowStyle(SizeType.Absolute,20)); bottom.RowStyles.Add(new RowStyle(SizeType.Absolute,14));
            _status.Dock = DockStyle.Fill; _status.Text = "Chưa mở phiếu.";
            bottom.Controls.Add(_status,0,0);
            var close = new SimpleButton { Text = "ĐÓNG", Dock = DockStyle.Right, Width = 100 };
            close.Click += (s,e) => { DialogResult = _changed ? DialogResult.OK : DialogResult.Cancel; Close(); }; bottom.Controls.Add(close,0,1);
            var supplierBtn = new SimpleButton { Text = "GIAO BÙ NCC", Dock = DockStyle.Left, Width = 130 };
            supplierBtn.Click += (s,e) => Safe(OpenSupplierReplacement); bottom.Controls.Add(supplierBtn,0,1);

            actions.Controls.Add(receive,0,0); actions.Controls.Add(consumed,1,0);
            actions.Controls.Add(dispose,0,1); actions.Controls.Add(issue,1,1);
            root.Controls.Add(header,0,0); root.Controls.Add(_grid,0,1); root.Controls.Add(actions,0,2); root.Controls.Add(bottom,0,3);
            Controls.Add(root);
        }

        private static void AddField(TableLayoutPanel host, int col, int row, string caption, Control editor)
        {
            var panel = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 1, RowCount = 2, Padding = new Padding(2) };
            panel.RowStyles.Add(new RowStyle(SizeType.Absolute,18)); panel.RowStyles.Add(new RowStyle(SizeType.Percent,100));
            panel.Controls.Add(new LabelControl { Text = caption, Dock = DockStyle.Fill },0,0);
            editor.Dock = DockStyle.Fill; panel.Controls.Add(editor,0,1);
            host.Controls.Add(panel,col,row);
        }

        private void OpenOrLoadTicket()
        {
            string ticket = Required(_ticket.Text,"Mã phiếu xử lý bất thường");
            string site = CurrentSite();
            DataSet ds = _service.Get(site,ticket);
            if (ds.Tables.Count == 0 || ds.Tables[0].Rows.Count == 0)
            {
                var created = _service.Open(site,ticket,_planLineId,_orderId,_lotId,_reason.Text);
                _ngReturnId = Convert.ToInt64(created.Rows[0]["NgReturnId"]);
                _changed = true;
                LoadContextTickets();
            }
            LoadTicket();
        }

        private void LoadTicket()
        {
            DataSet ds = _service.Get(CurrentSite(),Required(_ticket.Text,"Mã phiếu xử lý bất thường"));
            if (ds.Tables.Count == 0 || ds.Tables[0].Rows.Count == 0)
            {
                _ngReturnId = 0; _componentRequestId = 0; _grid.DataSource = null;
                _status.Text = "Phiếu chưa có hồ sơ NG linh kiện.";
                return;
            }
            DataRow h = ds.Tables[0].Rows[0];
            _ngReturnId = Convert.ToInt64(h["NgReturnId"]);
            _componentRequestId = h["ComponentRequestId"] == DBNull.Value ? 0 : Convert.ToInt64(h["ComponentRequestId"]);
            _requestStatus = h["ReplacementStatus"] == DBNull.Value ? null : Convert.ToString(h["ReplacementStatus"]);
            _replacementId.Text = _componentRequestId > 0 ? _componentRequestId.ToString() : string.Empty;
            _grid.DataSource = ds.Tables.Count > 1 ? ds.Tables[1] : null;
            _view.BestFitColumns();
            _status.Text = "Phiếu NG " + Convert.ToString(h["NgReturnNo"]) + " | " + Convert.ToString(h["NgStatus"]) +
                " | Giao bù: " + (_requestStatus ?? "chưa tạo");
        }

        private void UpdateSelectedLine()
        {
            DataRow row = _view.GetFocusedDataRow();
            if (row != null && row.Table.Columns.Contains("NgReturnLineId"))
                _status.Text = "Đang chọn dòng NG #" + Convert.ToString(row["NgReturnLineId"]) + " | " +
                    Convert.ToString(row["PartNo"]) + " | " + Convert.ToString(row["Quantity"]);
        }

        private void ReceiveWip()
        {
            EnsureTicket();
            _service.ReceiveWip(CurrentSite(),_ngReturnId,Required(_qr.Text,"QR thùng"),Decimal(_qty.Text,"Số lượng"),
                Int(_fromSlot.Text,"Slot WIP"),Int(_quarantineSlot.Text,"Slot quarantine"),Guid.NewGuid().ToString("N"));
            _changed = true;
            LoadTicket();
        }

        private void ScrapConsumed()
        {
            EnsureTicket();
            _service.ScrapConsumed(CurrentSite(),_ngReturnId,Long(_consumeEvent.Text,"ConsumeEventId"),
                Decimal(_scrapQty.Text,"Số lượng NG"),Required(_note.Text,"Lý do scrap"));
            _changed = true;
            LoadTicket();
        }

        private void DisposeSelected()
        {
            EnsureTicket();
            DataRow row = _view.GetFocusedDataRow();
            if (row == null) throw new InvalidOperationException("Chọn dòng NG trong danh sách.");
            int? slot = string.Equals(Convert.ToString(_disposition.EditValue),"RELEASE",StringComparison.Ordinal)
                ? (int?)Int(_disposeSlot.Text,"Slot PART nhận lại") : null;
            _service.Dispose(CurrentSite(),Convert.ToInt64(row["NgReturnLineId"]),Convert.ToString(_disposition.EditValue),
                slot,Required(_note.Text,"Lý do xử lý"),Guid.NewGuid().ToString("N"));
            _changed = true;
            LoadTicket();
        }

        private void CreateReplacement()
        {
            EnsureTicket();
            DataTable result = _service.CreateReplacement(CurrentSite(),_ngReturnId,null,_note.Text);
            if (result.Rows.Count > 0)
            {
                _componentRequestId = Convert.ToInt64(result.Rows[0]["ComponentRequestId"]);
                _replacementId.Text = _componentRequestId.ToString();
            }
            _changed = true;
            LoadTicket();
        }

        private void IssueReplacement()
        {
            long requestId = Long(_replacementId.Text,"ComponentRequestId");
            _service.IssueReplacement(CurrentSite(),requestId,Required(_issueQr.Text,"QR thùng"),
                Int(_issueFrom.Text,"Slot PART"),Int(_issueTo.Text,"Slot WIP"),
                Decimal(_issueQty.Text,"Số lượng"),Guid.NewGuid().ToString("N"));
            _changed = true;
            LoadTicket();
        }

        private void CloseReplacement()
        {
            long requestId = Long(_replacementId.Text,"ComponentRequestId");
            _service.CloseReplacement(CurrentSite(),requestId);
            _changed = true;
            LoadTicket();
        }

        private string CurrentSite()
        {
            return Required(_siteCode.Text, "SiteCode");
        }

        private void EnsureTicket()
        {
            if (_ngReturnId <= 0) throw new InvalidOperationException("Mở hoặc tải phiếu xử lý bất thường trước.");
        }

        private void Safe(Action action)
        {
            try { Cursor = Cursors.WaitCursor; action(); }
            catch (Exception ex) { XtraMessageBox.Show(this,ex.GetBaseException().Message,Text,MessageBoxButtons.OK,MessageBoxIcon.Warning); }
            finally { Cursor = Cursors.Default; }
        }

        private static string Required(string s,string name)
        {
            if (string.IsNullOrWhiteSpace(s)) throw new InvalidOperationException(name + " là bắt buộc.");
            return s.Trim();
        }
        private static int Int(string s,string name) { int v; if(!int.TryParse(s,out v)||v<=0) throw new InvalidOperationException(name+" phải là số nguyên dương."); return v; }
        private static long Long(string s,string name) { long v; if(!long.TryParse(s,out v)||v<=0) throw new InvalidOperationException(name+" phải là số nguyên dương."); return v; }
        private static decimal Decimal(string s,string name) { decimal v; if(!decimal.TryParse(s,System.Globalization.NumberStyles.Number,System.Globalization.CultureInfo.CurrentCulture,out v)||v<=0) throw new InvalidOperationException(name+" phải lớn hơn 0."); return v; }
    }
}
