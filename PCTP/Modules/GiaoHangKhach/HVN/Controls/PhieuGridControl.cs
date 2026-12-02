using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraEditors.Repository;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.BandedGrid;
using DevExpress.XtraGrid.Views.Base;
using DevExpress.XtraGrid.Views.Grid;

namespace PCTP.Modules.GiaoHangKhach.HVN.Controls
{
    /// <summary>
    /// UI boundary for the normal Phiếu/Order grid area of HVN_PGH.
    ///
    /// Phase 12B:
    /// - Owns the Order GridControl and BandedGridView.
    /// - Keeps grid presentation and grid-state queries inside this boundary.
    /// - Does not own business logic or DataSource decisions.
    /// </summary>
    public class PhieuGridControl : XtraUserControl
    {
        private readonly GridControl gridCtrDONHANG;
        private readonly BandedGridView GridViewDONHANG;
        private readonly GridBand gridBandDH;

        private readonly BandedGridColumn STT;
        private readonly BandedGridColumn GIO;
        private readonly BandedGridColumn cua;
        private readonly BandedGridColumn truyen;
        private readonly BandedGridColumn mahang;
        private readonly BandedGridColumn tenhang;
        private readonly BandedGridColumn bandedGridColumn9;
        private readonly BandedGridColumn LOT;
        private readonly BandedGridColumn dovi;
        private readonly BandedGridColumn soluong;
        private readonly BandedGridColumn xe;
        private readonly BandedGridColumn Hop;
        private readonly BandedGridColumn STATUSDOC;
        private readonly BandedGridColumn STATUSCNK;
        private readonly BandedGridColumn bandedGridColumn8;
        private readonly BandedGridColumn bandedGridColumn6;
        private readonly BandedGridColumn bandedGridColumn7;
        private readonly BandedGridColumn bandedGridColumn4;

        public PhieuGridControl()
        {
            Dock = DockStyle.Fill;

            gridCtrDONHANG = new GridControl();
            GridViewDONHANG = new BandedGridView(gridCtrDONHANG);
            gridBandDH = new GridBand();

            STT = new BandedGridColumn();
            GIO = new BandedGridColumn();
            cua = new BandedGridColumn();
            truyen = new BandedGridColumn();
            mahang = new BandedGridColumn();
            tenhang = new BandedGridColumn();
            bandedGridColumn9 = new BandedGridColumn();
            LOT = new BandedGridColumn();
            dovi = new BandedGridColumn();
            soluong = new BandedGridColumn();
            xe = new BandedGridColumn();
            Hop = new BandedGridColumn();
            STATUSDOC = new BandedGridColumn();
            STATUSCNK = new BandedGridColumn();
            bandedGridColumn8 = new BandedGridColumn();
            bandedGridColumn6 = new BandedGridColumn();
            bandedGridColumn7 = new BandedGridColumn();
            bandedGridColumn4 = new BandedGridColumn();

            ConfigureGrid();
            GridViewDONHANG.CellValueChanged += GridViewDONHANG_NoteCellValueChanged;

            gridCtrDONHANG.Dock = DockStyle.Fill;
            Controls.Add(gridCtrDONHANG);
        }

        public GridControl OrderGrid { get { return gridCtrDONHANG; } }
        public BandedGridView OrderView { get { return GridViewDONHANG; } }
        public GridBand OrderBand { get { return gridBandDH; } }

        public void SetReadOnly(bool readOnly)
        {
            GridViewDONHANG.OptionsBehavior.Editable = !readOnly;
            GridViewDONHANG.OptionsBehavior.AllowAddRows = readOnly
                ? DevExpress.Utils.DefaultBoolean.False
                : DevExpress.Utils.DefaultBoolean.Default;
            GridViewDONHANG.OptionsBehavior.AllowDeleteRows = readOnly
                ? DevExpress.Utils.DefaultBoolean.False
                : DevExpress.Utils.DefaultBoolean.Default;
        }

        public void Bind(DataTable data)
        {
            gridCtrDONHANG.DataSource = data;
            GridViewDONHANG.BestFitColumns();
        }

        /// <summary>Bắn khi người dùng sửa xong ô Ghi Chú (Note) của 1 dòng: (STT, nội dung).</summary>
        public event Action<int, string> NoteEdited;

        private void GridViewDONHANG_NoteCellValueChanged(object sender, DevExpress.XtraGrid.Views.Base.CellValueChangedEventArgs e)
        {
            if (e.Column == null || !string.Equals(e.Column.FieldName, "Note", StringComparison.OrdinalIgnoreCase)) return;
            if (!int.TryParse(Convert.ToString(GridViewDONHANG.GetRowCellValue(e.RowHandle, "STT"))?.Trim(), out int stt) || stt <= 0) return;
            NoteEdited?.Invoke(stt, Convert.ToString(e.Value) ?? "");
        }

        public DataTable GetDataTable()
        {
            // Ô đang gõ (vd: Ghi Chú) chưa commit vào DataTable cho tới khi rời ô/dòng.
            // Chốt trước khi snapshot để không mất giá trị vừa nhập.
            GridViewDONHANG.CloseEditor();
            GridViewDONHANG.UpdateCurrentRow();
            return gridCtrDONHANG.DataSource as DataTable;
        }

        public void SetCaption(string caption)
        {
            gridBandDH.Caption = caption ?? string.Empty;
        }

        public void BringToFrontGrid()
        {
            gridCtrDONHANG.BringToFront();
        }

        public void DeleteSelectedRows()
        {
            GridViewDONHANG.DeleteSelectedRows();
        }

        public bool IsFocusedLotColumn()
        {
            return GridViewDONHANG.FocusedColumn != null
                && string.Equals(
                    GridViewDONHANG.FocusedColumn.FieldName,
                    "LOT",
                    StringComparison.OrdinalIgnoreCase);
        }

        public int GetFocusedQuantity()
        {
            int value;
            return int.TryParse(
                GridViewDONHANG.GetFocusedRowCellDisplayText("SOLUONG"),
                out value)
                ? value
                : 0;
        }

        public void ConfigureGiaoDbRow(DataTable danhSachMaHang)
        {
            GridViewDONHANG.AddNewRow();

            var riLookup = new RepositoryItemLookUpEdit();
            riLookup.DataSource = danhSachMaHang;
            riLookup.ValueMember = "Code";
            riLookup.DisplayMember = "Code";
            riLookup.BestFitMode = BestFitMode.BestFitResizePopup;
            riLookup.SearchMode = SearchMode.AutoSuggest;
            gridCtrDONHANG.RepositoryItems.Add(riLookup);

            var maHangColumn = GridViewDONHANG.Columns["MAHANG"];
            if (maHangColumn != null)
                maHangColumn.ColumnEdit = riLookup;

            GridViewDONHANG.BestFitColumns();

            var riCombo = new RepositoryItemComboBox();
            for (int i = 0; i <= 24; i++)
                riCombo.Items.Add(i.ToString("00"));
            gridCtrDONHANG.RepositoryItems.Add(riCombo);

            var gioGiaoColumn = GridViewDONHANG.Columns["GIOGIAO"];
            if (gioGiaoColumn != null)
                gioGiaoColumn.ColumnEdit = riCombo;
        }

        public void ApplyRowCellStyle(RowCellStyleEventArgs e)
        {
            var view = GridViewDONHANG;

            void Apply(string val, string okVal)
            {
                bool ok = val.Trim() == okVal;
                e.Appearance.BackColor = ok ? Color.Green : Color.Red;
                e.Appearance.ForeColor = Color.Yellow;
                if (ok)
                    e.Appearance.Font = new Font("Arial", 9, FontStyle.Bold);
            }

            if (e.Column.FieldName == "LOT")
            {
                string lot = view.GetRowCellDisplayText(e.RowHandle, "LOT").Trim();
                e.Appearance.BackColor = lot == "" ? Color.Red : Color.Green;
                e.Appearance.ForeColor = Color.Yellow;
                if (lot != "")
                    e.Appearance.Font = new Font("Arial", 9, FontStyle.Bold);
            }
            else if (e.Column.FieldName == "STATUS")
                Apply(view.GetRowCellDisplayText(e.RowHandle, "STATUS"), "OK");
            else if (e.Column.FieldName == "STATUSDOC")
                Apply(view.GetRowCellDisplayText(e.RowHandle, "STATUSDOC"), "OK");
        }

        public string GetFocusedMaHang()
        {
            return GridViewDONHANG.GetFocusedRowCellDisplayText("MAHANG").Trim();
        }

        public int GetFocusedStt()
        {
            string value = GridViewDONHANG.GetFocusedRowCellDisplayText("STT");
            int stt;
            return int.TryParse(value, out stt) ? stt : -1;
        }

        public string GetFocusedLot()
        {
            return GridViewDONHANG.GetFocusedRowCellDisplayText("LOT").Trim();
        }

        public string GetFocusedStatus()
        {
            return GridViewDONHANG.GetFocusedRowCellDisplayText("STATUS").Trim();
        }

        public bool IsFocusedRowConfirmed()
        {
            return string.Equals(GetFocusedStatus(), "OK", StringComparison.OrdinalIgnoreCase);
        }

        public bool HasLotToSave()
        {
            for (int i = 0; i < GridViewDONHANG.RowCount; i++)
            {
                if (GridViewDONHANG.GetRowCellDisplayText(i, "LOT").Trim() != "")
                    return true;
            }
            return false;
        }

        public bool HasUnconfirmedRows()
        {
            if (GridViewDONHANG.RowCount == 0)
                return false;

            for (int i = 0; i < GridViewDONHANG.RowCount; i++)
            {
                if (GridViewDONHANG.GetRowCellDisplayText(i, "STATUS").Trim() != "OK")
                    return true;
            }
            return false;
        }

        public void RefreshLotRow(int stt, string lot)
        {
            for (int i = 0; i < GridViewDONHANG.RowCount; i++)
            {
                string sttStr = GridViewDONHANG.GetRowCellDisplayText(i, "STT").Trim();
                int rowStt;
                if (!int.TryParse(sttStr, out rowStt) || rowStt != stt)
                    continue;

                GridViewDONHANG.SetRowCellValue(i, "LOT", lot);
                GridViewDONHANG.RefreshRow(i);
                return;
            }
        }

        public void SetupForCustomer(bool usePrivateOrderTable)
        {
            // PO_NO (IFS: MANUFACTURING_DEPARTMENT) và PO_ITEM (IFS: PATTERN_DESCRIPTION)
            // luôn hiển thị cạnh nhau cho mọi khách, không phụ thuộc bảng order riêng.
            // Trước đây PO_NO bị ẩn khi LoadTuBangRieng = false (HVN) nên grid chỉ thấy PO_ITEM.
            SetColumnVisible("PO_NO", true);
            SetColumnCaption("PO_NO", "Số PO");

            SetColumnVisible("GEAR", usePrivateOrderTable);

            if (!usePrivateOrderTable)
                return;

            SetColumnCaption("GEAR", "Gear Sử Dụng");
            SetColumnCaption("CUA", "Cửa");
            SetColumnCaption("TRUYEN", "Truyền");
            SetColumnCaption("GIOGIAO", "Giờ");
        }

        private void SetColumnVisible(string fieldName, bool visible)
        {
            var column = GridViewDONHANG.Columns.ColumnByFieldName(fieldName);
            if (column != null)
                column.Visible = visible;
        }

        private void SetColumnCaption(string fieldName, string caption)
        {
            var column = GridViewDONHANG.Columns.ColumnByFieldName(fieldName);
            if (column != null)
                column.Caption = caption;
        }

        private void ConfigureGrid()
        {
            gridCtrDONHANG.EmbeddedNavigator.Margin = new Padding(3, 2, 3, 2);
            gridCtrDONHANG.MainView = GridViewDONHANG;
            gridCtrDONHANG.Margin = new Padding(3, 2, 3, 2);
            gridCtrDONHANG.Name = "gridCtrDONHANG";
            gridCtrDONHANG.TabIndex = 4;
            gridCtrDONHANG.ViewCollection.AddRange(new BaseView[] { GridViewDONHANG });

            GridViewDONHANG.Appearance.ColumnFilterButton.Font = new Font("Tahoma", 10.2F, FontStyle.Bold);
            GridViewDONHANG.Appearance.ColumnFilterButton.Options.UseFont = true;
            GridViewDONHANG.Bands.AddRange(new[] { gridBandDH });
            GridViewDONHANG.Columns.AddRange(new[]
            {
                STT, GIO, cua, truyen, mahang, tenhang, LOT, dovi, soluong,
                xe, Hop, STATUSDOC, STATUSCNK, bandedGridColumn6,
                bandedGridColumn7, bandedGridColumn8, bandedGridColumn4,
                bandedGridColumn9
            });
            GridViewDONHANG.GridControl = gridCtrDONHANG;
            GridViewDONHANG.Name = "GridViewDONHANG";
            GridViewDONHANG.OptionsFilter.AllowMultiSelectInCheckedFilterPopup = false;
            GridViewDONHANG.OptionsFilter.ShowAllTableValuesInCheckedFilterPopup = false;
            GridViewDONHANG.OptionsSelection.CheckBoxSelectorColumnWidth = 24;
            GridViewDONHANG.OptionsSelection.CheckBoxSelectorField = "CHON";
            GridViewDONHANG.OptionsSelection.MultiSelect = true;
            GridViewDONHANG.OptionsSelection.ShowCheckBoxSelectorInColumnHeader = DevExpress.Utils.DefaultBoolean.False;

            gridBandDH.AppearanceHeader.BackColor = Color.FromArgb(128, 255, 255);
            gridBandDH.AppearanceHeader.BorderColor = Color.Red;
            gridBandDH.AppearanceHeader.Font = new Font("Times New Roman", 12F, FontStyle.Bold);
            gridBandDH.AppearanceHeader.Options.UseBackColor = true;
            gridBandDH.AppearanceHeader.Options.UseBorderColor = true;
            gridBandDH.AppearanceHeader.Options.UseFont = true;
            gridBandDH.AppearanceHeader.Options.UseTextOptions = true;
            gridBandDH.AppearanceHeader.TextOptions.HAlignment = DevExpress.Utils.HorzAlignment.Center;
            gridBandDH.AppearanceHeader.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            gridBandDH.Caption = "gridBand3";
            gridBandDH.Columns.Add(STT);
            gridBandDH.Columns.Add(GIO);
            gridBandDH.Columns.Add(cua);
            gridBandDH.Columns.Add(truyen);
            gridBandDH.Columns.Add(mahang);
            gridBandDH.Columns.Add(tenhang);
            gridBandDH.Columns.Add(bandedGridColumn9);
            gridBandDH.Columns.Add(LOT);
            gridBandDH.Columns.Add(dovi);
            gridBandDH.Columns.Add(soluong);
            gridBandDH.Columns.Add(xe);
            gridBandDH.Columns.Add(Hop);
            gridBandDH.Columns.Add(STATUSDOC);
            gridBandDH.Columns.Add(STATUSCNK);
            gridBandDH.Columns.Add(bandedGridColumn8);
            gridBandDH.Columns.Add(bandedGridColumn6);
            gridBandDH.Columns.Add(bandedGridColumn7);
            gridBandDH.Columns.Add(bandedGridColumn4);
            gridBandDH.MinWidth = 12;
            gridBandDH.Name = "gridBandDH";
            gridBandDH.RowCount = 2;
            gridBandDH.VisibleIndex = 0;
            gridBandDH.Width = 1549;

            ConfigureColumn(STT, "GSTT", "STT", 34, 12);
            STT.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
            ConfigureColumn(GIO, "Giờ", "GIOGIAO", 90, 24);
            GIO.DisplayFormat.FormatString = "HH";
            GIO.DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
            ConfigureColumn(cua, "Cửa", "CUA", 90, 24);
            ConfigureColumn(truyen, "Truyền", "TRUYEN", 90, 24);
            ConfigureColumn(mahang, "Mã hàng", "MAHANG", 90, 24);
            ConfigureColumn(tenhang, "Tên Hàng", "TENHANG", 90, 24);
            ConfigureColumn(bandedGridColumn9, "Gear Sử Dụng", "GEAR", 94, 25);
            ConfigureColumn(LOT, "Số Lô", "LOT", 90, 24);
            ConfigureColumn(dovi, "Đơn Vị", "DV", 90, 24);
            ConfigureColumn(soluong, "Số Lượng", "SOLUONG", 90, 24);
            soluong.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
            ConfigureColumn(xe, "Xe", "XE", 79, 24);
            ConfigureColumn(Hop, "Hộp", "HOP", 89, 24);
            Hop.DisplayFormat.FormatString = "n";
            Hop.DisplayFormat.FormatType = DevExpress.Utils.FormatType.Numeric;
            ConfigureColumn(STATUSDOC, "Kết Quả Đọc QRcode", "STATUSDOC", 64, 24);
            STATUSDOC.AppearanceCell.Options.UseTextOptions = true;
            STATUSDOC.AppearanceCell.TextOptions.HAlignment = DevExpress.Utils.HorzAlignment.Center;
            STATUSDOC.AppearanceCell.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            ConfigureColumn(STATUSCNK, "Trạng Thái Cập Nhập Kho", "STATUS", 117, 12);
            STATUSCNK.AppearanceCell.Options.UseTextOptions = true;
            STATUSCNK.AppearanceCell.TextOptions.HAlignment = DevExpress.Utils.HorzAlignment.Center;
            STATUSCNK.AppearanceCell.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            ConfigureColumn(bandedGridColumn8, "TT Phiếu", "TTPHIEU", 94, 25);
            ConfigureColumn(bandedGridColumn6, "PO No", "PO_NO", 94, 25);
            ConfigureColumn(bandedGridColumn7, "PO_ITEM", "PO_ITEM", 94, 25);
            ConfigureColumn(bandedGridColumn4, "Ghi Chú", "Note", 70, 29);
        }

        private static void ConfigureColumn(BandedGridColumn column, string caption, string fieldName, int width, int minWidth)
        {
            column.Caption = caption;
            column.FieldName = fieldName;
            column.MinWidth = minWidth;
            column.Visible = true;
            column.Width = width;
        }
    }
}