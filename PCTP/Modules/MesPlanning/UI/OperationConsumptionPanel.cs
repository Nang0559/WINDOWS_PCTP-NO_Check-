using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Security;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Tiêu hao thùng linh kiện của LOT ngay tại công đoạn. Ghi qua cùng service với tab tiêu hao cũ.</summary>
    public sealed class OperationConsumptionPanel : XtraUserControl
    {
        private readonly IProductionExecutionService _service;
        private readonly GridControl _grid = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _view = FvnGridLocalizer.Attach(new GridView());
        private readonly TextEdit _qr = new TextEdit { Width = 300 };
        private readonly LookUpEdit _slot = new LookUpEdit { Width = 220 };
        private readonly TextEdit _qty = new TextEdit { Width = 100 };
        private readonly SimpleButton _consume = new SimpleButton { Text = "GHI TIÊU HAO", Width = 140, Height = 28 };
        private readonly SimpleButton _remnant = new SimpleButton { Text = "TEM LẺ / IN LẠI", Width = 140, Height = 28 };
        private readonly LabelControl _info = new LabelControl();
        private string _key = Guid.NewGuid().ToString("N");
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

            _qr.Properties.NullValuePrompt = "Quét QR thùng linh kiện FVN v3";
            _qr.Properties.NullValuePromptShowForEmptyValue = true;
            _slot.Properties.DisplayMember = "Text";
            _slot.Properties.ValueMember = "SlotId";
            _slot.Properties.Columns.Add(new LookUpColumnInfo("Text", "Slot 30-WIP"));
            _slot.Properties.ShowHeader = false;
            _slot.Properties.NullText = "Slot nguồn 30-WIP";
            _qty.Properties.NullValuePrompt = "Số lượng";
            _qty.Properties.NullValuePromptShowForEmptyValue = true;

            EventHandler newAttempt = (s, e) => _key = Guid.NewGuid().ToString("N");
            _qr.EditValueChanged += newAttempt;
            _slot.EditValueChanged += newAttempt;
            _qty.EditValueChanged += newAttempt;
            _view.FocusedRowChanged += (s, e) => _key = Guid.NewGuid().ToString("N");
            _qr.KeyDown += (s, e) =>
            {
                if (e.KeyCode != Keys.Enter) return;
                e.Handled = true;
                e.SuppressKeyPress = true;
                Consume();
            };
            _consume.Click += (s, e) => Consume();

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
            bar.Controls.Add(_slot);
            bar.Controls.Add(_qty);
            bar.Controls.Add(_consume);
            bar.Controls.Add(_remnant);
            bar.Controls.Add(_info);
            Controls.Add(_grid);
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
                _qty.Text = string.Empty;
                _slot.EditValue = null;
                _slot.Properties.DataSource = lotId > 0 ? ProductionOutputRepository.ListWipSlots(lotId) : null;
            }
            Reload();
        }

        public void Clear()
        {
            _lotId = 0;
            _grid.DataSource = null;
            _slot.EditValue = null;
            _slot.Properties.DataSource = null;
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
                decimal need = Math.Round(Convert.ToDecimal(row["RequiredQty"]) * inputQty / planned, 6);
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
            _info.Text = view.Rows.Count == 0 ? "Công đoạn này không có linh kiện theo BOM." : "Chọn dòng linh kiện rồi quét thùng.";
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
            _consume.Enabled = _qr.Enabled = _qty.Enabled = _slot.Enabled = allowed && !_stepClosed && _lotId > 0 && _view.DataRowCount > 0;
        }

        private void Consume()
        {
            if (!_consume.Enabled) return;
            try
            {
                DataRow line = _view.GetFocusedDataRow();
                if (line == null) throw new InvalidOperationException("Chọn dòng linh kiện.");
                if (_slot.EditValue == null || _slot.EditValue == DBNull.Value)
                    throw new InvalidOperationException("Chọn Slot nguồn 30-WIP.");
                decimal qty;
                if (!decimal.TryParse(_qty.Text.Trim(), NumberStyles.Number, CultureInfo.CurrentCulture, out qty) || qty <= 0m)
                    throw new InvalidOperationException("Số lượng tiêu hao phải lớn hơn 0.");
                DataTable result = _service.ConsumeMaterialByQr(Convert.ToInt64(line["ProductionOrderMaterialId"]), _lotId,
                    _qr.Text, Convert.ToInt32(_slot.EditValue), qty, Environment.UserName, _key);
                if (result == null || result.Rows.Count == 0)
                    throw new InvalidOperationException("Đã gửi tiêu hao nhưng không nhận được kết quả để đối chiếu.");
                _key = Guid.NewGuid().ToString("N");
                _qr.Text = string.Empty;
                ComponentRemnantLabel.AfterConsume(this, result, _lotId);
                Reload();
                _info.Text = "Đã ghi nhận tiêu hao.";
                _qr.Focus();
                var handler = Consumed;
                if (handler != null) handler(this, EventArgs.Empty);
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.Message, "Tiêu hao linh kiện", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
