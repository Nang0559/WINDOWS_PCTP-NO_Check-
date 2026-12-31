using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Data;
using System.Data.SqlClient;
using System.Drawing;
using System.Globalization;
using System.Linq;
using System.Media;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraEditors.Repository;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Security;
using PCTP.Shared.Labels;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Một tem thùng trên tab chi tiết: đang chờ ghi (sửa được) hoặc đã ghi sổ (chỉ đọc).</summary>
    internal sealed class ScannedCarton
    {
        public string Status { get; set; }
        public string PartNo { get; set; }
        public string LotNo { get; set; }
        public string ContainerCode { get; set; }
        public decimal LabelQty { get; set; }
        public decimal UsedQty { get; set; }
        public decimal RemainQty { get { return Posted ? PostedRemainQty : AvailableQty - UsedQty; } }
        public int? SlotId { get; set; }

        internal bool Posted;
        internal bool Locked;
        internal string Qr;
        internal string Key;
        internal long HandlingUnitId;
        internal long MaterialId;
        internal decimal AvailableQty;
        internal decimal PostedRemainQty;
        /// <summary>Người dùng đã tự sửa SL đã dùng: không tự chia lại theo demand.</summary>
        internal bool Manual;
    }

    /// <summary>Hỏi xác nhận khi dùng phần dư thùng của lệnh khác; SQL vẫn là nơi chặn cuối cùng.</summary>
    internal static class CrossOrderConsumeGate
    {
        public static bool Allow(IWin32Window owner, string qrRawValue, long productionLotId)
        {
            string qr = (qrRawValue ?? string.Empty).Trim();
            if (qr.Length == 0 || productionLotId <= 0) return true;
            DataRow info = ProductionConsoleRepository.CheckCrossOrderConsume(qr, productionLotId);
            if (info == null || Convert.ToDecimal(info["RemainingQty"]) <= 0m) return true;
            string message = "Thùng này được cấp cho dòng kế hoạch khác (" + Convert.ToString(info["OriginPlanLines"]) +
                "). Còn tại WIP: " + Convert.ToDecimal(info["RemainingQty"]).ToString("#,##0.###", CultureInfo.CurrentCulture) +
                ".\nDùng phần còn dư cho lệnh đang chọn?";
            if (XtraMessageBox.Show(owner, message, "Dùng thùng chéo lệnh", MessageBoxButtons.YesNo,
                    MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2) != DialogResult.Yes) return false;
            ProductionConsoleRepository.ConfirmCrossOrderConsume(qr, productionLotId);
            return true;
        }
    }

    /// <summary>
    /// Trần tiêu hao theo đúng công thức của guard 61302 (216/217): tổng CONSUME của dòng vật tư lệnh + SL mới
    /// không vượt RequiredQty * (1 + CONSUME_TOLERANCE_PCT / 100). UI chỉ báo sớm; SQL vẫn là nơi quyết định.
    /// </summary>
    internal static class ConsumeLimit
    {
        internal sealed class Line
        {
            public string PartNo;
            public string Uom;
            public decimal Required;
            public decimal Consumed;
            public decimal TolPct;
            public decimal Cap { get { return Required * (1m + TolPct / 100m); } }
        }

        private const string Sql = @"
SELECT m.ProductionOrderMaterialId, m.ComponentPartNo, m.UomCode, m.RequiredQty,
       ISNULL((SELECT SUM(t.Quantity)
               FROM MES.FVN_MaterialExecutionEvent e
               JOIN MES.FVN_InventoryTransaction t ON t.InventoryTransactionId=e.InventoryTransactionId
               WHERE e.ProductionOrderMaterialId=m.ProductionOrderMaterialId AND e.EventType='CONSUME'),0) AS ConsumedQty,
       CONVERT(decimal(9,4),ISNULL((SELECT p.NumericValue FROM MES.FVN_ProductionGuardPolicy p
               WHERE p.PolicyKey='CONSUME_TOLERANCE_PCT'),0)) AS TolPct
FROM MES.FVN_ProductionLot l
JOIN MES.FVN_ProductionOrderMaterial m ON m.ProductionOrderId=l.ProductionOrderId
WHERE l.ProductionLotId=@ProductionLotId;";

        public static Dictionary<long, Line> Load(long productionLotId)
        {
            var result = new Dictionary<long, Line>();
            using (var cn = new SqlConnection(PCTP.ClassSQL.SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(Sql, cn) { CommandTimeout = 60 })
            {
                cmd.Parameters.Add("@ProductionLotId", SqlDbType.BigInt).Value = productionLotId;
                cn.Open();
                using (var r = cmd.ExecuteReader())
                    while (r.Read())
                        result[Convert.ToInt64(r["ProductionOrderMaterialId"])] = new Line
                        {
                            PartNo = Convert.ToString(r["ComponentPartNo"]),
                            Uom = Convert.ToString(r["UomCode"]),
                            Required = Convert.ToDecimal(r["RequiredQty"]),
                            Consumed = Convert.ToDecimal(r["ConsumedQty"]),
                            TolPct = Convert.ToDecimal(r["TolPct"])
                        };
            }
            return result;
        }

        /// <summary>Trả null nếu trong ngưỡng, ngược lại trả câu báo chặn.</summary>
        public static string Check(Dictionary<long, Line> lines, long materialId, decimal quantity)
        {
            Line line;
            if (quantity <= 0m || !lines.TryGetValue(materialId, out line)) return null;
            if (line.Consumed + quantity <= line.Cap) return null;
            return "KHÔNG ĐƯỢC BẮN THỪA " + line.PartNo + ": định mức " + N(line.Required) +
                ", dung sai " + N(line.TolPct) + "%, đã ghi " + N(line.Consumed) +
                ", chỉ còn được ghi " + N(Math.Max(0m, line.Cap - line.Consumed)) +
                " nhưng đang nhập " + N(quantity) + " " + line.Uom + ".";
        }

        public const string OverHint =
            "Quyền APPROVE không vượt được mức này. Giảm SL đã dùng, hoặc xin điều chỉnh định mức lệnh / dung sai.";

        /// <summary>Dịch lỗi của usp_FVN_ProductionMaterial_Consume sang tiếng Việt.</summary>
        public static string Translate(Exception ex)
        {
            var sql = ex as SqlException;
            switch (sql == null ? 0 : sql.Number)
            {
                case 61300: return "Lệnh sản xuất không ở trạng thái cho phép tiêu hao (cần RELEASED/RUNNING). (lỗi 61300)";
                case 61301: return "Mã linh kiện của thùng không khớp dòng vật tư của lệnh. (lỗi 61301)";
                case 61302: return "KHÔNG ĐƯỢC BẮN THỪA: tổng tiêu hao vượt định mức lệnh cộng dung sai (có thể máy khác vừa ghi). " +
                    OverHint + " (lỗi 61302)";
                default: return ex.Message;
            }
        }

        private static string N(decimal value)
        {
            return value.ToString("#,##0.######", CultureInfo.CurrentCulture);
        }
    }

    /// <summary>Tiêu hao thùng linh kiện của LOT ngay tại công đoạn. Ghi qua cùng service với tab tiêu hao cũ.</summary>
    public sealed class OperationConsumptionPanel : XtraUserControl
    {
        private readonly IProductionExecutionService _service;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());
        private readonly TextEdit _qr = new TextEdit { Width = 300 };
        private readonly GridControl _detailGrid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _detail = FvnGridLocalizer.Attach(new GridView());
        private readonly RepositoryItemLookUpEdit _slotEditor = new RepositoryItemLookUpEdit();
        private readonly XtraTabControl _tabs = new XtraTabControl { Dock = DockStyle.Fill };
        private readonly SimpleButton _discard = new SimpleButton { Text = "BỎ DÒNG CHỜ", Width = 120, Height = 28 };
        /// <summary>Tem đã quét nhưng chưa ghi sổ, giữ riêng theo LOT khi chuyển qua lại.</summary>
        private readonly Dictionary<long, List<ScannedCarton>> _pending = new Dictionary<long, List<ScannedCarton>>();
        private BindingList<ScannedCarton> _rows = new BindingList<ScannedCarton>();
        private bool _busy;
        private readonly SimpleButton _consume = new SimpleButton { Text = "GHI TIÊU HAO", Width = 140, Height = 28 };
        private readonly SimpleButton _remnant = new SimpleButton { Text = "TEM LẺ / IN LẠI", Width = 140, Height = 28 };
        private readonly LabelControl _info = new LabelControl();
        private readonly LabelControl _over = new LabelControl { Visible = false };
        private Dictionary<long, ConsumeLimit.Line> _limits = new Dictionary<long, ConsumeLimit.Line>();
        private long _lotId;
        private string _operationNo = string.Empty;
        private bool _isFinalStep;
        private bool _stepClosed;

        public long LotId { get { return _lotId; } }
        private HashSet<string> _routingOperations = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        /// <summary>Phát sau mỗi lần tiêu hao thành công.</summary>
        public event EventHandler Consumed;

        public OperationConsumptionPanel(IProductionExecutionService service)
        {
            _service = service ?? throw new ArgumentNullException(nameof(service));
            _grid.MainView = _view;
            _grid.ViewCollection.Add(_view);
            _view.OptionsBehavior.Editable = false;
            _view.OptionsView.ShowGroupPanel = false;

            _qr.Properties.NullValuePrompt = "Quét liên tục QR FVN3C|...";
            _qr.Properties.NullValuePromptShowForEmptyValue = true;
            _slotEditor.DisplayMember = "Text";
            _slotEditor.ValueMember = "SlotId";
            _slotEditor.Columns.Add(new LookUpColumnInfo("Text", "Slot 30-WIP"));
            _slotEditor.ShowHeader = false;
            _slotEditor.NullText = "(chọn slot)";
            _detailGrid.RepositoryItems.Add(_slotEditor);
            _detailGrid.MainView = _detail;
            _detailGrid.ViewCollection.Add(_detail);
            _detail.OptionsView.ShowGroupPanel = false;
            _detail.ShowingEditor += (s, e) =>
            {
                var row = _detail.GetFocusedRow() as ScannedCarton;
                e.Cancel = _busy || row == null || row.Posted || row.Locked;
            };
            _detail.CellValueChanged += (s, e) =>
            {
                var row = _detail.GetRow(e.RowHandle) as ScannedCarton;
                if (row == null) return;
                row.Key = Guid.NewGuid().ToString("N");
                if (e.Column.FieldName == "UsedQty") row.Manual = true;
                Reallocate();
                _detail.RefreshData();
                ApplyEnabled();
            };

            _qr.KeyDown += (s, e) =>
            {
                string text = null;
                if (e.KeyCode == Keys.Enter) text = _qr.Text;
                else if (e.Control && e.KeyCode == Keys.V && Clipboard.GetText().Contains("\n")) text = Clipboard.GetText();
                else return;
                e.Handled = true;
                e.SuppressKeyPress = true;
                Scan(text);
            };
            _consume.Click += (s, e) => Consume();
            _discard.Click += (s, e) =>
            {
                var row = _detail.GetFocusedRow() as ScannedCarton;
                if (_busy || row == null || row.Posted) return;
                if (row.Locked && XtraMessageBox.Show(this, "Chưa rõ tem này đã ghi sổ hay chưa. Bạn đã đối chiếu và muốn bỏ?",
                        "Tiêu hao linh kiện", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes) return;
                Pending().Remove(row);
                BindDetail();
            };

            _remnant.Click += (s, e) =>
            {
                try { if (_lotId > 0) ComponentRemnantLabel.ShowList(this, _lotId); }
                catch (Exception ex)
                {
                    XtraMessageBox.Show(this, ex.Message, "Tem lẻ linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                }
            };

            var bar = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, WrapContents = true };
            bar.Controls.Add(_qr);
            bar.Controls.Add(_consume);
            bar.Controls.Add(_discard);
            bar.Controls.Add(_info);
            _over.Appearance.ForeColor = Color.Firebrick;
            bar.Controls.Add(_over);
            XtraTabPage summary = _tabs.TabPages.Add("Tổng hợp");
            summary.Controls.Add(_grid);
            XtraTabPage detail = _tabs.TabPages.Add("Chi tiết tem đã dùng");
            detail.Controls.Add(_detailGrid);
            // Tem lẻ / trả thùng là tem linh kiện đầu vào: chỉ nằm ở tab chi tiết tem đã dùng.
            var detailBar = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, WrapContents = true };
            detailBar.Controls.Add(_remnant);
            detail.Controls.Add(detailBar);
            Controls.Add(_tabs);
            Controls.Add(bar);
            ApplyEnabled();
        }

        public void LoadFor(long lotId, string operationNo, bool isFinalStep, IEnumerable<string> routingOperations, bool stepClosed)
        {
            _stepClosed = stepClosed;
            bool lotChanged = lotId != _lotId;
            _lotId = lotId;
            _operationNo = (operationNo ?? string.Empty).Trim();
            _isFinalStep = isFinalStep;
            _routingOperations = new HashSet<string>(
                (routingOperations ?? Enumerable.Empty<string>()).Select(x => (x ?? string.Empty).Trim()),
                StringComparer.OrdinalIgnoreCase);
            if (lotChanged)
            {
                _qr.Text = string.Empty;
                _slotEditor.DataSource = lotId > 0 ? ProductionOutputRepository.ListWipSlots(lotId) : null;
            }
            Reload();
        }

        public void Clear()
        {
            _lotId = 0;
            _limits.Clear();
            _grid.DataSource = null;
            _slotEditor.DataSource = null;
            _rows = new BindingList<ScannedCarton>();
            _detailGrid.DataSource = _rows;
            _info.Text = "Chọn công đoạn để xem linh kiện cần tiêu hao.";
            ApplyEnabled();
        }

        /// <summary>Đọc lại SQL rồi trả về các dòng còn thiếu cho LOT ứng với InputQty đang xác nhận.</summary>
        public List<string> FindShortages(decimal inputQty)
        {
            var result = new List<string>();
            if (_lotId <= 0 || inputQty <= 0m) return result;
            foreach (DataRow row in ProductionConsoleRepository.ListLotMaterials(_lotId).Rows)
            {
                if (Convert.ToBoolean(row["IsBackflush"])) continue;
                // Dòng chưa gán công đoạn (hoặc công đoạn không có trong routing) chỉ kiểm ở công đoạn cuối.
                if (!(MatchesStep(row) || (Unassigned(row) && _isFinalStep))) continue;
                decimal planned = Convert.ToDecimal(row["OrderPlannedQty"]);
                if (planned <= 0m) continue;
                decimal need = Math.Round(Convert.ToDecimal(row["RequiredQty"]) * inputQty / planned, 6,
                    MidpointRounding.AwayFromZero); // khớp ROUND của SQL 446
                decimal done = Convert.ToDecimal(row["LotConsumedQty"]);
                if (done < need)
                    result.Add(Convert.ToString(row["ComponentPartNo"]) + ": thiếu " +
                        (need - done).ToString("#,##0.###", CultureInfo.CurrentCulture) + " " + Convert.ToString(row["UomCode"]));
            }
            return result;
        }

        private string RowOperation(DataRow row)
        {
            return Convert.ToString(row["OperationNo"]).Trim();
        }

        private bool MatchesStep(DataRow row)
        {
            return string.Equals(RowOperation(row), _operationNo, StringComparison.OrdinalIgnoreCase);
        }

        private bool Unassigned(DataRow row)
        {
            string op = RowOperation(row);
            return op.Length == 0 || !_routingOperations.Contains(op);
        }

        private void Reload()
        {
            if (_lotId <= 0) { Clear(); return; }
            DataTable source = ProductionConsoleRepository.ListLotMaterials(_lotId);
            _limits = ConsumeLimit.Load(_lotId);
            var view = source.Clone();
            view.Columns.Add("StepText", typeof(string));
            foreach (DataRow row in source.Rows)
            {
                if (!MatchesStep(row) && !Unassigned(row)) continue;
                view.ImportRow(row);
                view.Rows[view.Rows.Count - 1]["StepText"] = MatchesStep(row) ? RowOperation(row) : "(chưa gán công đoạn)";
            }
            int focused = _view.FocusedRowHandle;
            _grid.DataSource = view;
            _view.PopulateColumns();
            Column("ProductionOrderMaterialId", null, -1);
            Column("OperationNo", null, -1);
            Column("OrderPlannedQty", null, -1);
            Column("ComponentPartNo", "Linh kiện", 0);
            Column("StepText", "Công đoạn", 1);
            Column("RequiredQty", "Định mức lệnh", 2);
            Column("LotConsumedQty", "Đã tiêu hao (LOT)", 3);
            Column("OrderConsumedQty", "Đã tiêu hao (lệnh)", 4);
            Column("UomCode", "ĐVT", 5);
            Column("IsBackflush", "Backflush", 6);
            _view.BestFitColumns();
            if (focused >= 0 && focused < _view.DataRowCount) _view.FocusedRowHandle = focused;
            BindDetail();
            _info.Text = view.Rows.Count == 0 ? "Công đoạn này không có linh kiện theo BOM." : "Quét tem, kiểm tra SL rồi bấm GHI TIÊU HAO.";
            ApplyEnabled();
        }

        private void Column(string field, string caption, int index)
        {
            var column = _view.Columns[field];
            if (column == null) return;
            if (index < 0) { column.Visible = false; return; }
            column.Caption = caption;
            column.VisibleIndex = index;
        }

        private void ApplyEnabled()
        {
            bool allowed = UserSession.Current != null && UserSession.Current.HasPermission("MES.PRODUCTION_EXECUTION", "CONFIRM");
            _remnant.Enabled = allowed && _lotId > 0; // in lại được cả khi công đoạn đã đóng
            _qr.Enabled = _discard.Enabled = allowed && !_stepClosed && _lotId > 0 && _view.DataRowCount > 0;
            // Vượt trần chỉ khóa nút ghi; vẫn quét, sửa SL và bỏ dòng được.
            string over = _lotId > 0 ? FindOverText() : null;
            _over.Text = over ?? string.Empty;
            _over.Visible = over != null;
            _consume.Enabled = _qr.Enabled && over == null;
        }

        /// <summary>
        /// Cộng các dòng chờ theo dòng vật tư. Bỏ dòng Locked (chưa rõ đã ghi hay chưa) để không tính hai lần;
        /// khi gửi lại, SQL tự quyết định.
        /// </summary>
        private string FindOverText()
        {
            List<ScannedCarton> list;
            if (!_pending.TryGetValue(_lotId, out list)) return null;
            string[] errors = list.Where(x => !x.Locked)
                .GroupBy(x => x.MaterialId)
                .Select(g => ConsumeLimit.Check(_limits, g.Key, g.Sum(x => x.UsedQty)))
                .Where(x => x != null).ToArray();
            return errors.Length == 0 ? null
                : string.Join(Environment.NewLine, errors) + Environment.NewLine + ConsumeLimit.OverHint;
        }

        private List<ScannedCarton> Pending()
        {
            List<ScannedCarton> list;
            if (!_pending.TryGetValue(_lotId, out list)) _pending[_lotId] = list = new List<ScannedCarton>();
            return list;
        }

        private void BindDetail()
        {
            Reallocate();
            var rows = new BindingList<ScannedCarton>(Pending().ToList());
            foreach (DataRow r in ProductionConsoleRepository.ListLotConsumedCartons(_lotId).Rows)
                rows.Add(new ScannedCarton
                {
                    Posted = true,
                    Status = "Đã ghi",
                    PartNo = Convert.ToString(r["PartNo"]),
                    LotNo = Convert.ToString(r["LotNo"]),
                    ContainerCode = Convert.ToString(r["ContainerCode"]),
                    LabelQty = r["PackedQty"] == DBNull.Value ? 0m : Convert.ToDecimal(r["PackedQty"]),
                    UsedQty = Convert.ToDecimal(r["Quantity"]),
                    PostedRemainQty = r["WipRemainingQty"] == DBNull.Value ? 0m : Convert.ToDecimal(r["WipRemainingQty"]),
                    SlotId = r["FromSlotId"] == DBNull.Value ? (int?)null : Convert.ToInt32(r["FromSlotId"])
                });
            _rows = rows;
            _detailGrid.DataSource = _rows;
            _detail.PopulateColumns();
            string[] fields = { "Status", "PartNo", "LotNo", "ContainerCode", "LabelQty", "UsedQty", "RemainQty", "SlotId" };
            string[] captions = { "Trạng thái", "Linh kiện", "LotNo", "Mã thùng (HU)", "SL tem", "SL đã dùng", "SL còn lại", "Slot 30-WIP" };
            foreach (DevExpress.XtraGrid.Columns.GridColumn column in _detail.Columns)
            {
                int index = Array.IndexOf(fields, column.FieldName);
                column.Visible = index >= 0;
                if (index < 0) continue;
                column.Caption = captions[index];
                column.VisibleIndex = index;
                column.OptionsColumn.AllowEdit = column.FieldName == "UsedQty" || column.FieldName == "SlotId";
                if (column.FieldName == "SlotId") column.ColumnEdit = _slotEditor;
            }
            _detail.BestFitColumns();
            _tabs.TabPages[1].Text = "Chi tiết tem đã dùng" + (Pending().Count > 0 ? " (" + Pending().Count + " chờ ghi)" : string.Empty);
            ApplyEnabled();
        }

        private void Say(string message, bool error)
        {
            _info.Appearance.ForeColor = error ? Color.Firebrick : Color.DarkGreen;
            _info.Text = message;
            if (error) SystemSounds.Hand.Play();
        }

        /// <summary>Chỉ đưa tem vào danh sách chờ, chưa ghi sổ. Lỗi không mở hộp thoại để không chặn máy quét.</summary>
        private void Scan(string text)
        {
            if (!_qr.Enabled || _busy) return;
            var errors = new List<string>();
            int added = 0;
            int oldFormat = 0;
            foreach (string raw in (text ?? string.Empty).Split(new[] { '\r', '\n' }, StringSplitOptions.RemoveEmptyEntries))
            {
                string qr = raw.Trim();
                if (qr.Length == 0) continue;
                try
                {
                    if (!WarehouseVoucherRules.IsHandlingUnitQr(qr))
                        throw new InvalidOperationException("Không phải QR thùng linh kiện.");
                    // FVN| (JSON) là chuẩn cũ: chỉ nhận khi còn đúng là QR hiện hành của một thùng trong CSDL.
                    bool isOldFormat = qr.StartsWith(FvnLabelCodec.Prefix, StringComparison.OrdinalIgnoreCase);
                    DataTable found = ProductionConsoleRepository.ResolveCartonForConsume(qr, _lotId);
                    if (found.Rows.Count == 0 && isOldFormat)
                        throw new InvalidOperationException("Tem cũ FVN| không còn hiệu lực. Quét tem FVN3C| đang dán trên thùng.");
                    if (found.Rows.Count == 0)
                        throw new InvalidOperationException("Không tìm thấy thùng (sai Site, hoặc tem cũ đã được thay bằng tem lẻ).");
                    if (found.Rows.Count > 1)
                        throw new InvalidOperationException("Thùng nhiều LOT chưa hỗ trợ quét hàng loạt.");
                    DataRow hu = found.Rows[0];
                    long huId = Convert.ToInt64(hu["HandlingUnitId"]);
                    if (Pending().Any(x => x.HandlingUnitId == huId))
                        throw new InvalidOperationException("Tem này đã có trong danh sách chờ.");
                    decimal available = Convert.ToDecimal(hu["WipRemainingQty"]);
                    if (available <= 0m) throw new InvalidOperationException("Thùng đã hết số lượng tại WIP.");
                    string part = Convert.ToString(hu["PartNo"]);
                    var lines = ((DataTable)_grid.DataSource).Rows.Cast<DataRow>()
                        .Where(x => string.Equals(Convert.ToString(x["ComponentPartNo"]), part, StringComparison.OrdinalIgnoreCase))
                        .OrderByDescending(x => OpenDemand(x) - PendingUsed(Convert.ToInt64(x["ProductionOrderMaterialId"])) > 0m)
                        .ToList();
                    if (lines.Count == 0) throw new InvalidOperationException(part + " không thuộc linh kiện của công đoạn này.");
                    Pending().Add(new ScannedCarton
                    {
                        Status = "Chờ ghi",
                        Qr = qr,
                        Key = Guid.NewGuid().ToString("N"),
                        HandlingUnitId = huId,
                        MaterialId = Convert.ToInt64(lines[0]["ProductionOrderMaterialId"]),
                        PartNo = part,
                        LotNo = Convert.ToString(hu["LotNo"]),
                        ContainerCode = Convert.ToString(hu["ContainerCode"]),
                        LabelQty = Convert.ToDecimal(hu["LabelQty"]),
                        AvailableQty = available,
                        UsedQty = 0m, // Reallocate() trong BindDetail tính theo demand còn lại của lệnh
                        SlotId = hu["SlotId"] == DBNull.Value ? (int?)null : Convert.ToInt32(hu["SlotId"])
                    });
                    Reallocate();
                    added++;
                    if (isOldFormat) oldFormat++;
                }
                catch (Exception ex)
                {
                    errors.Add((qr.Length > 40 ? qr.Substring(0, 40) + "..." : qr) + ": " + ex.Message);
                }
            }
            _qr.Text = string.Empty;
            try
            {
                if (added > 0) { BindDetail(); _tabs.SelectedTabPageIndex = 1; }
            }
            catch (Exception ex) { errors.Add(ex.Message); }
            if (errors.Count > 0) Say(string.Join(Environment.NewLine, errors.ToArray()), true);
            else if (oldFormat > 0) Say("Đã nhận " + added + " tem, CHƯA ghi sổ. CẢNH BÁO: " + oldFormat +
                " tem chuẩn cũ FVN| (dùng dở sẽ được thay bằng tem lẻ FVN3C|).", true);
            else Say("Đã nhận " + added + " tem, CHƯA ghi sổ.", false);
            _qr.Focus();
        }

        private static decimal OpenDemand(DataRow line)
        {
            return Math.Max(0m, Math.Round(Convert.ToDecimal(line["RequiredQty"]) - Convert.ToDecimal(line["OrderConsumedQty"]), 6));
        }

        private decimal PendingUsed(long materialId)
        {
            return Pending().Where(x => x.MaterialId == materialId).Sum(x => x.UsedQty);
        }

        /// <summary>
        /// Chia demand còn lại của lệnh cho các tem chờ ghi theo thứ tự quét: mỗi thùng chỉ lấy phần còn thiếu,
        /// phần thừa thành tem lẻ. Tem đã sửa tay hoặc chưa rõ kết quả giữ nguyên và được trừ trước.
        /// </summary>
        private void Reallocate()
        {
            var table = _grid.DataSource as DataTable;
            if (table == null) return;
            foreach (DataRow line in table.Rows)
            {
                long materialId = Convert.ToInt64(line["ProductionOrderMaterialId"]);
                List<ScannedCarton> rows = Pending().Where(x => x.MaterialId == materialId).ToList();
                decimal open = OpenDemand(line) - rows.Where(x => x.Manual || x.Locked).Sum(x => x.UsedQty);
                foreach (ScannedCarton row in rows)
                {
                    if (row.Locked) continue;
                    if (!row.Manual)
                    {
                        row.UsedQty = Math.Max(0m, Math.Min(row.AvailableQty, open));
                        open -= row.UsedQty;
                    }
                    row.Status = PendingStatus(row, row.Manual && open < 0m);
                }
            }
        }

        private static string PendingStatus(ScannedCarton row, bool overDemand)
        {
            if (row.UsedQty <= 0m) return "Đủ demand - giữ nguyên thùng, trả về";
            string text = row.UsedQty < row.AvailableQty
                ? "Chờ ghi - sẽ in tem lẻ " + row.RemainQty.ToString("#,##0.###", CultureInfo.CurrentCulture)
                : "Chờ ghi - dùng hết";
            return overDemand ? text + " (VƯỢT demand)" : text;
        }

        private void Consume()
        {
            if (!_consume.Enabled || _busy) return;
            _detail.PostEditor();
            _detail.UpdateCurrentRow();
            List<ScannedCarton> pending = Pending();
            if (pending.Count == 0) { Say("Chưa có tem chờ ghi.", true); return; }
            // Đọc lại demand: máy khác có thể vừa ghi. Số tự chia thay đổi thì dừng cho người dùng xem lại.
            string before = string.Join("|", pending.Select(x => x.UsedQty.ToString(CultureInfo.InvariantCulture)).ToArray());
            try { Reload(); }
            catch (Exception ex) { Say("Không đọc lại được demand: " + ex.Message, true); return; }
            if (before != string.Join("|", pending.Select(x => x.UsedQty.ToString(CultureInfo.InvariantCulture)).ToArray()))
            {
                Say("Demand của lệnh đã thay đổi, SL đã dùng được tính lại. Kiểm tra rồi bấm GHI TIÊU HAO lần nữa.", true);
                return;
            }
            string over = FindOverText();
            if (over != null)
            {
                ApplyEnabled();
                XtraMessageBox.Show(this, over, "Tiêu hao linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }
            if (pending.All(x => x.UsedQty == 0m))
            {
                Say("Lệnh đã đủ demand, không có gì cần ghi. Trả các thùng về, tem hiện tại vẫn dùng được.", true);
                return;
            }
            ScannedCarton bad = pending.FirstOrDefault(x => x.UsedQty < 0m || x.UsedQty > x.AvailableQty ||
                (x.UsedQty > 0m && x.SlotId == null));
            if (bad != null)
            {
                Say(bad.ContainerCode + ": chọn Slot và nhập SL đã dùng lớn hơn 0, không quá " + bad.AvailableQty.ToString("#,##0.###") + ".", true);
                return;
            }

            _busy = true;
            _consume.Enabled = false;
            long lotId = _lotId;
            var errors = new List<string>();
            var partials = new List<DataTable>();
            int done = 0;
            try
            {
                foreach (ScannedCarton row in pending.Where(x => x.UsedQty > 0m).ToList())
                {
                    bool sent = false;
                    try
                    {
                        // Lần gửi lại (Locked) giữ nguyên key, không hỏi lại.
                        if (!row.Locked && !CrossOrderConsumeGate.Allow(this, row.Qr, lotId)) continue;
                        sent = true;
                        DataTable result = _service.ConsumeMaterialByQr(row.MaterialId, lotId, row.Qr,
                            row.SlotId.Value, row.UsedQty, Environment.UserName, row.Key);
                        if (result == null || result.Rows.Count == 0)
                            throw new InvalidOperationException("Không nhận được kết quả để đối chiếu.");
                        pending.Remove(row);
                        partials.Add(result);
                        done++;
                    }
                    catch (Exception ex)
                    {
                        var sql = ex as SqlException;
                        bool rejected = !sent || (sql != null && sql.Number >= 50000) ||
                            ex is ArgumentException || ex is UnauthorizedAccessException;
                        row.Locked = !rejected;
                        row.Status = rejected ? "Bị từ chối" : "CHƯA RÕ - bấm ghi lại";
                        errors.Add(row.ContainerCode + ": " + ConsumeLimit.Translate(ex) +
                            (sql != null && sql.Number == 60061 && ex.Message.Contains("tách HU")
                                ? " (CSDL chưa áp migration 455.)" : string.Empty));
                    }
                }
                // Ghi xong hết mới in: tem lẻ (447) giữ nguyên HU/LotNo, cấp LabelId mới, khóa QR cũ.
                // Gom mọi thùng còn dư vào một lượt in.
                ComponentRemnantLabel.AfterConsume(this, partials, lotId);
                if (errors.Count == 0) pending.RemoveAll(x => x.UsedQty == 0m);
                Reload();
                var handler = Consumed;
                if (done > 0 && handler != null) handler(this, EventArgs.Empty);
            }
            catch (Exception ex) { errors.Add("Đã ghi " + done + " tem. Không làm mới được màn hình: " + ex.Message); }
            finally
            {
                _busy = false;
                ApplyEnabled();
            }
            Say("Đã ghi nhận " + done + " tem." + (errors.Count > 0 ? " " + errors.Count + " lỗi." : string.Empty),
                errors.Count > 0);
            if (errors.Count > 0)
                XtraMessageBox.Show(this, string.Join(Environment.NewLine, errors.ToArray()), "Tiêu hao linh kiện",
                    MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }

    }
}
