using System;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using PCTP.Shared.MesControls;

namespace PCTP.Modules.IfsSync
{
    /// <summary>Chỉ xem: mã sản xuất → Location / Kho nhận sau sản xuất. Sửa dữ liệu tại IFS hoặc màn Map Kho.</summary>
    public sealed class FormPartProductionDestination : XtraForm
    {
        public FormPartProductionDestination(string siteCode, IIfsMapCenterRepository repository)
        {
            Text = "Kho nhận sau sản xuất - Site " + siteCode;
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1100, 640);

            var grid = new GridControl { Dock = DockStyle.Fill };
            var view = FvnGridLocalizer.Attach(new GridView(grid));
            grid.MainView = view;
            grid.ViewCollection.Add(view);
            view.OptionsBehavior.Editable = false;
            view.OptionsView.ShowAutoFilterRow = true;
            Controls.Add(grid);

            Load += (s, e) =>
            {
                grid.DataSource = repository.GetPartProductionDestination(siteCode);
                string[,] captions =
                {
                    { "PartNo", "Mã hàng" }, { "ReceiptStatus", "Trạng thái" },
                    { "ReceiptLocationNo", "Location nhận (MANUFACTURING)" }, { "ReceiptIfsWarehouseCode", "Kho IFS" },
                    { "ReceiptWarehouseName", "Kho PCTP" }, { "ReceiptAreaCode", "Vùng" },
                    { "PickingLocationNo", "Location PICKING (tham khảo)" }, { "SyncedAtUtc", "Đồng bộ (UTC)" }
                };
                for (int i = 0; i < captions.GetLength(0); i++)
                    if (view.Columns[captions[i, 0]] != null) view.Columns[captions[i, 0]].Caption = captions[i, 1];
            };
        }
    }
}
