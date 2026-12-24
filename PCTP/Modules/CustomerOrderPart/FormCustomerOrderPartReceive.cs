using System;
using System.Data;
using System.Drawing;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Modules.NhapKho.ComponentReceiving;
using PCTP.Shared.Common;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.CustomerOrderPart
{
    /// <summary>
    /// Màn nhận hàng của kho FG cho hàng PART xuất theo đơn khách (migration 268/269).
    /// Hàng vừa xuất đang "đang chuyển" (BLOCKED tại slot FG), chưa giao được. Kho FG kiểm hàng thực tế rồi:
    ///   - XÁC NHẬN NHẬN số lượng đếm được (nhận từng phần, nhiều lần): hàng thành tồn khả dụng, giao được;
    ///   - hoặc TRẢ VỀ PART phần thiếu / hỏng / sai mã: hàng về slot PART cũ, request được mở lại để xuất bù.
    /// Mỗi lần bấm giữ MỘT IdempotencyKey cho tới khi thành công: bấm lại sau lỗi mạng không nhận / trả đôi.
    /// </summary>
    public sealed class FormCustomerOrderPartReceive : XtraForm
    {
        private readonly CustomerOrderPartService _svc = new CustomerOrderPartService();
        private readonly string _site = AppSettingsSiteContext.Default.SiteCode;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view;
        private readonly TextEdit _scan = new TextEdit { Width = 320 };
        private readonly TextEdit _filter = new TextEdit { Width = 160 };
        private readonly LabelControl _info = new LabelControl { Dock = DockStyle.Top, Height = 46, AutoSizeMode = LabelAutoSizeMode.None };
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 34, AutoSizeMode = LabelAutoSizeMode.None };
        private readonly SpinEdit _qty = new SpinEdit { Width = 120 };
        private readonly ComboBoxEdit _reason = new ComboBoxEdit { Width = 150 };
        private readonly TextEdit _note = new TextEdit { Width = 240 };
        private readonly SimpleButton _receive = new SimpleButton { Text = "XÁC NHẬN NHẬN", Width = 150, Height = 30 };
        private readonly SimpleButton _return = new SimpleButton { Text = "TRẢ VỀ PART", Width = 130, Height = 30 };
        private readonly LabelControl _blocked = new LabelControl { AutoSizeMode = LabelAutoSizeMode.None, Width = 420, Height = 30 };
        private string _attemptSignature;
        private string _attemptKey;

        public FormCustomerOrderPartReceive()
        {
            _svc.DemandView(CustomerOrderPartService.ReceiveFn, _site);
            _view = FvnGridLocalizer.Attach(new GridView(_grid));
            Text = "Nhận hàng PART → FG theo đơn khách (kho FG)";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1280, 700);
            BuildUi();
            Shown += (s, e) => { Reload(); _scan.Focus(); };
        }

        private void BuildUi()
        {
            _grid.MainView = _view; _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false; _view.OptionsView.ShowAutoFilterRow = true; _view.OptionsView.ColumnAutoWidth = false;
            _view.FocusedRowChanged += (s, e) => OnRowChanged();
            _view.RowStyle += (s, e) =>
            {
                if (e.RowHandle < 0) return;
                if (Convert.ToString(_view.GetRowCellValue(e.RowHandle, "ReceiveStatus")) == "PARTIAL")
                    e.Appearance.BackColor = Color.FromArgb(255, 240, 205);
            };

            _reason.Properties.Items.AddRange(new object[] { "SHORT - Thiếu hàng", "DAMAGED - Hư hỏng", "WRONG_ITEM - Sai mã / LOT", "OTHER - Khác (ghi chú)" });
            _reason.SelectedIndex = 0;
            // Số lượng CORQ là số nguyên: migration 270 chiếu slot vào FVN_SlotLot.Quantity (int), THROW 63012 nếu có phần lẻ.
            // RepositoryItemSpinEdit không có DecimalPlaces; cấu hình qua numeric mask.
            _qty.Properties.IsFloatValue = false;
            _qty.Properties.Increment = 1;
            _qty.Properties.Mask.MaskType = DevExpress.XtraEditors.Mask.MaskType.Numeric;
            _qty.Properties.Mask.EditMask = "n0";
            _qty.Properties.Mask.UseMaskAsDisplayFormat = true;
            _qty.Properties.MinValue = 0; _qty.Properties.MaxValue = 1000000000;
            _qty.EditValueChanged += (s, e) => UpdateButtons();
            _scan.Properties.NullValuePrompt = "Quét tem LOT để tìm dòng cần nhận";
            _scan.Properties.NullValuePromptShowForEmptyValue = true;
            _scan.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; OnScan(); } };
            _filter.Properties.NullValuePrompt = "Lọc: số yêu cầu / khách / mã";
            _filter.Properties.NullValuePromptShowForEmptyValue = true;
            _filter.EditValueChanged += (s, e) => ApplyTextFilter();
            _note.Properties.NullValuePrompt = "Ghi chú (bắt buộc nếu lý do Khác)";
            _note.Properties.NullValuePromptShowForEmptyValue = true;
            _blocked.Appearance.ForeColor = Color.Firebrick;
            _blocked.Appearance.Options.UseForeColor = true;

            var reload = new SimpleButton { Text = "Tải lại", Width = 80, Height = 28 };
            reload.Click += (s, e) => Reload();
            var top = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42, Padding = new Padding(6) };
            top.Controls.Add(new LabelControl { Text = "Quét tem:", Margin = new Padding(3, 8, 3, 0) });
            top.Controls.Add(_scan);
            top.Controls.Add(_filter);
            top.Controls.Add(reload);

            var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 84, Padding = new Padding(6) };
            _receive.Appearance.BackColor = Color.FromArgb(24, 98, 200);
            _receive.Appearance.ForeColor = Color.White;
            _receive.Appearance.Options.UseBackColor = true; _receive.Appearance.Options.UseForeColor = true;
            _receive.Click += (s, e) => DoReceive();
            _return.Click += (s, e) => DoReturn();
            bar.Controls.Add(new LabelControl { Text = "Số lượng:", Margin = new Padding(3, 8, 3, 0) });
            bar.Controls.Add(_qty);
            bar.Controls.Add(_receive);
            bar.Controls.Add(new LabelControl { Text = "Lý do trả:", Margin = new Padding(18, 8, 3, 0) });
            bar.Controls.Add(_reason);
            bar.Controls.Add(_note);
            bar.Controls.Add(_return);
            bar.Controls.Add(_blocked);

            Controls.Add(_grid); Controls.Add(_info); Controls.Add(top); Controls.Add(bar); Controls.Add(_status);
        }

        private DataRow Current() { return _view.GetFocusedDataRow(); }

        private void Reload()
        {
            try
            {
                DataTable t = _svc.ListReceiveWorklist(_site);
                _grid.DataSource = t;
                Cap("RequestNo", "Số yêu cầu"); Cap("RequestStatus", "TT yêu cầu"); Cap("CustomerNo", "Khách"); Cap("OrderNo", "Số đơn");
                Cap("CustomerPartNo", "Mã KH"); Cap("StockPartNo", "Mã tồn"); Cap("LotNo", "LOT"); Cap("FgLocationNo", "Location FG");
                Cap("IssuedQty", "Đã xuất"); Cap("ReceivedQty", "Đã nhận"); Cap("ReturnedQty", "Đã trả"); Cap("OutstandingQty", "Còn chờ nhận");
                Cap("ReceiveStatus", "Trạng thái nhận"); Cap("IssuedBy", "Người xuất"); Cap("IssuedAtUtc", "Xuất lúc (UTC)");
                foreach (string hidden in new[] { "IssueLineId", "RequestId", "MaterialLotId", "FgSlotId", "PartSlotId" })
                    if (_view.Columns[hidden] != null) _view.Columns[hidden].Visible = false;
                _view.BestFitColumns();
                _status.Appearance.ForeColor = Color.Black;
                _status.Text = t.Rows.Count + " dòng chờ nhận. Hàng chưa nhận là tồn BLOCKED, chưa giao được.";
                ApplyTextFilter();
                OnRowChanged();
            }
            catch (Exception ex) { Fail("Không tải được danh sách: " + ex.GetBaseException().Message); }
        }

        private void Cap(string column, string caption) { if (_view.Columns[column] != null) _view.Columns[column].Caption = caption; }

        private void ApplyTextFilter()
        {
            string text = (_filter.Text ?? string.Empty).Trim().Replace("'", "''");
            _view.ActiveFilterString = text.Length == 0 ? string.Empty
                : "Contains([RequestNo], '" + text + "') Or Contains([CustomerNo], '" + text + "') Or Contains([StockPartNo], '" + text + "') Or Contains([CustomerPartNo], '" + text + "')";
        }

        /// <summary>Quét tem: lấy LotNo từ QR (hoặc chính chuỗi quét) và chọn dòng đang chờ nhận của LOT đó.</summary>
        private void OnScan()
        {
            string raw = (_scan.Text ?? string.Empty).Trim(); _scan.Text = string.Empty;
            if (raw.Length == 0) return;
            var lotNos = new System.Collections.Generic.List<string>();
            string referenceId, referenceCategory;
            bool isReference = PCTP.Shared.Labels.FvnLabelCodec.TryParseReference(raw, out referenceId, out referenceCategory);
            bool isFvnPayload = raw.StartsWith(PCTP.Shared.Labels.FvnLabelCodec.Prefix, StringComparison.Ordinal) ||
                                raw.StartsWith(PCTP.Shared.Labels.FvnLabelCodec.CompactComponentPrefix, StringComparison.Ordinal) || isReference;
            if (isFvnPayload)
            {
                if (isReference && !string.Equals(referenceCategory, PCTP.Shared.Labels.FvnLabelCodec.CategoryComponent, StringComparison.Ordinal))
                {
                    Fail("CORQ chỉ nhận tem HU linh kiện, không nhận tem WIP/FG.");
                    _scan.Focus();
                    return;
                }
                if (!isReference)
                {
                    PCTP.Shared.Labels.FvnLabelSnapshot snapshot;
                    string qrError;
                    if (!PCTP.Shared.Labels.FvnLabelCodec.TryDecode(raw, out snapshot, out qrError) ||
                        !string.Equals(snapshot.LabelCategory, PCTP.Shared.Labels.FvnLabelCodec.CategoryComponent, StringComparison.Ordinal))
                    {
                        Fail("CORQ chỉ nhận tem HU linh kiện FVN v3: " + (qrError ?? "sai loại tem."));
                        _scan.Focus();
                        return;
                    }
                }                DataTable resolved = _svc.ResolveHandlingUnitLotNos(_site, raw);
                foreach (DataRow row in resolved.Rows)
                {
                    string lot = Convert.ToString(row["LotNo"]).Trim();
                    if (lot.Length > 0 && !lotNos.Contains(lot, StringComparer.OrdinalIgnoreCase)) lotNos.Add(lot);
                }
                if (lotNos.Count == 0)
                {
                    Fail("Không tìm thấy HU/LabelId và các LOT trong Site hiện tại.");
                    _scan.Focus();
                    return;
                }
            }
            else
            {
                string lotNo; int tem; string error;
                lotNos.Add(ComponentLabelQr.TryParse(raw, false, out lotNo, out tem, out error) ? lotNo : raw);
            }
            _filter.Text = string.Empty;
            for (int h = 0; h < _view.DataRowCount; h++)
            {
                DataRow r = _view.GetDataRow(h);
                if (r == null || !lotNos.Contains(Convert.ToString(r["LotNo"]), StringComparer.OrdinalIgnoreCase)) continue;
                _view.FocusedRowHandle = h;
                _status.Appearance.ForeColor = Color.ForestGreen;
                _status.Text = "Đã resolve " + lotNos.Count + " LOT từ QR/HU. Đang chọn LOT " + r["LotNo"]
                    + "; kiểm số lượng thực tế rồi xác nhận nhận. Với HU nhiều LOT, chọn từng dòng cần nhận trong lưới.";
                _qty.Focus();
                return;
            }
            Fail("Không có dòng chờ nhận cho LOT " + string.Join(", ", lotNos) + " (đã nhận đủ, đã trả hoặc chưa xuất).");
            _scan.Focus();
        }
        private void OnRowChanged()
        {
            DataRow r = Current();
            if (r == null)
            {
                _info.Text = "Chọn một dòng chờ nhận trong danh sách (hoặc quét tem LOT).";
                _qty.EditValue = 0m;
            }
            else
            {
                decimal outstanding = Convert.ToDecimal(r["OutstandingQty"]);
                _info.Text = "Yêu cầu " + r["RequestNo"] + "  |  Khách " + r["CustomerNo"] + "  |  Đơn " + r["OrderNo"]
                    + "\r\nLOT " + r["LotNo"] + " (mã tồn " + r["StockPartNo"] + ")  |  Đã xuất " + Convert.ToDecimal(r["IssuedQty"]).ToString("N3")
                    + "  |  Đã nhận " + Convert.ToDecimal(r["ReceivedQty"]).ToString("N3") + "  |  Còn chờ nhận " + outstanding.ToString("N3");
                _qty.EditValue = outstanding;
            }
            UpdateButtons();
        }

        /// <summary>Nút tắt thì ghi lý do ngay cạnh nút, không để người dùng đoán.</summary>
        private void UpdateButtons()
        {
            string why = null;
            DataRow r = Current();
            decimal qty = Convert.ToDecimal(_qty.Value);
            if (r == null) why = "Chọn một dòng chờ nhận trước.";
            else if (qty <= 0m) why = "Nhập số lượng lớn hơn 0.";
            else if (qty != decimal.Truncate(qty)) why = "Số lượng phải là số nguyên (kho chỉ chiếu slot theo số nguyên).";
            else if (qty > Convert.ToDecimal(r["OutstandingQty"])) why = "Số lượng vượt phần còn chờ nhận (" + Convert.ToDecimal(r["OutstandingQty"]).ToString("N3") + ").";
            _receive.Enabled = why == null;
            _return.Enabled = why == null;
            _blocked.Text = why ?? string.Empty;
        }

        /// <summary>Cùng thao tác + cùng số lượng thì dùng lại khóa cũ: lỗi mạng rồi bấm lại không ghi đôi.</summary>
        private string KeyFor(string op, long issueLineId, decimal qty)
        {
            string signature = op + "|" + issueLineId + "|" + qty.ToString("0.######", System.Globalization.CultureInfo.InvariantCulture);
            if (signature != _attemptSignature)
            {
                _attemptSignature = signature;
                _attemptKey = "CORQ-" + op + ":" + issueLineId + ":" + Guid.NewGuid().ToString("N");
            }
            return _attemptKey;
        }

        private void DoReceive()
        {
            DataRow r = Current(); if (r == null) return;
            long line = Convert.ToInt64(r["IssueLineId"]); decimal qty = Convert.ToDecimal(_qty.Value);
            if (XtraMessageBox.Show(this, "Nhận " + qty.ToString("N3") + " của LOT " + r["LotNo"] + " vào kho FG (" + r["FgLocationNo"] + ")?\r\nHàng sẽ thành tồn khả dụng và giao được.",
                Text, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            try
            {
                DataTable res = _svc.Receive(_site, line, qty, KeyFor("RCV", line, qty), _note.Text);
                _attemptSignature = null;
                string state = res.Rows.Count > 0 ? Convert.ToString(res.Rows[0]["ReceiveStatus"]) : string.Empty;
                string left = res.Rows.Count > 0 ? Convert.ToDecimal(res.Rows[0]["OutstandingQty"]).ToString("N3") : "?";
                Reload();
                _status.Appearance.ForeColor = Color.ForestGreen;
                _status.Text = "✔ Đã nhận " + qty.ToString("N3") + ". Trạng thái " + state + ", còn chờ nhận " + left + ".";
            }
            catch (Exception ex) { Fail("✖ " + ex.GetBaseException().Message + " (bấm lại để thử tiếp, không nhận đôi)."); }
        }

        private void DoReturn()
        {
            DataRow r = Current(); if (r == null) return;
            long line = Convert.ToInt64(r["IssueLineId"]); decimal qty = Convert.ToDecimal(_qty.Value);
            string reason = Convert.ToString(_reason.SelectedItem ?? string.Empty).Split(' ')[0];
            if (reason == "OTHER" && string.IsNullOrWhiteSpace(_note.Text)) { Fail("✖ Lý do \"Khác\" phải kèm ghi chú."); _note.Focus(); return; }
            if (XtraMessageBox.Show(this, "Trả " + qty.ToString("N3") + " của LOT " + r["LotNo"] + " về kho PART (lý do " + reason + ")?\r\n"
                + "Hàng quay về slot PART đã xuất và request " + r["RequestNo"] + " được mở lại phần còn thiếu để xuất bù.",
                Text, MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
            try
            {
                DataTable res = _svc.Return(_site, line, qty, reason, KeyFor("RET", line, qty), _note.Text);
                _attemptSignature = null;
                string request = res.Rows.Count > 0 && res.Columns.Contains("RequestStatus") ? Convert.ToString(res.Rows[0]["RequestStatus"]) : string.Empty;
                Reload();
                _status.Appearance.ForeColor = Color.ForestGreen;
                _status.Text = "✔ Đã trả " + qty.ToString("N3") + " về PART. Request " + r["RequestNo"] + " chuyển " + request + ". Xuất bù ở màn quét xuất PART → FG.";
            }
            catch (Exception ex) { Fail("✖ " + ex.GetBaseException().Message + " (bấm lại để thử tiếp, không trả đôi)."); }
        }

        private void Fail(string message) { _status.Appearance.ForeColor = Color.Firebrick; _status.Text = message; }
    }
}
