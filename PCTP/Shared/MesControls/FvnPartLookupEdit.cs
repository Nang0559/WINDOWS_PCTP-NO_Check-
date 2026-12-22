using System;
using System.Data;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;

namespace PCTP.Shared.MesControls
{
    /// <summary>
    /// Ô chọn Part chuẩn: IFS Inventory Part (<c>IFS.FVN_InventoryPart</c>) của MỘT Site, thay cho ô nhập PartNo gõ tay.
    /// Danh sách Part dài nên dùng lưới có hàng lọc ngay trong popup; ô chính khóa gõ tay (<c>DisableTextEditor</c>).
    /// Cùng cách dùng với <see cref="FvnMasterLookupEdit"/>: <see cref="Load"/> / <see cref="LoadFrom"/>, <see cref="Code"/> là PartNo,
    /// <see cref="AllowEmpty"/> cho dòng "mọi part", <see cref="IsKnownCode"/>, <see cref="CodeChanged"/>.
    /// </summary>
    public sealed class FvnPartLookupEdit : GridLookUpEdit
    {
        private const string CodeColumn = "PartNo";
        private const string DisplayColumn = "PartDisplay";
        private DataTable _master;
        private DataTable _view;
        private bool _loading;
        private bool _allowEmpty;
        private string _emptyText = "(Mọi part)";

        public event EventHandler CodeChanged;

        public string LastError { get; private set; }

        public int ItemCount { get; private set; }

        public FvnPartLookupEdit()
        {
            LastError = string.Empty;
            Properties.NullText = _emptyText;
            Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            Properties.ValueMember = CodeColumn;
            Properties.DisplayMember = DisplayColumn;
            Properties.PopupFormWidth = 640;
            Properties.View.OptionsView.ShowGroupPanel = false;
            Properties.View.OptionsView.ShowAutoFilterRow = true;
            Properties.View.OptionsBehavior.Editable = false;
            EditValueChanged += (s, e) => { if (!_loading) RaiseCodeChanged(); };
        }

        [System.ComponentModel.DefaultValue(false)]
        public bool AllowEmpty
        {
            get { return _allowEmpty; }
            set { if (_allowEmpty == value) return; _allowEmpty = value; Rebuild(Code, true); }
        }

        [System.ComponentModel.DefaultValue("(Mọi part)")]
        public string EmptyText
        {
            get { return _emptyText; }
            set { _emptyText = value ?? string.Empty; Properties.NullText = _emptyText; Rebuild(Code, true); }
        }

        /// <summary>PartNo đang chọn; rỗng khi chưa chọn hoặc đang chọn dòng "mọi part".</summary>
        [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
        public string Code
        {
            get
            {
                object value = EditValue;
                if (value == null || value == DBNull.Value) return string.Empty;
                return (Convert.ToString(value) ?? string.Empty).Trim();
            }
            set
            {
                string code = (value ?? string.Empty).Trim();
                string stored = FvnLookupModel.Find(_view, CodeColumn, code);
                if (stored != null) { EditValue = stored; return; }
                if (code.Length == 0) { EditValue = _allowEmpty ? (object)string.Empty : null; return; }
                string before = Code;
                Rebuild(code, true);
                if (!string.Equals(before, Code, StringComparison.OrdinalIgnoreCase)) RaiseCodeChanged();
            }
        }

        /// <summary>True khi chưa chọn Part hoặc PartNo đang chọn có trong danh mục của Site.</summary>
        public bool IsKnownCode
        {
            get
            {
                string code = Code;
                return code.Length == 0 || FvnLookupModel.Find(_master, CodeColumn, code) != null;
            }
        }

        public int Load(string siteCode)
        {
            try { return LoadFrom(FvnMasterDataDirectory.Parts(siteCode)); }
            catch (Exception ex)
            {
                LoadFrom(null);
                LastError = ex.Message;
                return 0;
            }
        }

        public int LoadFrom(DataTable master)
        {
            LastError = string.Empty;
            _master = master;
            Rebuild(Code, false);
            ItemCount = FvnLookupModel.CountReal(_master, CodeColumn);
            return ItemCount;
        }

        private void Rebuild(string wanted, bool keepUnknown)
        {
            _loading = true;
            try
            {
                wanted = (wanted ?? string.Empty).Trim();
                _view = FvnLookupModel.Build(_master, CodeColumn, DisplayColumn, _allowEmpty, _emptyText, null, null);
                if (keepUnknown && wanted.Length > 0 && FvnLookupModel.Find(_view, CodeColumn, wanted) == null)
                    _view = FvnLookupModel.Build(_master, CodeColumn, DisplayColumn, _allowEmpty, _emptyText, null, wanted);
                Properties.DataSource = _view;
                Properties.View.Columns.Clear();
                Properties.View.Columns.AddVisible(DisplayColumn, "Part No");
                if (_view.Columns.Contains("Description")) Properties.View.Columns.AddVisible("Description", "Mô tả");
                if (_view.Columns.Contains("UnitMeas")) Properties.View.Columns.AddVisible("UnitMeas", "ĐVT");
                if (_view.Columns.Contains("PartStatus")) Properties.View.Columns.AddVisible("PartStatus", "Trạng thái");
                if (_view.Columns.Contains("AvailableQty")) Properties.View.Columns.AddVisible("AvailableQty", "Tồn khả dụng");
                if (_view.Columns.Contains("AvailableLots")) Properties.View.Columns.AddVisible("AvailableLots", "LOT đang có tồn");
                string stored = FvnLookupModel.Find(_view, CodeColumn, wanted);
                EditValue = stored != null ? (object)stored : (_allowEmpty ? (object)string.Empty : null);
            }
            finally { _loading = false; }
        }

        private void RaiseCodeChanged()
        {
            EventHandler handler = CodeChanged;
            if (handler != null) handler(this, EventArgs.Empty);
        }
    }
}
