using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;
using PCTP.Shared.Models;

namespace PCTP.Modules.IfsSync
{
    /// <summary>
    /// Khai báo Kho PCTP MỚI (hệ thống): Kho luôn gắn Site + Kho IFS (+ Location IFS), không còn nhập tên Kho tự do.
    /// Site cố định theo màn hình map đang mở (hiện mã + tên từ dbo.vFVN_Site); Kho IFS và Location chọn từ danh sách đã đồng bộ từ IFS.
    /// Ghi qua MES.usp_FVN_Warehouse_Create (migration 126) trong một transaction. Rack / Slot khai báo riêng ở màn Đăng ký Rack, chỉ chọn Kho đã khai báo ở đây.
    /// </summary>
    public sealed class FormWarehouseCreate : XtraForm
    {
        private readonly string _site;
        private readonly IIfsMapCenterRepository _repository;
        private readonly TextEdit _txtSite = new TextEdit();
        private readonly LookUpEdit _lookIfsWarehouse = new LookUpEdit();
        private readonly LookUpEdit _lookArea = new LookUpEdit();
        private readonly LookUpEdit _lookLocation = new LookUpEdit();
        private readonly TextEdit _txtName = new TextEdit();
        private readonly LabelControl _hint = new LabelControl();
        private bool _nameEditedByUser;

        public int CreatedWarehouseId { get; private set; }
        public string CreatedWarehouseName { get; private set; }
        public string AreaCode => Convert.ToString(_lookArea.EditValue);

        public FormWarehouseCreate(string siteCode, IIfsMapCenterRepository repository)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("SiteCode là bắt buộc.", "siteCode");
            _site = siteCode.Trim().ToUpperInvariant();
            _repository = repository ?? throw new ArgumentNullException("repository");
            Text = "Khai báo Kho (Warehouse) mới";
            StartPosition = FormStartPosition.CenterParent;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            ClientSize = new Size(560, 340);
            BuildUi();
            Load += (s, e) => LoadLists();
        }

        private void BuildUi()
        {
            const int labelLeft = 16, editLeft = 170, editWidth = 374;

            Controls.Add(new LabelControl { Text = "Site", Left = labelLeft, Top = 22 });
            _txtSite.Left = editLeft; _txtSite.Top = 18; _txtSite.Width = editWidth;
            _txtSite.Properties.ReadOnly = true;
            Controls.Add(_txtSite);

            Controls.Add(new LabelControl { Text = "Khu vực (bắt buộc)", Left = labelLeft, Top = 62 });
            _lookArea.Left = editLeft; _lookArea.Top = 58; _lookArea.Width = editWidth;
            _lookArea.Properties.NullText = string.Empty;
            _lookArea.Properties.ShowHeader = false;
            _lookArea.Properties.SearchMode = SearchMode.AutoComplete;
            var areaList = new DataTable();
            areaList.Columns.Add("AreaCode", typeof(string));
            areaList.Columns.Add("AreaName", typeof(string));
            areaList.Rows.Add("PART", "Kho linh kiện");
            areaList.Rows.Add("WIP", "Kho sản xuất");
            areaList.Rows.Add("FG", "Kho thành phẩm");
            _lookArea.Properties.DataSource = areaList;
            _lookArea.Properties.ValueMember = "AreaCode";
            _lookArea.Properties.DisplayMember = "AreaName";
            _lookArea.Properties.Columns.Clear();
            _lookArea.Properties.Columns.Add(new LookUpColumnInfo("AreaName", "Khu vực"));
            _lookArea.EditValue = null;
            Controls.Add(_lookArea);

            Controls.Add(new LabelControl { Text = "Kho IFS (bắt buộc)", Left = labelLeft, Top = 102 });
            _lookIfsWarehouse.Left = editLeft; _lookIfsWarehouse.Top = 98; _lookIfsWarehouse.Width = editWidth;
            _lookIfsWarehouse.Properties.NullText = string.Empty;
            _lookIfsWarehouse.Properties.ShowHeader = false;
            _lookIfsWarehouse.Properties.SearchMode = SearchMode.AutoComplete;
            _lookIfsWarehouse.EditValueChanged += (s, e) => OnIfsWarehouseChanged();
            Controls.Add(_lookIfsWarehouse);

            Controls.Add(new LabelControl { Text = "Location IFS của Kho", Left = labelLeft, Top = 142 });
            _lookLocation.Left = editLeft; _lookLocation.Top = 138; _lookLocation.Width = editWidth;
            _lookLocation.Properties.NullText = string.Empty;
            _lookLocation.Properties.ShowHeader = false;
            _lookLocation.Properties.SearchMode = SearchMode.AutoComplete;
            Controls.Add(_lookLocation);

            Controls.Add(new LabelControl { Text = "Tên Kho PCTP", Left = labelLeft, Top = 182 });
            _txtName.Left = editLeft; _txtName.Top = 178; _txtName.Width = editWidth;
            _txtName.Properties.MaxLength = 200;
            _txtName.EditValueChanged += (s, e) => { if (_txtName.ContainsFocus) _nameEditedByUser = true; };
            Controls.Add(_txtName);

            _hint.Left = labelLeft; _hint.Top = 220; _hint.Width = 528; _hint.Height = 56;
            _hint.AutoSizeMode = LabelAutoSizeMode.None;
            _hint.Appearance.ForeColor = Color.FromArgb(70, 85, 100);
            _hint.Text = "Kho thuộc một khu vực PART / WIP / FG và gắn đúng một Kho IFS của Site; Location chọn trong các Location của Kho IFS đó. "
                       + "Rack / Slot khai báo ở màn Đăng ký Rack, chọn Kho đã khai báo ở đây.";
            Controls.Add(_hint);

            var ok = new SimpleButton { Text = "TẠO KHO", Left = 330, Top = 292, Width = 100, Height = 30 };
            ok.Click += (s, e) => Save();
            var cancel = new SimpleButton { Text = "HỦY", Left = 444, Top = 292, Width = 100, Height = 30, DialogResult = DialogResult.Cancel };
            Controls.Add(ok);
            Controls.Add(cancel);
            AcceptButton = ok;
            CancelButton = cancel;
        }

        private static string Cell(DataRow row, string column)
        {
            return row != null && row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]).Trim() : string.Empty;
        }

        private void LoadLists()
        {
            try
            {
                DataTable info = _repository.GetSiteInfo(_site);
                string siteName = info.Rows.Count > 0 ? Cell(info.Rows[0], "SiteName") : string.Empty;
                _txtSite.Text = _site + (siteName.Length > 0 ? " - " + siteName : string.Empty);

                // Chỉ Kho IFS CHƯA có Kho PCTP map: một Kho IFS chỉ map một Kho PCTP đang hoạt động (UX_FVN_Warehouse_IfsWarehouse).
                DataTable all = _repository.GetIfsWarehouses(_site);
                DataTable mapped = _repository.GetWarehouseMap(_site);
                var free = all.Clone();
                free.Columns.Add("Display", typeof(string));
                foreach (DataRow r in all.Rows)
                {
                    string code = Cell(r, "WarehouseCode");
                    DataRow[] used = mapped.Select("IfsWarehouseCode = '" + code.Replace("'", "''") + "' AND WarehouseId IS NOT NULL");
                    if (used.Length > 0) continue;
                    DataRow n = free.NewRow();
                    n["WarehouseCode"] = code;
                    n["Description"] = Cell(r, "Description");
                    n["Display"] = code + (Cell(r, "Description").Length > 0 ? " - " + Cell(r, "Description") : string.Empty);
                    free.Rows.Add(n);
                }
                _lookIfsWarehouse.Properties.DataSource = free;
                _lookIfsWarehouse.Properties.ValueMember = "WarehouseCode";
                _lookIfsWarehouse.Properties.DisplayMember = "Display";
                _lookIfsWarehouse.Properties.Columns.Clear();
                _lookIfsWarehouse.Properties.Columns.Add(new LookUpColumnInfo("Display", "Kho IFS"));
                if (free.Rows.Count == 0)
                    _hint.Text = "Site " + _site + " không còn Kho IFS nào chưa có Kho PCTP. Đồng bộ nhóm WAREHOUSE từ IFS (Trung tâm đồng bộ IFS) nếu cần thêm Kho IFS.";
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void OnIfsWarehouseChanged()
        {
            string ifsCode = Convert.ToString(_lookIfsWarehouse.EditValue);
            _lookLocation.EditValue = null;
            _lookLocation.Properties.DataSource = null;
            if (string.IsNullOrWhiteSpace(ifsCode)) return;

            DataRow row = (_lookIfsWarehouse.GetSelectedDataRow() as DataRowView)?.Row;
            if (!_nameEditedByUser)
            {
                string desc = Cell(row, "Description");
                _txtName.Text = desc.Length > 0 ? desc : ifsCode;
            }

            try
            {
                DataTable list = _repository.GetIfsLocations(_site, ifsCode);
                list.Columns.Add("Display", typeof(string));
                foreach (DataRow r in list.Rows)
                    r["Display"] = Cell(r, "LocationNo") + (Cell(r, "Description").Length > 0 ? " - " + Cell(r, "Description") : string.Empty);
                _lookLocation.Properties.DataSource = list;
                _lookLocation.Properties.ValueMember = "LocationNo";
                _lookLocation.Properties.DisplayMember = "Display";
                _lookLocation.Properties.Columns.Clear();
                _lookLocation.Properties.Columns.Add(new LookUpColumnInfo("Display", "Location IFS"));
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void Save()
        {
            string ifsCode = Convert.ToString(_lookIfsWarehouse.EditValue);
            string name = (_txtName.Text ?? string.Empty).Trim();
            if (string.IsNullOrWhiteSpace(ifsCode))
            {
                XtraMessageBox.Show(this, "Chọn Kho IFS cho Kho PCTP.", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                _lookIfsWarehouse.Focus();
                return;
            }
            if (name.Length == 0)
            {
                XtraMessageBox.Show(this, "Nhập tên Kho PCTP.", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                _txtName.Focus();
                return;
            }
            string location = _lookLocation.EditValue == null ? null : Convert.ToString(_lookLocation.EditValue);
            try
            {
                string area = AreaCode;
                if (area != "PART" && area != "WIP" && area != "FG")
                {
                    XtraMessageBox.Show(this, "Chọn khu vực kho (PART / WIP / FG).", Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    _lookArea.Focus();
                    return;
                }
                CreatedWarehouseId = _repository.CreateWarehouse(_site, name, area, ifsCode, location);
                CreatedWarehouseName = name;
                DialogResult = DialogResult.OK;
                Close();
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }
    }
}
