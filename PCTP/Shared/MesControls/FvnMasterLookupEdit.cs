using System;
using System.Data;
using DevExpress.XtraEditors;
using DevExpress.XtraEditors.Controls;

namespace PCTP.Shared.MesControls
{
    /// <summary>
    /// Lớp nền của các ô chọn dữ liệu gốc chuẩn (Chuyền, Bộ phận, Ca, Máy) của MỘT Site, cùng vai trò với
    /// <see cref="FvnSiteLookupEdit"/> cho Site: chỉ cho CHỌN trong danh mục (<c>DisableTextEditor</c>), không gõ tay.
    /// Nguồn là <see cref="FvnMasterDataDirectory"/> (chỉ dòng đang hoạt động). Nạp bằng <see cref="Load"/> (một truy vấn)
    /// hoặc <see cref="LoadFrom"/> (form đã đọc bảng một lần và chia cho nhiều ô).
    /// <para>Giá trị đọc/ghi qua <see cref="Code"/> (chuỗi rỗng = "tất cả"/để trống, chỉ khi <see cref="AllowEmpty"/>).
    /// Gán mã không có trong danh mục (bản ghi cũ) vẫn hiển thị nhưng <see cref="IsKnownCode"/> = false để form chặn lưu.
    /// <see cref="CodeChanged"/> phát khi mã đổi (người dùng chọn, gán <see cref="Code"/> hoặc bộ lọc làm mất mã cũ);
    /// nạp danh mục bằng <see cref="LoadFrom"/> không phát sự kiện.</para>
    /// </summary>
    public abstract class FvnMasterLookupEdit : LookUpEdit
    {
        private readonly string _codeColumn;
        private readonly string _displayColumn;
        private DataTable _master;
        private DataTable _view;
        private bool _loading;
        private bool _allowEmpty;
        private string _emptyText;

        public event EventHandler CodeChanged;

        /// <summary>Thông điệp lỗi của lần nạp gần nhất (rỗng nếu nạp được).</summary>
        public string LastError { get; private set; }

        /// <summary>Số mục thật trong danh mục (không tính dòng "tất cả" và dòng mã cũ).</summary>
        public int ItemCount { get; private set; }

        protected FvnMasterLookupEdit(string codeColumn, string displayColumn, string emptyText, params LookUpColumnInfo[] columns)
        {
            _codeColumn = codeColumn;
            _displayColumn = displayColumn;
            _emptyText = emptyText ?? string.Empty;
            LastError = string.Empty;
            Properties.NullText = _emptyText;
            Properties.TextEditStyle = TextEditStyles.DisableTextEditor;
            Properties.ValueMember = codeColumn;
            Properties.DisplayMember = displayColumn;
            Properties.ShowHeader = true;
            Properties.PopupWidth = 340;
            Properties.DropDownRows = 10;
            if (columns != null) Properties.Columns.AddRange(columns);
            EditValueChanged += (s, e) => { if (!_loading) RaiseCodeChanged(); };
        }

        /// <summary>True: có dòng "tất cả/để trống" (mã rỗng). Mặc định false = bắt buộc chọn một mục.</summary>
        [System.ComponentModel.DefaultValue(false)]
        public bool AllowEmpty
        {
            get { return _allowEmpty; }
            set { if (_allowEmpty == value) return; _allowEmpty = value; Rebuild(Code, true); }
        }

        /// <summary>Chữ của dòng mã rỗng (và chữ hiện khi chưa chọn).</summary>
        [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
        public string EmptyText
        {
            get { return _emptyText; }
            set { _emptyText = value ?? string.Empty; Properties.NullText = _emptyText; Rebuild(Code, true); }
        }

        /// <summary>Mã đang chọn; rỗng khi chưa chọn hoặc đang chọn dòng "tất cả".</summary>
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
                string stored = FvnLookupModel.Find(_view, _codeColumn, code);
                if (stored != null) { EditValue = stored; return; }
                if (code.Length == 0) { EditValue = _allowEmpty ? (object)string.Empty : null; return; }
                string before = Code;
                Rebuild(code, true);
                if (!string.Equals(before, Code, StringComparison.OrdinalIgnoreCase)) RaiseCodeChanged();
            }
        }

        /// <summary>True khi chưa chọn mã nào hoặc mã đang chọn nằm trong danh mục hiện tại (đã áp bộ lọc).</summary>
        public bool IsKnownCode
        {
            get
            {
                string code = Code;
                return code.Length == 0 || FvnLookupModel.Find(FvnLookupModel.Build(_master, _codeColumn, _displayColumn, false, null, IncludeRow, null), _codeColumn, code) != null;
            }
        }

        /// <summary>Nạp danh mục của Site bằng một truy vấn. Trả về số mục; lỗi được ghi vào <see cref="LastError"/>.</summary>
        public int Load(string siteCode)
        {
            try { return LoadFrom(Fetch(siteCode)); }
            catch (Exception ex)
            {
                LoadFrom(null);
                LastError = ex.Message;
                return 0;
            }
        }

        /// <summary>Nạp từ bảng <see cref="FvnMasterDataDirectory"/> đã đọc sẵn (ô giữ bản sao riêng). Giữ lựa chọn hiện tại nếu còn.</summary>
        public int LoadFrom(DataTable master)
        {
            LastError = string.Empty;
            _master = master;
            string keep = Code;
            Rebuild(keep, false);
            ItemCount = FvnLookupModel.CountReal(_master, _codeColumn);
            return ItemCount;
        }

        protected abstract DataTable Fetch(string siteCode);

        /// <summary>Điều kiện giữ một dòng master trong danh sách (bộ lọc phụ thuộc như Chuyền → Bộ phận).</summary>
        protected virtual bool IncludeRow(DataRow row) { return true; }

        /// <summary>Dựng lại danh sách sau khi bộ lọc đổi; mã đang chọn không còn thuộc bộ lọc thì bị bỏ chọn và phát <see cref="CodeChanged"/>.</summary>
        protected void Refilter()
        {
            string before = Code;
            Rebuild(before, false);
            if (!string.Equals(before, Code, StringComparison.OrdinalIgnoreCase)) RaiseCodeChanged();
        }

        private void Rebuild(string wanted, bool keepUnknown)
        {
            _loading = true;
            try
            {
                wanted = (wanted ?? string.Empty).Trim();
                _view = FvnLookupModel.Build(_master, _codeColumn, _displayColumn, _allowEmpty, _emptyText, IncludeRow, null);
                if (keepUnknown && wanted.Length > 0 && FvnLookupModel.Find(_view, _codeColumn, wanted) == null)
                    _view = FvnLookupModel.Build(_master, _codeColumn, _displayColumn, _allowEmpty, _emptyText, IncludeRow, wanted);
                Properties.DataSource = _view;
                string stored = FvnLookupModel.Find(_view, _codeColumn, wanted);
                EditValue = stored != null ? (object)stored : (_allowEmpty ? (object)string.Empty : null);
            }
            finally { _loading = false; }
        }

        private void RaiseCodeChanged()
        {
            EventHandler handler = CodeChanged;
            if (handler != null) handler(this, EventArgs.Empty);
        }

        protected static string Cell(DataRow row, string column)
        {
            return row != null && row.Table.Columns.Contains(column) && !row.IsNull(column)
                ? (Convert.ToString(row[column]) ?? string.Empty).Trim() : string.Empty;
        }
    }

    /// <summary>Ô chọn Chuyền (<c>dbo.FVN_ProductionLine</c>, mã 3 ký tự dùng trong mã LOT) của một Site.</summary>
    public sealed class FvnProductionLineLookupEdit : FvnMasterLookupEdit
    {
        public FvnProductionLineLookupEdit()
            : base("LineCode", "LineDisplay", "(Tất cả chuyền)",
                new LookUpColumnInfo("LineCode", "Chuyền", 60),
                new LookUpColumnInfo("LineName", "Tên chuyền", 240))
        { }

        protected override DataTable Fetch(string siteCode) { return FvnMasterDataDirectory.ProductionLines(siteCode); }
    }

    /// <summary>Ô chọn Chuyền IFS (<c>IFS.FVN_ProductionLine</c>, mã như FACE_ASSY) của một Site: mã khớp với chuyền của kế hoạch sản xuất. Khác <see cref="FvnProductionLineLookupEdit"/> (mã LOT 3 ký tự).</summary>
    public sealed class FvnIfsProductionLineLookupEdit : FvnMasterLookupEdit
    {
        public FvnIfsProductionLineLookupEdit()
            : base("LineCode", "LineDisplay", "(Tất cả chuyền)",
                new LookUpColumnInfo("LineCode", "Chuyền IFS", 90),
                new LookUpColumnInfo("LineName", "Mô tả", 240))
        { }

        protected override DataTable Fetch(string siteCode) { return FvnMasterDataDirectory.IfsProductionLines(siteCode); }
    }

    /// <summary>Ô chọn Công đoạn (OperationNo trên dòng BOM IFS) của một Site.</summary>
    public sealed class FvnBomOperationLookupEdit : FvnMasterLookupEdit
    {
        public FvnBomOperationLookupEdit()
            : base("OperationNo", "OperationNo", "(Tất cả công đoạn)",
                new LookUpColumnInfo("OperationNo", "Công đoạn", 120))
        { }

        protected override DataTable Fetch(string siteCode) { return FvnMasterDataDirectory.BomOperations(siteCode); }
    }

    /// <summary>
    /// Ô chọn Bộ phận (<c>dbo.FVN_ProductionDepartment</c>, mã 4 ký tự) của một Site. Mỗi bộ phận thuộc đúng một chuyền,
    /// nên đặt <see cref="LineFilter"/> để chỉ hiện bộ phận của chuyền đang chọn.
    /// </summary>
    public sealed class FvnDepartmentLookupEdit : FvnMasterLookupEdit
    {
        private string _lineFilter = string.Empty;

        public FvnDepartmentLookupEdit()
            : base("DepartmentCode", "DepartmentDisplay", "(Tất cả bộ phận)",
                new LookUpColumnInfo("DepartmentCode", "Bộ phận", 70),
                new LookUpColumnInfo("DepartmentName", "Tên bộ phận", 200),
                new LookUpColumnInfo("LineCode", "Chuyền", 55))
        { }

        /// <summary>Mã chuyền để lọc bộ phận; rỗng = mọi chuyền. Mã bộ phận đang chọn không thuộc chuyền mới sẽ bị bỏ chọn.</summary>
        [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
        public string LineFilter
        {
            get { return _lineFilter; }
            set
            {
                string line = (value ?? string.Empty).Trim();
                if (string.Equals(_lineFilter, line, StringComparison.OrdinalIgnoreCase)) return;
                _lineFilter = line;
                Refilter();
            }
        }

        /// <summary>Mã chuyền chứa bộ phận đang chọn (rỗng khi chưa chọn bộ phận).</summary>
        public string LineOfSelected
        {
            get
            {
                DataTable view = Properties.DataSource as DataTable;
                string code = Code;
                if (view == null || code.Length == 0) return string.Empty;
                foreach (DataRow row in view.Rows)
                    if (string.Equals(Cell(row, "DepartmentCode"), code, StringComparison.OrdinalIgnoreCase)) return Cell(row, "LineCode");
                return string.Empty;
            }
        }

        protected override bool IncludeRow(DataRow row)
        {
            return _lineFilter.Length == 0 || string.Equals(Cell(row, "LineCode"), _lineFilter, StringComparison.OrdinalIgnoreCase);
        }

        protected override DataTable Fetch(string siteCode) { return FvnMasterDataDirectory.Departments(siteCode); }
    }

    /// <summary>Ô chọn Ca (<c>MES.FVN_ProductionShift</c>) của một Site. Mã rỗng = không ca (ca hành chính).</summary>
    public sealed class FvnShiftLookupEdit : FvnMasterLookupEdit
    {
        public FvnShiftLookupEdit()
            : base("ShiftCode", "ShiftDisplay", "(Không ca)",
                new LookUpColumnInfo("ShiftCode", "Ca", 60),
                new LookUpColumnInfo("ShiftName", "Tên ca", 240))
        { }

        protected override DataTable Fetch(string siteCode) { return FvnMasterDataDirectory.Shifts(siteCode); }
    }

    /// <summary>
    /// Ô chọn Máy (mã 4 ký tự, <c>MES.FVN_ProductionLotMachineCodeMap</c>) của một Site, lọc theo Chuyền và Bộ phận.
    /// Mã rỗng = để hệ thống tự lấy máy theo Bộ phận + Chuyền.
    /// </summary>
    public sealed class FvnMachineLookupEdit : FvnMasterLookupEdit
    {
        private string _lineFilter = string.Empty;
        private string _departmentFilter = string.Empty;

        public FvnMachineLookupEdit()
            : base("MachineCode", "MachineDisplay", "(Tự lấy theo Bộ phận + Chuyền)",
                new LookUpColumnInfo("MachineDisplay", "Máy", 300))
        { }

        [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
        public string LineFilter
        {
            get { return _lineFilter; }
            set { SetFilter(ref _lineFilter, value); }
        }

        [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
        public string DepartmentFilter
        {
            get { return _departmentFilter; }
            set { SetFilter(ref _departmentFilter, value); }
        }

        private void SetFilter(ref string field, string value)
        {
            string text = (value ?? string.Empty).Trim();
            if (string.Equals(field, text, StringComparison.OrdinalIgnoreCase)) return;
            field = text;
            Refilter();
        }

        protected override bool IncludeRow(DataRow row)
        {
            return (_lineFilter.Length == 0 || string.Equals(Cell(row, "LotLineCode"), _lineFilter, StringComparison.OrdinalIgnoreCase))
                && (_departmentFilter.Length == 0 || string.Equals(Cell(row, "DepartmentCode"), _departmentFilter, StringComparison.OrdinalIgnoreCase));
        }

        protected override DataTable Fetch(string siteCode) { return FvnMasterDataDirectory.Machines(siteCode); }
    }
}
