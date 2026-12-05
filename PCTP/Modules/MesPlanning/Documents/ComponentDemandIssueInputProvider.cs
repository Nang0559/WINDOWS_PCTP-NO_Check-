using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Drawing.Printing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using PCTP.Framework.Documents;
using PCTP.Framework.Documents.UI;

namespace PCTP.Modules.MesPlanning.Documents
{
    /// <summary>
    /// Scan one sealed FVN-HU carton per posting. Each confirmed scan posts one immutable
    /// carton line under the stable IssueNo for the component demand; later top-ups append
    /// lines to the same handover slip.
    /// </summary>
    public sealed class ComponentDemandIssueInputProvider : IDocumentCommandInputProvider
    {
        private readonly IComponentDemandService _service;

        public ComponentDemandIssueInputProvider()
            : this(new ComponentDemandService(new ComponentDemandRepository()))
        {
        }

        public ComponentDemandIssueInputProvider(IComponentDemandService service)
        {
            if (service == null) throw new ArgumentNullException("service");
            _service = service;
        }

        public bool TryGetInput(ResolvedDocument document, ResolvedCommand command, DataRow headerRow,
            DataRow selectedDetailRow, IWin32Window owner, out IDictionary<string, object> input)
        {
            input = null;
            if (!string.Equals(command.CommandCode, ComponentDemandDefinition.IssueCommand, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Không có màn hình nhập liệu cho thao tác " + command.CommandCode + ".");
            if (selectedDetailRow == null) throw new InvalidOperationException("Chọn một dòng linh kiện cần xuất.");

            string site = Text(selectedDetailRow, "SiteCode");
            string part = Text(selectedDetailRow, "ComponentPartNo");
            long lineId = Convert.ToInt64(selectedDetailRow["ComponentDemandLineId"]);
            long planLineId = headerRow != null && headerRow.Table.Columns.Contains("ProductionPlanLineId") &&
                headerRow["ProductionPlanLineId"] != DBNull.Value
                ? Convert.ToInt64(headerRow["ProductionPlanLineId"]) : 0L;
            decimal outstanding = Math.Max(0M,
                Number(selectedDetailRow, "NetRequiredQty") - Number(selectedDetailRow, "IssuedQty"));
            if (planLineId <= 0) throw new InvalidOperationException("Không xác định được ProductionPlanLineId để gom các lần cấp bù vào cùng phiếu bàn giao.");
            if (outstanding <= 0M) throw new InvalidOperationException("Dòng này đã cấp đủ số lượng yêu cầu.");

            DataTable slots = _service.GetWipSlots(site);
            if (slots == null || slots.Rows.Count == 0)
                throw new InvalidOperationException("Không có Slot WIP khả dụng tại Site " + site + ".");

            using (var dialog = new IssueDialog(_service, site, part, planLineId, outstanding, slots))
            {
                if (dialog.ShowDialog(owner) != DialogResult.OK) return false;
                input = new Dictionary<string, object>(StringComparer.OrdinalIgnoreCase)
                {
                    { "IssueNo", dialog.IssueNo },
                    { "ComponentDemandLineId", lineId },
                    { "HandlingUnitQrPayload", dialog.HandlingUnitQrPayload },
                    { "FromSlotId", dialog.FromSlotId },
                    { "ToSlotId", dialog.ToSlotId },
                    { "Quantity", dialog.Quantity }
                };
                return true;
            }
        }

        private static string Text(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && row[column] != DBNull.Value
                ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private static decimal Number(DataRow row, string column)
        {
            return row.Table.Columns.Contains(column) && row[column] != DBNull.Value
                ? Convert.ToDecimal(row[column]) : 0M;
        }

        private sealed class IssueDialog : XtraForm
        {
            private readonly IComponentDemandService _service;
            private readonly string _site;
            private readonly string _part;
            private readonly decimal _outstanding;
            private readonly TextEdit _issueNo = new TextEdit();
            private readonly TextEdit _qr = new TextEdit();
            private readonly LookUpEdit _fromSlots = new LookUpEdit();
            private readonly LookUpEdit _toSlots = new LookUpEdit();
            private readonly SpinEdit _qty = new SpinEdit();
            private readonly LabelControl _hint = new LabelControl();
            private DataTable _resolved;

            public string IssueNo { get; private set; }
            public string HandlingUnitQrPayload { get; private set; }
            public int FromSlotId { get; private set; }
            public int ToSlotId { get; private set; }
            public decimal Quantity { get; private set; }

            public IssueDialog(IComponentDemandService service, string site, string part,
                long productionPlanLineId, decimal outstanding, DataTable wipSlots)
            {
                _service = service;
                _site = site;
                _part = part;
                _outstanding = outstanding;

                Text = "QUÉT THÙNG - BÀN GIAO LINH KIỆN 20-PART → 30-WIP";
                StartPosition = FormStartPosition.CenterParent;
                FormBorderStyle = FormBorderStyle.FixedDialog;
                MaximizeBox = false;
                MinimizeBox = false;
                ClientSize = new Size(720, 310);

                _issueNo.Text = "WIP-" + productionPlanLineId.ToString("D10");
                _issueNo.Properties.ReadOnly = true;
                _qr.Properties.NullValuePrompt = "Quét mã QR FVN-HU trên thùng...";
                _qr.Properties.NullValuePromptShowForEmptyValue = true;
                _qr.KeyDown += (s, e) =>
                {
                    if (e.KeyCode == Keys.Enter)
                    {
                        e.Handled = true;
                        e.SuppressKeyPress = true;
                        ResolveHandlingUnit();
                    }
                };

                Configure(_toSlots, wipSlots, "SlotDisplay", "SlotId");
                _qty.Properties.IsFloatValue = true;
                _qty.Properties.Mask.EditMask = "n3";
                _qty.Properties.Mask.UseMaskAsDisplayFormat = true;
                _qty.Properties.MinValue = 0.001M;
                _qty.Properties.MaxValue = outstanding;
                _qty.Properties.Increment = 1M;
                _hint.Text = "Còn phải cấp: " + outstanding.ToString("N3") +
                    ". Quét từng thùng; mỗi lần xác nhận tạo một dòng trên cùng phiếu bàn giao.";

                var grid = new TableLayoutPanel
                {
                    Dock = DockStyle.Top, Height = 245, Padding = new Padding(12),
                    ColumnCount = 2, RowCount = 6
                };
                grid.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 150));
                grid.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
                AddRow(grid, 0, "Phiếu bàn giao", _issueNo);
                AddRow(grid, 1, "QR thùng", _qr);
                AddRow(grid, 2, "Vị trí thùng tại PART", _fromSlots);
                AddRow(grid, 3, "Slot đích WIP", _toSlots);
                AddRow(grid, 4, "Số lượng giao", _qty);
                AddRow(grid, 5, string.Empty, _hint);

                var print = new SimpleButton { Text = "IN PHIẾU BÀN GIAO", Width = 155, Height = 32, Location = new Point(15, 265) };
                var scan = new SimpleButton { Text = "ĐỌC QR", Width = 110, Height = 32, Location = new Point(350, 265) };
                var ok = new SimpleButton { Text = "GHI NHẬN GIAO", Width = 140, Height = 32, Location = new Point(465, 265) };
                var cancel = new SimpleButton { Text = "ĐÓNG", Width = 90, Height = 32, Location = new Point(615, 265), DialogResult = DialogResult.Cancel };
                print.Click += (s, e) => PrintHandoverSlip();
                scan.Click += (s, e) => ResolveHandlingUnit();
                ok.Click += (s, e) => Accept();
                Controls.Add(grid);
                Controls.Add(print);
                Controls.Add(scan);
                Controls.Add(ok);
                Controls.Add(cancel);
                CancelButton = cancel;
                _qr.Focus();
            }

            private static void Configure(LookUpEdit editor, DataTable source, string display, string value)
            {
                editor.Properties.DataSource = source;
                editor.Properties.DisplayMember = display;
                editor.Properties.ValueMember = value;
                editor.Properties.PopulateColumns();
                if (editor.Properties.Columns[value] != null) editor.Properties.Columns[value].Visible = false;
                editor.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
                editor.Properties.NullText = string.Empty;
                if (source.Rows.Count > 0) editor.EditValue = source.Rows[0][value];
            }

            private static void AddRow(TableLayoutPanel grid, int row, string caption, Control editor)
            {
                grid.Controls.Add(new LabelControl { Text = caption, AutoSize = true, Padding = new Padding(0, 6, 0, 0) }, 0, row);
                editor.Dock = DockStyle.Fill;
                grid.Controls.Add(editor, 1, row);
            }

            private void PrintHandoverSlip()
            {
                try
                {
                    DataTable rows = _service.PrintHandoverSlip(_site, IssueNo);
                    if (rows == null || rows.Rows.Count == 0)
                        throw new InvalidOperationException("Phiếu chưa có dòng bàn giao đã ghi sổ để in.");
                    int index = 0;
                    using (var document = new PrintDocument())
                    {
                        document.DocumentName = IssueNo;
                        document.PrintPage += (sender, args) =>
                        {
                            float y = 35;
                            using (var titleFont = new Font("Arial", 14, FontStyle.Bold))
                            using (var bodyFont = new Font("Arial", 9, FontStyle.Regular))
                            using (var boldFont = new Font("Arial", 9, FontStyle.Bold))
                            {
                                DataRow head = rows.Rows[0];
                                args.Graphics.DrawString("PHIẾU BÀN GIAO LINH KIỆN 20-PART → 30-WIP", titleFont, Brushes.Black, 35, y);
                                y += 30;
                                args.Graphics.DrawString("Phiếu bàn giao: " + IssueNo + "    Phiếu yêu cầu / cấp bù: " +
                                    Convert.ToString(head["RequestNos"]) + "    Site: " + _site +
                                    "    Kế hoạch: " + Convert.ToString(head["PlanNo"]), boldFont, Brushes.Black, 35, y);
                                y += 20;
                                args.Graphics.DrawString("Sản phẩm: " + Convert.ToString(head["ProductPartNo"]) +
                                    "    Ngày in: " + DateTime.Now.ToString("yyyy-MM-dd HH:mm"), bodyFont, Brushes.Black, 35, y);
                                y += 28;
                                args.Graphics.DrawString("STT | Mã thùng | PartNo | LOT | SL giao | Vị trí PART → WIP | Người giao | Thời gian",
                                    boldFont, Brushes.Black, 35, y);
                                y += 20;
                                while (index < rows.Rows.Count && y < args.MarginBounds.Bottom - 25)
                                {
                                    DataRow row = rows.Rows[index];
                                    string line = (index + 1).ToString() + " | " +
                                        Convert.ToString(row["ContainerCode"]) + " | " +
                                        Convert.ToString(row["PartNo"]) + " | LOT " +
                                        Convert.ToString(row["LotNo"]) + " | giao " +
                                        Convert.ToDecimal(row["DeliveredQty"]).ToString("N3") +
                                        " / BOM " + Convert.ToDecimal(row["BomRequiredQty"]).ToString("N3") +
                                        " / net " + Convert.ToDecimal(row["RequiredQty"]).ToString("N3") +
                                        " / đã giao " + Convert.ToDecimal(row["TotalIssuedQty"]).ToString("N3") +
                                        " / còn " + Convert.ToDecimal(row["RemainingQty"]).ToString("N3") +
                                        " | đợt " + Convert.ToString(row["DeliveryRound"]) + " | " +
                                        Convert.ToString(row["FromSlotDisplay"]) + " → " + Convert.ToString(row["ToSlotDisplay"]) + " | " +
                                        Convert.ToString(row["DeliveredBy"]) + " | " +
                                        Convert.ToDateTime(row["DeliveredAtUtc"]).ToString("MM-dd HH:mm");
                                    args.Graphics.DrawString(line, bodyFont, Brushes.Black, 35, y);
                                    y += 18;
                                    index++;
                                }
                                args.HasMorePages = index < rows.Rows.Count;
                            }
                        };
                        using (var preview = new PrintPreviewDialog())
                        {
                            preview.Document = document;
                            preview.Width = 1100;
                            preview.Height = 800;
                            preview.ShowDialog(this);
                        }
                    }
                }
                catch (Exception ex)
                {
                    XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
            }

            private void ResolveHandlingUnit()
            {
                try
                {
                    string qr = (_qr.Text ?? string.Empty).Trim();
                    if (!qr.StartsWith("FVN-HU:", StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("QR không đúng định dạng định danh thùng FVN-HU.");
                    DataTable data = _service.GetHandlingUnitForIssue(_site, qr);
                    if (data == null || data.Rows.Count == 0)
                        throw new InvalidOperationException("Không tìm thấy thùng còn tồn khả dụng tại 20-PART.");
                    DataRow first = data.Rows[0];
                    if (!string.Equals(Convert.ToString(first["PartNo"]), _part, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("Thùng thuộc linh kiện " + Convert.ToString(first["PartNo"]) +
                            ", không thuộc dòng yêu cầu " + _part + ".");
                    _resolved = data;
                    _fromSlots.Properties.DataSource = data;
                    _fromSlots.Properties.DisplayMember = "SourceDisplay";
                    _fromSlots.Properties.ValueMember = "FromSlotId";
                    _fromSlots.Properties.PopulateColumns();
                    if (_fromSlots.Properties.Columns["FromSlotId"] != null)
                        _fromSlots.Properties.Columns["FromSlotId"].Visible = false;
                    _fromSlots.Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
                    _fromSlots.EditValue = first["FromSlotId"];

                    decimal remainingInHu = Convert.ToDecimal(first["PartNotIssuedQty"]);
                    decimal availableAtSlot = Convert.ToDecimal(first["AvailableQty"]);
                    decimal max = Math.Min(_outstanding, Math.Min(remainingInHu, availableAtSlot));
                    if (max <= 0M) throw new InvalidOperationException("Thùng không còn số lượng có thể giao tại vị trí PART.");
                    _qty.Properties.MaxValue = max;
                    _qty.Value = max;
                    _hint.Text = "Thùng " + Convert.ToString(first["ContainerCode"]) +
                        " | Part " + _part + " | LOT " + Convert.ToString(first["LotNo"]) +
                        " | Đóng gói " + Convert.ToDecimal(first["PackedQty"]).ToString("N3") +
                        " | Còn tại PART " + remainingInHu.ToString("N3") +
                        " | Khả dụng vị trí " + availableAtSlot.ToString("N3") +
                        " | Phiếu còn cần " + _outstanding.ToString("N3");
                }
                catch (Exception ex)
                {
                    _resolved = null;
                    XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    _qr.Focus();
                    _qr.SelectAll();
                }
            }

            private void Accept()
            {
                try
                {
                    if (_resolved == null || _resolved.Rows.Count == 0)
                        throw new InvalidOperationException("Quét và xác nhận thông tin thùng trước khi ghi nhận.");
                    if (_fromSlots.EditValue == null || _fromSlots.EditValue == DBNull.Value)
                        throw new InvalidOperationException("Chọn vị trí nguồn của thùng tại PART.");
                    if (_toSlots.EditValue == null || _toSlots.EditValue == DBNull.Value)
                        throw new InvalidOperationException("Chọn Slot đích WIP.");
                    if (_qty.Value <= 0M || _qty.Value > _qty.Properties.MaxValue)
                        throw new InvalidOperationException("Số lượng giao vượt số lượng khả dụng của thùng.");
                    IssueNo = (_issueNo.Text ?? string.Empty).Trim();
                    HandlingUnitQrPayload = (_qr.Text ?? string.Empty).Trim();
                    FromSlotId = Convert.ToInt32(_fromSlots.EditValue);
                    ToSlotId = Convert.ToInt32(_toSlots.EditValue);
                    Quantity = _qty.Value;
                    DialogResult = DialogResult.OK;
                }
                catch (InvalidOperationException ex)
                {
                    XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
            }
        }
    }
}
