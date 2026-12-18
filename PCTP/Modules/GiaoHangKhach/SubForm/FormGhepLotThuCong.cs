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
    /// Ghép LOT thủ công (WP4, chứng từ HU chung). Không cần đơn hàng: quét QR thùng FG từ tồn; FIFO chỉ cảnh báo.
    /// Quy tắc nghiệp vụ: mỗi LOT chỉ có MỘT thùng đem ghép (không ghép các thùng cùng LOT); ghép NGUYÊN thùng, thùng cần lấy
    /// một phần phải được TÁCH trước (màn Tách LOT, tem mới). Kết quả là MỘT thùng HU MỚI nhiều LOT (QR mới) qua chứng từ MERGE;
    /// các tem thùng nguồn bị khóa (RETIRED) khi chứng từ được ghi sổ, và chỉ ghi sổ sau khi tem mới đã in xong.
    /// Cần MULTILOT_HU_MODE = ALLOW_FG (phạm vi thành phẩm, migration 313) hoặc ALLOW. Cả hai bị khóa tới khi Phase 1 ACTIVE và các reader trong phạm vi
    /// đã MULTILOT_READY / NOT_USED (ALLOW_FG chỉ xét reader ReaderScope='FG'; ALLOW xét toàn bộ). Chưa bật thì DraftMerge từ chối rõ ràng.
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
        private Button _commitButton, _openButton;
        private readonly Label _banner = new Label
        {
            Dock = DockStyle.Top, Height = 40, Padding = new Padding(8, 4, 8, 0), ForeColor = Color.Firebrick,
            Font = new Font("Tahoma", 9F, FontStyle.Bold), Visible = false
        };
        private readonly Label _hint = new Label
        {
            Dock = DockStyle.Top, Height = 38, Padding = new Padding(8, 4, 8, 0), ForeColor = SystemColors.GrayText,
            Text = "Quy trình: quét ít nhất 2 thùng cùng mã; cùng LOT chỉ ghép các thùng lẻ. Chọn SL ghép theo FIFO → GHÉP & IN TEM. "
                 + "Nếu chỉ lấy một phần thùng, hệ thống tự tách và in tem mới trước khi ghép."
        };
        /// <summary>Chứng từ MERGE đã in tem xong nhưng ghi sổ lỗi: lần bấm sau chỉ ghi sổ tiếp, không in lại, không lập chứng từ mới.</summary>
        private long _pendingOperationId;
        private string _pendingQr = string.Empty;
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
            _commitButton = MakeButton("GHÉP & IN TEM", 170, (s, e) => Run(Commit));
            actions.Controls.Add(_commitButton);
            actions.Controls.Add(MakeButton("XÓA THÙNG", 120, (s, e) => Run(RemoveSelected)));
            actions.Controls.Add(MakeButton("LÀM MỚI", 100, (s, e) => Reset()));
            _openButton = MakeButton("PHIẾU KIỂU CŨ CÒN MỞ", 210, (s, e) => Run(ShowOpenDocuments));
            _openButton.Visible = false;   // chỉ hiện khi còn phiếu 305 chưa xử lý
            actions.Controls.Add(_openButton);

            Controls.Add(_grid);
            Controls.Add(qtyRow);
            Controls.Add(scanRow);
            Controls.Add(_hint);
            Controls.Add(_banner);
            Controls.Add(_message);
            Controls.Add(actions);
            Shown += (s, e) => { RefreshState(); _scan.Focus(); };
        }

        /// <summary>
        /// Báo ngay điều kiện bật HU nhiều LOT thay vì để người vận hành quét, xác nhận rồi mới bị DB từ chối;
        /// chỉ hiện nút phiếu kiểu cũ khi thật sự còn phiếu 305 cần xử lý.
        /// </summary>
        private void RefreshState()
        {
            bool enabled = false;
            string problem = null;
            try { enabled = PCTP.Modules.MesPlanning.HandlingUnitOperationService.IsMultiLotEnabled(); }
            catch (Exception ex) { problem = "Không kiểm tra được cờ HU nhiều LOT: " + ex.GetBaseException().Message; }
            _commitButton.Enabled = true;
            _banner.Text = enabled ? string.Empty : problem
                ?? "HU nhiều LOT chưa được bật: vẫn có thể ghép các thùng lẻ cùng LOT; ghép khác LOT sẽ bị chặn khi xác nhận.";
            _banner.Visible = _banner.Text.Length > 0;
            try { _openButton.Visible = FgManualCombineService.ListOpen(Site).Rows.Count > 0; }
            catch { _openButton.Visible = false; }
        }

        private static readonly string[][] OpenColumns =
        {
            new[] { "FgLotCombineId", "ID" }, new[] { "CombineNo", "Số phiếu" }, new[] { "PartNo", "Mã hàng" },
            new[] { "TotalQty", "Tổng SL" }, new[] { "LotChain", "Chuỗi LOT" }, new[] { "CreatedBy", "Người lập" },
            new[] { "CreatedAtVn", "Ngày lập" }, new[] { "PrintCount", "Số lần in" }, new[] { "IssueWarning", "Cảnh báo FIFO" }
        };

        private static void LocalizeOpenGrid(DataGridView grid)
        {
            foreach (string[] c in OpenColumns)
                if (grid.Columns.Contains(c[0])) grid.Columns[c[0]].HeaderText = c[1];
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
                throw new InvalidOperationException("Hãy quét QR thùng (" + PCTP.Modules.MesPlanning.WarehouseVoucherRules.QrFormatHint + "). Hàng chưa có QR thùng thì kho cần tạo thùng HU trước.");
            if (Rows().Any(r => string.Equals(CellText(r, ColQr), qr, StringComparison.OrdinalIgnoreCase)))
                throw new InvalidOperationException("Thùng này đã quét.");
            DataRow carton = FgCartonService.GetCarton(Site, qr);
            if (carton == null) throw new InvalidOperationException("QR thùng không có trong Site này.");
            if (!Convert.ToBoolean(carton["IsFree"]))
                throw new InvalidOperationException("Thùng không dùng được: đã giao / bị giữ, đang trong tem ghép khác, chưa SEALED hoặc chưa được kho nhận đủ.");
            if (carton.Table.Columns.Contains("LotCount") && carton["LotCount"] != DBNull.Value && Convert.ToInt32(carton["LotCount"], CultureInfo.InvariantCulture) > 1)
                throw new InvalidOperationException("Thùng này đã là thùng ghép nhiều LOT (" + Convert.ToString(carton["LotChain"]) + "): không ghép lại. Quét các thùng một LOT.");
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
            if (_pendingOperationId > 0)
            {
                CancelDraftQuietly(_pendingOperationId, "Người vận hành bấm LÀM MỚI khi chứng từ ghép chưa ghi sổ; hủy chứng từ, thùng nguồn giữ nguyên.");
                _pendingOperationId = 0; _pendingQr = string.Empty;
            }
            _grid.Rows.Clear();
            _plan = null;
            _commitKey = Guid.NewGuid().ToString("N");
            _usePack.Checked = true;
            _target.Clear();
            _summary.Text = string.Empty;
            Say(string.Empty, false);
            RefreshState();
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
            // Ghi sổ lỗi sau khi tem đã in xong: chỉ ghi sổ tiếp.
            if (_pendingOperationId > 0)
            {
                PCTP.Modules.MesPlanning.HandlingUnitOperationService.Post(_pendingOperationId);
                string doneQr = _pendingQr;
                _pendingOperationId = 0; _pendingQr = string.Empty;
                Reset();
                Say("Đã ghi sổ chứng từ ghép. Thùng mới: " + doneQr + ". Tem thùng cũ đã khóa, chỉ dùng tem mới.", false);
                return;
            }

            _grid.EndEdit();
            Replan();
            if (_plan == null) return;
            string problem = Convert.ToString(_plan["Problem"]);
            if (problem.Length > 0) throw new InvalidOperationException(problem);
            int lotCount = Convert.ToInt32(_plan["LotCount"], CultureInfo.InvariantCulture);
            if (lotCount > 1 && !PCTP.Modules.MesPlanning.HandlingUnitOperationService.IsMultiLotEnabled())
                throw new InvalidOperationException("HU nhiều LOT chưa được bật (MULTILOT_HU_MODE = BLOCK): chỉ được ghép các thùng cùng LOT.");

            List<DataGridViewRow> picked = Rows().ToList();
            if (picked.Count < 2) throw new InvalidOperationException("Ghép cần ít nhất 2 thùng.");
            decimal pack = _plan["PackQty"] == DBNull.Value ? 0M : Convert.ToDecimal(_plan["PackQty"], CultureInfo.InvariantCulture);
            var duplicateLots = picked.GroupBy(r => CellText(r, ColLot), StringComparer.OrdinalIgnoreCase).Where(g => g.Count() > 1).ToList();
            foreach (var group in duplicateLots)
                if (pack <= 0M || group.Any(r => decimal.Parse(CellText(r, ColQty), CultureInfo.InvariantCulture) >= pack))
                    throw new InvalidOperationException("Cùng LOT chỉ được ghép các thùng lẻ; mỗi phần thùng sau tách phải nhỏ hơn quy cách.");

            foreach (DataGridViewRow r in picked)
            {
                string takeText = CellText(r, ColTake);
                decimal qty = decimal.Parse(CellText(r, ColQty), CultureInfo.InvariantCulture);
                decimal take = decimal.Parse(takeText, CultureInfo.InvariantCulture);
                if (takeText.Length == 0 || take <= 0M || take > qty)
                    throw new InvalidOperationException("Số lượng lấy từ thùng LOT " + CellText(r, ColLot) + " không hợp lệ.");
            }

            string part = Convert.ToString(_plan["PartNo"]);
            string chain = Convert.ToString(_plan["LotChain"]);
            // Kiểm dữ liệu tem (độ dài, Gear YMVN) TRƯỚC khi lập chứng từ.
            TachLotPrintService.CheckMergeSelection(Site, new[] { new KeyValuePair<string, string>(part, chain) });
            DataTable labelData = FgManualCombineService.LabelData(Site, part, chain);
            if (labelData.Rows.Count != 1) throw new InvalidOperationException("Không dựng được dữ liệu tem ghép.");
            string template = TachLotPrintService.GetMergeLabelTemplateCode(Site, labelData);

            string warnings = _message.Text;
            string ask = "Ghép " + picked.Count + " thùng theo LOT/FIFO thành thùng MỚI (QR mới): " + Number(_plan["TargetQty"], "?") + " " + part
                + Environment.NewLine + chain + Environment.NewLine + "Tem các thùng cũ sẽ bị khóa (RETIRED), không dùng lại."
                + (warnings.Length > 0 ? Environment.NewLine + Environment.NewLine + warnings + Environment.NewLine + "Vẫn ghép?" : string.Empty);
            if (XtraMessageBox.Show(ask, "Xác nhận ghép", MessageBoxButtons.YesNo,
                    warnings.Length > 0 ? MessageBoxIcon.Warning : MessageBoxIcon.Question) != DialogResult.Yes) return;

            // Tách các thùng lấy một phần trước; chỉ tem mới sau tách được đưa vào chứng từ ghép.
            List<string> sources = new List<string>();
            string templateVersion = LabelLayoutStore.GetVersion(template);
            foreach (DataGridViewRow row in picked)
            {
                string sourceQr = CellText(row, ColQr);
                decimal cartonQty = decimal.Parse(CellText(row, ColQty), CultureInfo.InvariantCulture);
                decimal takeQty = decimal.Parse(CellText(row, ColTake), CultureInfo.InvariantCulture);
                if (takeQty == cartonQty) { sources.Add(sourceQr); continue; }
                var split = PCTP.Modules.MesPlanning.HandlingUnitOperationService.DraftSplit(
                    Site, sourceQr, new[] { takeQty, cartonQty - takeQty },
                    "Tách thùng theo số lượng ghép thủ công", _commitKey + "-SPLIT-" + sourceQr, template, templateVersion);
                if (split.Outputs.Count != 2)
                {
                    CancelDraftQuietly(split.OperationId, "Chứng từ tách không đủ hai HU đầu ra.");
                    throw new InvalidOperationException("Tách thùng " + sourceQr + " không đủ hai tem mới; đã hủy chứng từ.");
                }
                DataTable splitLabels = PCTP.Modules.GiaoHangKhach.Services.HuLabelData.ForCartons(Site, split.OutputQrs);
                if (!PCTP.Modules.GiaoHangKhach.Services.HuOperationPrintFlow.PrintAndPost(Site, split, template, splitLabels, "tách thùng thủ công"))
                    throw new InvalidOperationException("Chưa in xong tem tách " + sourceQr + "; chứng từ tách đã hủy, thùng gốc giữ nguyên.");
                sources.Add(split.Outputs[0].QrPayload);
            }
            PCTP.Modules.MesPlanning.HandlingUnitOperationDraft draft = PCTP.Modules.MesPlanning.HandlingUnitOperationService.DraftMerge(
                Site, sources, "Ghép LOT thành phẩm thủ công", _commitKey, template, templateVersion);
            if (draft.Outputs.Count != 1)
            {
                CancelDraftQuietly(draft.OperationId, "Chứng từ ghép không có đúng 1 thùng đầu ra.");
                _commitKey = Guid.NewGuid().ToString("N");
                throw new InvalidOperationException("Chứng từ ghép không có đúng 1 thùng đầu ra; đã hủy, thùng nguồn giữ nguyên.");
            }

            bool printed;
            try { printed = PrintMergeLabel(draft, labelData, template); }
            catch
            {
                CancelDraftQuietly(draft.OperationId, "In tem ghép lỗi; hủy chứng từ, thùng nguồn giữ nguyên.");
                _commitKey = Guid.NewGuid().ToString("N");
                throw;
            }
            if (!printed)
            {
                CancelDraftQuietly(draft.OperationId, "Tem ghép chưa in xong; hủy chứng từ, thùng nguồn giữ nguyên.");
                _commitKey = Guid.NewGuid().ToString("N");
                throw new InvalidOperationException("Chưa in xong tem ghép: đã hủy chứng từ, thùng nguồn giữ nguyên.");
            }

            string newQr = draft.Outputs[0].QrPayload;
            _pendingOperationId = draft.OperationId; _pendingQr = newQr;   // ghi sổ lỗi: bấm lại chỉ ghi sổ tiếp
            PCTP.Modules.MesPlanning.HandlingUnitOperationService.Post(draft.OperationId);
            _pendingOperationId = 0; _pendingQr = string.Empty;
            Reset();
            Say("Đã ghép thành thùng mới " + newQr + ". Tem các thùng nguồn đã khóa; dán tem mới và chỉ dùng tem mới.", false);
        }

        private static void CancelDraftQuietly(long operationId, string reason)
        {
            try { PCTP.Modules.MesPlanning.HandlingUnitOperationService.Cancel(operationId, reason); }
            catch { /* chứng từ DRAFT còn lại do màn hình đối soát xử lý; giữ nguyên lỗi gốc */ }
        }

        /// <summary>
        /// In tem thùng ghép MỚI: tem ghép liệt kê chuỗi LOT-SL, QR = QR thùng HU mới (không dùng QR chứng từ FVNF cũ). Yêu cầu in ORIGINAL đã được
        /// CreateOutput tạo sẵn (REQUESTED) nên KHÔNG tạo yêu cầu thứ hai; chỉ hoàn tất yêu cầu đó. true khi người vận hành xác nhận đã in đạt.
        /// Thử lại cùng khóa: tem đã PRINTED thì không in lại.
        /// </summary>
        private static bool PrintMergeLabel(PCTP.Modules.MesPlanning.HandlingUnitOperationDraft draft, DataTable data, string template)
        {
            PCTP.Modules.MesPlanning.HandlingUnitOperationOutput output = draft.Outputs[0];
            if (!output.PendingPrintId.HasValue) return true;

            long printId = output.PendingPrintId.Value;
            DataTable history = HandlingUnitLabelService.LabelPrintHistory(output.QrPayload);
            DataRow pending = history.Rows.Cast<DataRow>().FirstOrDefault(r => history.Columns.Contains("LabelPrintId")
                && Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture) == printId);
            if (pending == null
                || !string.Equals(Convert.ToString(pending["PrintStatus"]), "REQUESTED", StringComparison.OrdinalIgnoreCase)
                || !string.Equals(Convert.ToString(pending["LabelTemplateCode"]), template, StringComparison.OrdinalIgnoreCase)
                || !string.Equals(Convert.ToString(pending["LabelTemplateVersion"]), LabelLayoutStore.GetVersion(template), StringComparison.Ordinal))
                throw new InvalidOperationException("Yêu cầu in tem thùng ghép không còn REQUESTED hoặc đã đổi mẫu / phiên bản mẫu tem.");
            if (!data.Columns.Contains("QRCODE")) throw new InvalidOperationException("Dataset tem ghép thiếu cột QRCODE.");
            data.Rows[0]["QRCODE"] = output.QrPayload;

            try
            {
                bool previewed = false;
                using (XtraReport report = TachLotPrintService.BuildMergeLabelReport(Site, data))
                {
                    var tool = new ReportPrintTool(report);
                    tool.PrintingSystem.EndPrint += (s, e) => previewed = true;
                    tool.ShowPreviewDialog();
                }
                if (!previewed)
                {
                    HandlingUnitLabelService.CompleteLabelPrint(printId, "CANCELLED", null, Environment.MachineName, null);
                    return false;
                }
                bool confirmed = XtraMessageBox.Show("Máy in đã in tem thùng ghép mới và QR đọc được chưa?", "Xác nhận kết quả in",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                if (confirmed)
                    HandlingUnitLabelService.CompleteLabelPrint(printId, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(), Environment.MachineName, null);
                else
                    HandlingUnitLabelService.CompleteLabelPrint(printId, "FAILED", null, Environment.MachineName, "Người vận hành xác nhận tem in thiếu hoặc QR không đọc được.");
                return confirmed;
            }
            catch (Exception ex)
            {
                try { HandlingUnitLabelService.CompleteLabelPrint(printId, "FAILED", null, Environment.MachineName, ex.Message); }
                catch { /* giữ nguyên yêu cầu REQUESTED để quản trị đối soát */ }
                throw new InvalidOperationException("Không hoàn tất in tem thùng ghép: " + ex.Message, ex);
            }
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
            DataTable open = FgManualCombineService.ListOpen(Site);
            if (open.Rows.Count == 0)
            {
                XtraMessageBox.Show("Không có phiếu ghép kiểu cũ nào còn mở.", "Phiếu kiểu cũ", MessageBoxButtons.OK, MessageBoxIcon.Information);
                RefreshState();
                return;
            }
            using (var dialog = new XtraForm { Text = "Phiếu ghép kiểu cũ còn mở (chỉ để hủy hoặc in lại tem)", Size = new Size(960, 420), StartPosition = FormStartPosition.CenterParent })
            {
                var grid = new DataGridView
                {
                    Dock = DockStyle.Fill, ReadOnly = true, AllowUserToAddRows = false, MultiSelect = false,
                    SelectionMode = DataGridViewSelectionMode.FullRowSelect, AutoSizeColumnsMode = DataGridViewAutoSizeColumnsMode.AllCells,
                    DataSource = open
                };
                LocalizeOpenGrid(grid);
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
                    LocalizeOpenGrid(grid);
                })));
                var note = new Label
                {
                    Dock = DockStyle.Top, Height = 44, Padding = new Padding(8, 6, 8, 0),
                    Text = "Đây là phiếu giữ chỗ kiểu cũ (migration 305); ghép mới không tạo phiếu này nữa. "
                         + "HỦY PHIẾU để giải phóng thùng, IN LẠI TEM để in lại tem QR kiểu cũ."
                };
                dialog.Controls.Add(grid);
                dialog.Controls.Add(note);
                dialog.Controls.Add(bar);
                dialog.ShowDialog(this);
            }
            RefreshState();
        }
    }
}
