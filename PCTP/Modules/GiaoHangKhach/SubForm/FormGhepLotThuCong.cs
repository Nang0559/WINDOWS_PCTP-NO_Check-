using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraReports.UI;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Shared.Common;
using PCTP.Shared.Labels;
using PCTP.Shared.Models;

namespace PCTP.Modules.GiaoHangKhach.SubForm
{
    /// <summary>
    /// Ghép LOT thủ công (dùng khi ghép tự động không đúng). Không cần đơn hàng: quét QR thùng FG từ tồn,
    /// SL mặc định theo quy cách hoặc nhập số lẻ; FIFO chỉ cảnh báo; ghi chứng từ ghép MES, tách thùng thật khi lấy một phần.
    /// </summary>
    public sealed class FormGhepLotThuCong : XtraForm
    {
        private const string ColQr = "Qr", ColPart = "Part", ColLot = "Lot", ColQty = "Qty", ColCount = "Count", ColTake = "Take", ColNote = "Note";
        private static readonly string[] ReprintReasons = { "DAMAGED", "FADED", "UNREADABLE", "LOST", "PRINT_ERROR", "OTHER" };
        private static readonly string[] Dispositions = { "REMOVED", "DESTROYED", "LOST", "NOT_PRESENT", "LEGACY_UNKNOWN" };

        private readonly TextBox _scan = new TextBox { Dock = DockStyle.Fill, Font = new Font("Tahoma", 12F, FontStyle.Bold) };
        private readonly DataGridView _grid = new DataGridView
        {
            Dock = DockStyle.Fill, AllowUserToAddRows = false, AllowUserToDeleteRows = false, RowHeadersVisible = false,
            AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.Fill, SelectionMode = DataGridViewSelectionMode.FullRowSelect,
            MultiSelect = false
        };
        private readonly CheckBox _usePack = new CheckBox { Text = "Theo quy cách đóng gói", Checked = true, AutoSize = true, Margin = new Padding(8, 10, 8, 0) };
        private readonly TextBox _target = new TextBox { Width = 90, Enabled = false, Font = new Font("Tahoma", 12F, FontStyle.Bold) };
        private readonly Label _summary = new Label { AutoSize = true, Margin = new Padding(16, 12, 0, 0), Font = new Font("Tahoma", 9F, FontStyle.Bold) };
        private readonly Label _message = new Label { Dock = DockStyle.Bottom, Height = 52, Padding = new Padding(8, 4, 8, 0) };

        private DataRow _plan;
        /// <summary>Giữ nguyên qua các lần thử lại của cùng một phiếu để không ghi trùng.</summary>
        private string _commitKey = Guid.NewGuid().ToString("N");

        private static string Site { get { return AppSettingsSiteContext.Default.SiteCode; } }

        public FormGhepLotThuCong()
        {
            Text = "GHÉP LOT THỦ CÔNG — tồn kho thành phẩm";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 620);
            Font = new Font("Tahoma", 9F);

            AddColumn(ColQr, "QR THÙNG", true, false);
            AddColumn(ColPart, "MÃ HÀNG", true, true);
            AddColumn(ColLot, "LOT NO", true, true);
            AddColumn(ColQty, "SL HỆ THỐNG", true, true);
            AddColumn(ColCount, "SL THỰC ĐẾM (nếu khác)", false, true);
            AddColumn(ColTake, "SL LẤY", true, true);
            AddColumn(ColNote, "GHI CHÚ", true, true);
            _grid.CellEndEdit += (s, e) => Decorate();

            var scanRow = new TableLayoutPanel { Dock = DockStyle.Top, Height = 44, ColumnCount = 2, Padding = new Padding(8, 6, 8, 0) };
            scanRow.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 140));
            scanRow.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
            scanRow.Controls.Add(new Label { Text = "QUÉT TEM THÙNG", Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft }, 0, 0);
            scanRow.Controls.Add(_scan, 1, 0);
            _scan.KeyDown += ScanKeyDown;

            var qtyRow = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 42 };
            qtyRow.Controls.Add(_usePack);
            qtyRow.Controls.Add(new Label { Text = "SL ghép", AutoSize = true, Margin = new Padding(8, 12, 4, 0) });
            qtyRow.Controls.Add(_target);
            qtyRow.Controls.Add(_summary);
            _usePack.CheckedChanged += (s, e) => { _target.Enabled = !_usePack.Checked; Replan(); if (_target.Enabled) _target.Focus(); };
            _target.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; Replan(); } };
            _target.Leave += (s, e) => Replan();

            var actions = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 50, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(8) };
            actions.Controls.Add(MakeButton("GHÉP & IN TEM", 170, (s, e) => Run(Commit)));
            actions.Controls.Add(MakeButton("XÓA THÙNG", 120, (s, e) => Run(RemoveSelected)));
            actions.Controls.Add(MakeButton("LÀM MỚI", 100, (s, e) => Reset()));
            actions.Controls.Add(MakeButton("PHIẾU ĐANG MỞ", 150, (s, e) => Run(ShowOpenDocuments)));

            Controls.Add(_grid);
            Controls.Add(qtyRow);
            Controls.Add(scanRow);
            Controls.Add(_message);
            Controls.Add(actions);
            Shown += (s, e) => _scan.Focus();
        }

        private void AddColumn(string name, string header, bool readOnly, bool visible)
        {
            _grid.Columns.Add(new DataGridViewTextBoxColumn
            {
                Name = name, HeaderText = header, ReadOnly = readOnly, Visible = visible, SortMode = DataGridViewColumnSortMode.NotSortable
            });
        }

        private static Button MakeButton(string text, int width, EventHandler click)
        {
            var b = new Button { Text = text, Width = width, Height = 32, Font = new Font("Tahoma", 9F, FontStyle.Bold) };
            b.Click += click;
            return b;
        }

        private void Run(Action action)
        {
            try { action(); }
            catch (Exception ex)
            {
                Say(ex.GetBaseException().Message, true);
                XtraMessageBox.Show(ex.GetBaseException().Message, "Ghép LOT thủ công", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void Say(string text, bool error)
        {
            _message.Text = text;
            _message.ForeColor = error ? Color.Firebrick : SystemColors.ControlText;
        }

        private void ScanKeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode != Keys.Enter) return;
            e.Handled = true; e.SuppressKeyPress = true;
            string raw = _scan.Text.Trim();
            _scan.Clear();
            if (raw.Length == 0) return;
            Run(() => AddCarton(raw));
            _scan.Focus();
        }

        private void AddCarton(string qr)
        {
            if (!FgCartonService.IsCartonQr(qr))
                throw new InvalidOperationException("Hãy quét QR thùng (FVN-HU:...). Hàng chưa có QR thùng thì kho cần tạo thùng HU trước.");
            if (Rows().Any(r => string.Equals(CellText(r, ColQr), qr, StringComparison.OrdinalIgnoreCase)))
                throw new InvalidOperationException("Thùng này đã quét.");
            DataRow carton = FgCartonService.GetCarton(Site, qr);
            if (carton == null) throw new InvalidOperationException("QR thùng không có trong Site này.");
            if (!Convert.ToBoolean(carton["IsFree"]))
                throw new InvalidOperationException("Thùng không dùng được: đã giao / bị giữ, đang trong tem ghép khác, chưa SEALED hoặc chưa được kho nhận đủ.");
            string part = Convert.ToString(carton["PartNo"]);
            if (Rows().Any(r => !string.Equals(CellText(r, ColPart), part, StringComparison.OrdinalIgnoreCase)))
                throw new InvalidOperationException("Khác mã hàng với các thùng đã quét.");

            decimal qty = Convert.ToDecimal(carton["EffectiveQty"]);
            _grid.Rows.Add(Convert.ToString(carton["QrPayload"]), part, Convert.ToString(carton["InternalLotNo"]),
                qty.ToString("0.######", CultureInfo.InvariantCulture), string.Empty, string.Empty, string.Empty);
            _commitKey = Guid.NewGuid().ToString("N");
            Replan();
        }

        private void RemoveSelected()
        {
            if (_grid.CurrentRow == null) return;
            _grid.Rows.Remove(_grid.CurrentRow);
            _commitKey = Guid.NewGuid().ToString("N");
            Replan();
        }

        private void Reset()
        {
            _grid.Rows.Clear();
            _plan = null;
            _commitKey = Guid.NewGuid().ToString("N");
            _usePack.Checked = true;
            _target.Clear();
            _summary.Text = string.Empty;
            Say(string.Empty, false);
            _scan.Focus();
        }

        private IEnumerable<DataGridViewRow> Rows() { return _grid.Rows.Cast<DataGridViewRow>(); }

        private static string CellText(DataGridViewRow row, string column) { return Convert.ToString(row.Cells[column].Value).Trim(); }

        private IEnumerable<KeyValuePair<string, decimal>> Cartons()
        {
            return Rows().Select(r => new KeyValuePair<string, decimal>(CellText(r, ColQr),
                decimal.Parse(CellText(r, ColQty), CultureInfo.InvariantCulture))).ToList();
        }

        private decimal? Target()
        {
            if (_usePack.Checked) return null;
            int qty;
            // Ô trống khi đã bỏ "theo quy cách" => 0 để thủ tục báo "SL phải là số nguyên dương".
            return int.TryParse(_target.Text.Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out qty) ? qty : 0;
        }

        private void Replan()
        {
            _plan = null;
            foreach (DataGridViewRow r in Rows()) r.Cells[ColTake].Value = string.Empty;
            if (_grid.Rows.Count == 0) { _summary.Text = string.Empty; Say(string.Empty, false); return; }
            Run(() =>
            {
                DataSet result = FgManualCombineService.Run(Site, Cartons(), Target(), false, null);
                _plan = result.Tables[0].Rows[0];
                foreach (DataRow line in result.Tables[1].Rows)
                    foreach (DataGridViewRow r in Rows().Where(x => CellText(x, ColQr) == Convert.ToString(line["QrPayload"])))
                        r.Cells[ColTake].Value = _plan["Problem"] == DBNull.Value
                            ? Convert.ToDecimal(line["TakeQty"]).ToString("0.######", CultureInfo.InvariantCulture) : string.Empty;

                _summary.Text = "Quy cách: " + Number(_plan["PackQty"], "chưa khai") + "   |   Đã quét: " + Number(_plan["ScannedQty"], "0")
                    + "   |   SL ghép: " + Number(_plan["TargetQty"], "?");
                Decorate();
            });
        }

        private static string Number(object value, string empty)
        {
            return value == DBNull.Value ? empty : Convert.ToDecimal(value).ToString("N0");
        }

        /// <summary>Đánh dấu lệch số đếm, thùng không dùng tới, thùng sẽ tách; hiện cảnh báo FIFO.</summary>
        private void Decorate()
        {
            var warnings = new List<string>();
            foreach (DataGridViewRow r in Rows())
            {
                var notes = new List<string>();
                string counted = CellText(r, ColCount), take = CellText(r, ColTake), qty = CellText(r, ColQty);
                decimal actual;
                bool mismatch = counted.Length > 0 && (!decimal.TryParse(counted, NumberStyles.Number, CultureInfo.InvariantCulture, out actual)
                    || actual != decimal.Parse(qty, CultureInfo.InvariantCulture));
                if (mismatch) { notes.Add("LỆCH SỐ ĐẾM"); warnings.Add("Thùng LOT " + CellText(r, ColLot) + ": hệ thống " + qty + ", đếm " + counted); }
                if (take == "0") notes.Add("Không cần, sẽ không đưa vào phiếu");
                else if (take.Length > 0 && take != qty)
                    notes.Add("Sẽ tách: lấy " + take + ", còn " + (decimal.Parse(qty, CultureInfo.InvariantCulture) - decimal.Parse(take, CultureInfo.InvariantCulture)).ToString("0.######", CultureInfo.InvariantCulture));
                r.Cells[ColNote].Value = string.Join("; ", notes);
                r.DefaultCellStyle.BackColor = mismatch ? Color.MistyRose : Color.White;
            }
            string problem = _plan == null ? string.Empty : Convert.ToString(_plan["Problem"]);
            string fifo = _plan == null ? string.Empty : Convert.ToString(_plan["FifoWarning"]);
            if (fifo.Length > 0) warnings.Insert(0, "CẢNH BÁO FIFO - còn LOT cũ hơn: " + fifo);
            if (problem.Length > 0) warnings.Insert(0, problem);
            Say(string.Join(Environment.NewLine, warnings), warnings.Count > 0);
        }

        private void Commit()
        {
            _grid.EndEdit();
            Replan();
            if (_plan == null) return;
            string problem = Convert.ToString(_plan["Problem"]);
            if (problem.Length > 0) throw new InvalidOperationException(problem);

            string part = Convert.ToString(_plan["PartNo"]);
            string chain = Convert.ToString(_plan["LotChain"]);
            // Kiểm dữ liệu tem (độ dài, Gear YMVN) TRƯỚC khi ghi chứng từ / tách thùng thật.
            TachLotPrintService.CheckMergeSelection(Site, new[] { new KeyValuePair<string, string>(part, chain) });

            string warnings = _message.Text;
            string ask = "Ghép " + Number(_plan["TargetQty"], "?") + " " + part + Environment.NewLine + chain
                + (Convert.ToInt32(_plan["SplitCount"]) > 0 ? Environment.NewLine + "Sẽ tách thật " + _plan["SplitCount"] + " thùng." : string.Empty)
                + (warnings.Length > 0 ? Environment.NewLine + Environment.NewLine + warnings + Environment.NewLine + "Vẫn ghép?" : string.Empty);
            if (XtraMessageBox.Show(ask, "Xác nhận ghép", MessageBoxButtons.YesNo,
                    warnings.Length > 0 ? MessageBoxIcon.Warning : MessageBoxIcon.Question) != DialogResult.Yes) return;

            DataRow doc = FgManualCombineService.Run(Site, Cartons(), Target(), true, _commitKey).Tables[0].Rows[0];
            long id = Convert.ToInt64(doc["FgLotCombineId"]);
            string combineNo = Convert.ToString(doc["CombineNo"]);
            int splits = Convert.ToInt32(doc["SplitCount"]);
            Reset();
            Say("Đã ghi nhận phiếu ghép " + combineNo + ". Nếu in lỗi, mở PHIẾU ĐANG MỞ để in lại.", false);

            if (splits > 0)
            {
                XtraMessageBox.Show("In tem thùng mới và thùng gốc đã đổi số lượng. Dán tem mới thay tem cũ.", "Tem thùng");
                FormTachLotGiaoHang.PreviewCartonLabels(FgCartonService.CartonQrs(new[] { id }));
            }
            PrintCombineLabel(id, part, Convert.ToString(doc["LotChain"]));
        }

        private void PrintCombineLabel(long id, string part, string chain)
        {
            DataTable data = FgManualCombineService.LabelData(Site, part, chain);
            if (data.Rows.Count != 1) throw new InvalidOperationException("Không dựng được dữ liệu tem ghép.");
            string template = TachLotPrintService.GetMergeLabelTemplateCode(Site, data);
            string qr = Convert.ToString(data.Rows[0]["QRCODE"]).Trim();

            long? printId = null;
            try
            {
                FgCartonService.SetLotCombinePrintQr(id, qr, template);
                DataTable history = FgCartonService.LabelPrintHistoryForSubject("FG_LOT_COMBINE", id);
                long? prior = history.Rows.Cast<DataRow>()
                    .Where(h => Convert.ToString(h["PrintStatus"]) == "PRINTED" || Convert.ToString(h["PrintStatus"]) == "LEGACY_UNK")
                    .Select(h => (long?)Convert.ToInt64(h["LabelPrintId"])).FirstOrDefault();
                bool reprint = prior.HasValue || HandlingUnitLabelService.NeedsReprint(history);
                string reason = null, disposition = null;
                if (reprint)
                {
                    reason = AskCode("Lý do in lại", ReprintReasons);
                    disposition = reason == null ? null : AskCode("Cách xử lý tem cũ", Dispositions);
                    if (disposition == null) return;
                }
                DataTable request = FgCartonService.RequestLabelPrintForSubject("FG_LOT_COMBINE", id, qr,
                    reprint ? "REPRINT" : "ORIGINAL", reason, null, disposition, prior, template,
                    LabelLayoutStore.GetVersion(template), 1, "FG-MANUAL-COMBINE-" + id + "-" + Guid.NewGuid().ToString("N"));
                printId = Convert.ToInt64(request.Rows[0]["LabelPrintId"]);
            }
            catch (SqlException ex)
            {
                // 59656: phiếu khác có cùng chuỗi LOT + SL nên QR dạng cũ trùng; vẫn cho in, không đăng ký lịch sử QR.
                if (ex.Number != 59656) throw;
                XtraMessageBox.Show("Tem này trùng nội dung với một phiếu ghép trước (cùng LOT và SL). Vẫn in, nhưng không ghi lịch sử in cho QR.", "Tem ghép");
            }

            bool sent = false;
            using (XtraReport report = TachLotPrintService.BuildMergeLabelReport(Site, data))
            {
                report.PrintingSystem.EndPrint += (s, e) => sent = true;
                new ReportPrintTool(report).ShowPreviewDialog();
            }
            bool ok = sent && XtraMessageBox.Show("Tem ghép đã in ra giấy và QR đọc được?", "Xác nhận in",
                MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
            if (printId.HasValue)
                FgCartonService.CompleteLabelPrint(printId.Value, ok ? "PRINTED" : sent ? "FAILED" : "CANCELLED",
                    ok ? HandlingUnitLabelService.GetDefaultPrinterName() : null, Environment.MachineName,
                    ok || !sent ? null : "Người vận hành xác nhận tem in không đạt.");
            if (ok) FgCartonService.MarkPrinted(new[] { id });
        }

        private static string AskCode(string title, string[] allowed)
        {
            string value = XtraInputBox.Show(title + ": " + string.Join(" / ", allowed), title, allowed[0]);
            if (string.IsNullOrWhiteSpace(value)) return null;
            value = value.Trim().ToUpperInvariant();
            if (!allowed.Contains(value)) throw new InvalidOperationException("Mã không hợp lệ: " + value);
            return value;
        }

        private void ShowOpenDocuments()
        {
            using (var dialog = new XtraForm { Text = "Phiếu ghép thủ công đang mở", Size = new Size(960, 420), StartPosition = FormStartPosition.CenterParent })
            {
                var grid = new DataGridView
                {
                    Dock = DockStyle.Fill, ReadOnly = true, AllowUserToAddRows = false, MultiSelect = false,
                    SelectionMode = DataGridViewSelectionMode.FullRowSelect, AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.AllCells,
                    DataSource = FgManualCombineService.ListOpen(Site)
                };
                var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 46, FlowDirection = FlowDirection.RightToLeft, Padding = new Padding(6) };
                bar.Controls.Add(MakeButton("IN LẠI TEM", 130, (s, e) => Run(() =>
                {
                    DataRowView row = grid.CurrentRow == null ? null : grid.CurrentRow.DataBoundItem as DataRowView;
                    if (row == null) return;
                    PrintCombineLabel(Convert.ToInt64(row["FgLotCombineId"]), Convert.ToString(row["PartNo"]), Convert.ToString(row["LotChain"]));
                })));
                bar.Controls.Add(MakeButton("HỦY PHIẾU", 130, (s, e) => Run(() =>
                {
                    DataRowView row = grid.CurrentRow == null ? null : grid.CurrentRow.DataBoundItem as DataRowView;
                    if (row == null) return;
                    string reason = XtraInputBox.Show("Lý do hủy " + row["CombineNo"], "Hủy phiếu ghép", string.Empty);
                    if (string.IsNullOrWhiteSpace(reason)) return;
                    FgManualCombineService.Void(Convert.ToInt64(row["FgLotCombineId"]), reason.Trim());
                    grid.DataSource = FgManualCombineService.ListOpen(Site);
                })));
                dialog.Controls.Add(grid);
                dialog.Controls.Add(bar);
                dialog.ShowDialog(this);
            }
        }
    }
}
