using System;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>Read-only workflow timeline for plan, order, operation and delivery genealogy.</summary>
    public sealed class FormProductionWorkflowTimeline : XtraForm
    {
        private readonly IProductionWorkflowService _service;
        private readonly ComboBoxEdit _entityType = new ComboBoxEdit();
        private readonly TextEdit _entityId = new TextEdit();
        private readonly SimpleButton _copyCorrelationId = new SimpleButton();
        private readonly PCTP.Shared.MesControls.FvnWorkflowTimelineControl _timeline =
            new PCTP.Shared.MesControls.FvnWorkflowTimelineControl();

        public FormProductionWorkflowTimeline(IProductionWorkflowService service)
        {
            // Entity-specific VIEW permission and Site scope are enforced by the workflow service at query time.
            _service = service ?? throw new ArgumentNullException(nameof(service));
            Text = "MES - Workflow / truy vết giao hàng";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1120, 700);
            MinimumSize = new Size(900, 520);
            BuildUi();
        }

        private void BuildUi()
        {
            var root = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                Padding = new Padding(12),
                ColumnCount = 1,
                RowCount = 2
            };
            root.RowStyles.Add(new RowStyle(SizeType.Absolute, 58));
            root.RowStyles.Add(new RowStyle(SizeType.Percent, 100));

            var header = new TableLayoutPanel
            {
                Dock = DockStyle.Fill,
                ColumnCount = 7,
                RowCount = 1,
                Padding = new Padding(4, 6, 4, 4),
                Margin = new Padding(0)
            };
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 72));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 145));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 32));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 150));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 116));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 94));
            header.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));

            _entityType.Dock = DockStyle.Fill;
            _entityType.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _entityType.Properties.Items.AddRange(new object[] { "PLAN", "ORDER", "OPERATION", "DELIVERY" });
            _entityType.SelectedIndex = 0;
            _entityType.SelectedIndexChanged += EntityTypeChanged;

            _entityId.Dock = DockStyle.Fill;
            _entityId.Properties.NullValuePrompt = "Nhập ID";
            var toolTip = new ToolTip { AutoPopDelay = 12000, InitialDelay = 350, ReshowDelay = 100 };
            toolTip.SetToolTip(_entityId,
                "PLAN / ORDER: ID đối tượng. OPERATION: ProductionLotId. DELIVERY: DeliveryRowId.");

            var load = new SimpleButton { Text = "Tải lịch sử", Dock = DockStyle.Fill, MinimumSize = new Size(100, 32) };
            load.Click += LoadClick;
            var clear = new SimpleButton { Text = "Xóa lọc", Dock = DockStyle.Fill, MinimumSize = new Size(82, 32) };
            clear.Click += ClearClick;
            _copyCorrelationId.Text = "Sao chép Correlation Id";
            _copyCorrelationId.Dock = DockStyle.Fill;
            _copyCorrelationId.MinimumSize = new Size(168, 32);
            _copyCorrelationId.Click += CopyCorrelationIdClick;

            header.Controls.Add(new LabelControl { Text = "Đối tượng", AutoSize = true, Anchor = AnchorStyles.Left }, 0, 0);
            header.Controls.Add(_entityType, 1, 0);
            header.Controls.Add(new LabelControl { Text = "ID", AutoSize = true, Anchor = AnchorStyles.Left }, 2, 0);
            header.Controls.Add(_entityId, 3, 0);
            header.Controls.Add(load, 4, 0);
            header.Controls.Add(clear, 5, 0);
            header.Controls.Add(_copyCorrelationId, 6, 0);

            _timeline.Dock = DockStyle.Fill;
            root.Controls.Add(header, 0, 0);
            root.Controls.Add(_timeline, 0, 1);
            Controls.Add(root);
        }

        public void SetEntity(string entityType, long entityId)
        {
            _entityType.SelectedIndex = string.Equals(entityType, "PLAN", StringComparison.OrdinalIgnoreCase) ? 0 :
                string.Equals(entityType, "ORDER", StringComparison.OrdinalIgnoreCase) ? 1 :
                string.Equals(entityType, "OPERATION", StringComparison.OrdinalIgnoreCase) ? 2 : 3;
            _entityId.Text = entityId.ToString();
            LoadClick(this, EventArgs.Empty);
        }

        private void EntityTypeChanged(object sender, EventArgs e)
        {
            string type = Convert.ToString(_entityType.EditValue);
            string idKind = string.Equals(type, "OPERATION", StringComparison.OrdinalIgnoreCase)
                ? "ProductionLotId"
                : string.Equals(type, "DELIVERY", StringComparison.OrdinalIgnoreCase)
                    ? "DeliveryRowId"
                    : "ID đối tượng";
            _entityId.Properties.NullValuePrompt = idKind;
        }

        private void LoadClick(object sender, EventArgs e)
        {
            try
            {
                long id;
                if (!long.TryParse((_entityId.Text ?? string.Empty).Trim(), out id) || id <= 0)
                    throw new InvalidOperationException("ID phải là số nguyên dương.");
                if (_entityType.SelectedIndex < 0)
                    throw new InvalidOperationException("Chọn loại đối tượng.");
                string type = Convert.ToString(_entityType.EditValue);
                _timeline.Bind(_service.GetTimeline(type, id), type, id);
            }
            catch (Exception ex)
            {
                _timeline.Clear(ex.Message);
                XtraMessageBox.Show(this, ex.Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void ClearClick(object sender, EventArgs e)
        {
            _entityType.SelectedIndex = 0;
            _entityId.Text = string.Empty;
            _timeline.Clear("Nhập ID rồi chọn Tải lịch sử.");
        }

        private void CopyCorrelationIdClick(object sender, EventArgs e)
        {
            string correlationId = _timeline.SelectedCorrelationId;
            if (string.IsNullOrWhiteSpace(correlationId))
            {
                XtraMessageBox.Show(this, "Sự kiện đang chọn không có Correlation Id.", Text,
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            Clipboard.SetText(correlationId);
        }
    }
}
