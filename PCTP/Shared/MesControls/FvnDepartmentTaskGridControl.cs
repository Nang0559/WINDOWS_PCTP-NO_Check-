using System.Windows.Forms;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;

namespace PCTP.Shared.MesControls
{
    /// <summary>
    /// Reusable read-only department task list. Business scope, task labels and commands
    /// remain supplied by the calling application service/form; this control cannot post changes.
    /// </summary>
    public sealed class FvnDepartmentTaskGridControl : DevExpress.XtraEditors.XtraUserControl
    {
        public GridControl Grid { get; private set; }
        public GridView View { get; private set; }

        public FvnDepartmentTaskGridControl()
        {
            Dock = DockStyle.Fill;
            Grid = new GridControl { Dock = DockStyle.Fill };
            View = FvnGridLocalizer.Attach(new GridView(Grid));
            Grid.MainView = View;
            Grid.ViewCollection.Add(View);
            View.OptionsBehavior.Editable = false;
            View.OptionsBehavior.ReadOnly = true;
            View.OptionsView.ShowGroupPanel = false;
            View.OptionsView.ShowAutoFilterRow = true;
            View.OptionsView.ShowIndicator = true;
            View.OptionsView.ColumnAutoWidth = false;
            View.OptionsSelection.MultiSelect = false;
            View.OptionsSelection.EnableAppearanceFocusedCell = false;
            // Header có thể xuống dòng (LOT / trạng thái / cảnh báo) thay vì bị cắt ngang.
            View.Appearance.HeaderPanel.Options.UseTextOptions = true;
            View.Appearance.HeaderPanel.TextOptions.WordWrap = DevExpress.Utils.WordWrap.Wrap;
            View.ColumnPanelRowHeight = 42;
            View.FocusRectStyle = DrawFocusRectStyle.RowFocus;
            Controls.Add(Grid);
        }

        /// <summary>
        /// True khi con trỏ đang nằm trên một dòng dữ liệu (RowHandle &gt;= 0). Dùng trong handler DoubleClick để header,
        /// dòng lọc tự động, cột indicator, mép cột (auto-fit) và vùng trống không kích hoạt thao tác mở màn khác.
        /// </summary>
        public bool IsOverDataRow()
        {
            var hit = View.CalcHitInfo(Grid.PointToClient(Control.MousePosition));
            return hit != null && hit.InRow && hit.RowHandle >= 0;
        }

        public void Bind(object dataSource)
        {
            Grid.DataSource = dataSource;
        }
    }
}
