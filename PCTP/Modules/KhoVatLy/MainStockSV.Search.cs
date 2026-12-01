using DevExpress.XtraEditors;
using PCTP.Security;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Models;
using DevExpress.XtraEditors.Controls;
using DevExpress.XtraGrid.Views.Grid;

using System;
using System.Data;
using System.Linq;
using System.Windows.Forms;
using PCTP.Shared.Common;

namespace PCTP.Modules.KhoVatLy
{
    public partial class MainStockSV
    {

        private void BuildAreaSelector()
        {
            AuthorizationGuard.Demand("WAREHOUSE.STOCK_VIEW", "VIEW");
            string site = AppSettingsSiteContext.Default.SiteCode;
            var session = UserSession.Current;
            var scope = session.ResolveScopeValues("WAREHOUSE.STOCK_VIEW", "AREA", site);
            var areas = new System.Collections.Generic.List<WarehouseAreaInfo>();
            foreach (string code in new[] { WarehouseAreaCodes.Part, WarehouseAreaCodes.Wip, WarehouseAreaCodes.Fg })
            {
                if (scope.Unrestricted || scope.Contains(code))
                    areas.Add(new WarehouseAreaInfo { AreaCode = code, AreaName = WarehouseAreaCodes.DefaultName(code) });
            }

            // Bộ chọn khu vực nằm trong một khung dock bên trái thanh công cụ (không dùng toạ độ cố định, không đè lên nút khác).
            var host = new PanelControl
            {
                Dock = DockStyle.Left,
                Width = 270,
                BorderStyle = DevExpress.XtraEditors.Controls.BorderStyles.NoBorder
            };
            var label = new LabelControl
            {
                Text = "Khu vực",
                Location = new System.Drawing.Point(14, 17),
                AutoSizeMode = LabelAutoSizeMode.Default,
                Appearance = { Font = new System.Drawing.Font("Segoe UI", 9.5F, System.Drawing.FontStyle.Bold) }
            };
            _areaSelector = new LookUpEdit { Location = new System.Drawing.Point(76, 10), Size = new System.Drawing.Size(184, 30) };
            _areaSelector.Properties.Appearance.Font = new System.Drawing.Font("Segoe UI", 10F);
            _areaSelector.Properties.Appearance.Options.UseFont = true;
            _areaSelector.Properties.TextEditStyle = DevExpress.XtraEditors.Controls.TextEditStyles.DisableTextEditor;
            _areaSelector.Properties.NullText = "Không có quyền AREA";
            _areaSelector.Properties.DataSource = areas;
            _areaSelector.Properties.Columns.Clear();
            _areaSelector.Properties.Columns.Add(new DevExpress.XtraEditors.Controls.LookUpColumnInfo("AreaName", "Khu vực"));
            _areaSelector.Properties.DisplayMember = "AreaName";
            _areaSelector.Properties.ValueMember = "AreaCode";
            _areaSelector.Properties.ShowHeader = false;
            _areaSelector.Enabled = areas.Count > 0;
            _initializingAreaSelector = true;
            if (areas.Count > 0) _areaSelector.EditValue = areas[0].AreaCode;
            _selectedAreaCode = areas.Count > 0 ? areas[0].AreaCode : null;
            _initializingAreaSelector = false;
            _areaSelector.EditValueChanged += AreaSelector_EditValueChanged;
            host.Controls.Add(label);
            host.Controls.Add(_areaSelector);
            panelTop.Controls.Add(host);
            // Dock Left được xử lý từ chỉ số cao xuống 0: đặt ở 0 để khung này nằm ngay sau nút "ĐK Mã (KT Nhập)".
            panelTop.Controls.SetChildIndex(host, 0);
        }

        private async void AreaSelector_EditValueChanged(object sender, EventArgs e)
        {
            if (_initializingAreaSelector) return;
            string area = Convert.ToString(_areaSelector.EditValue);
            if (string.IsNullOrWhiteSpace(area)) return;
            _selectedAreaCode = area;
            _currentSelectedSlotData = null;
            _currentFilterTemCode = string.Empty;
            if (isFirstShown)
            {
                await LoadAllWarehouses();
                InitPEditInput(forceRefresh: true);
            }
        }

        private void FilterSlotByTemCode(string temCode)
        {
            _currentFilterTemCode = temCode;
            pnlMain.Invalidate();
        }

        private void EnsurePEditInputEditable()
        {
            // GridLookUpEdit can be configured as popup-only by the designer/theme.
            // Force Standard so the user can type ItemCode/TemCode directly.
            PEditInput.Properties.TextEditStyle = TextEditStyles.Standard;
            PEditInput.Properties.ImmediatePopup = true;
        }

        private void InitPEditInput(bool forceRefresh = false)
        {
            EnsurePEditInputEditable();

            if (!forceRefresh && _cachedPEditData != null && (DateTime.Now - _cacheTime).TotalSeconds < CACHE_SECONDS)
            {
                BindPEditInput(_cachedPEditData);
                return;
            }

            _cachedPEditData = FilterLookupToVisibleArea(_slotService.GetOccupiedSlotsForLookup());
            _cacheTime = DateTime.Now;
            BindPEditInput(_cachedPEditData);
        }

        private DataTable FilterLookupToVisibleArea(DataTable source)
        {
            if (source == null || !source.Columns.Contains("WhName")) return source ?? new DataTable();
            var visibleWarehouses = new System.Collections.Generic.HashSet<string>(
                _rackLayouts.Select(r => r.RackData == null ? string.Empty : r.RackData.WarehouseName),
                StringComparer.OrdinalIgnoreCase);
            DataTable filtered = source.Clone();
            foreach (DataRow row in source.Rows)
                if (visibleWarehouses.Contains(Convert.ToString(row["WhName"])))
                    filtered.ImportRow(row);
            return filtered;
        }

        private void BindPEditInput(DataTable dt)
        {
            EnsurePEditInputEditable();

            PEditInput.Properties.DataSource = null;
            PEditInput.Properties.DataSource = dt;
            PEditInput.Properties.DisplayMember = "ItemCode";
            PEditInput.Properties.ValueMember = "ItemCode";

            GridView view = PEditInput.Properties.View as GridView;
            if (view == null) return;

            view.Columns.Clear();
            view.Columns.AddVisible("WhName", "Kho");
            view.Columns.AddVisible("RackName", "Rack");
            view.Columns.AddVisible("SlotNumber", "Vị trí");
            view.Columns.AddVisible("LotNo", "Lot No");
            view.Columns.AddVisible("TemCode", "TemCode");
            view.Columns.AddVisible("ItemCode", "Mã Item");
            view.Columns.AddVisible("ImportDate", "Ngày nhập");
            view.Columns["ImportDate"].DisplayFormat.FormatType = DevExpress.Utils.FormatType.DateTime;
            view.Columns["ImportDate"].DisplayFormat.FormatString = "yyyy-MM-dd";
        }

        private void PEditInput_TextChanged(object sender, EventArgs e)
        {
            EnsurePEditInputEditable();

            GridView view = PEditInput.Properties.View as GridView;
            if (view == null) return;

            string keyword = PEditInput.Text?.ToUpperInvariant().Trim() ?? string.Empty;

            if (keyword.Contains(":"))
            {
                view.ActiveFilterString = string.Empty;
                PEditInput.ClosePopup();
                return;
            }

            if (keyword.Length >= 1)
            {
                // Escape apostrophes before composing the DevExpress filter string.
                string escaped = keyword.Replace("'", "''");
                view.ActiveFilterString = $"[ItemCode] LIKE '{escaped}%'";
                PEditInput.ShowPopup();
            }
            else
            {
                view.ActiveFilterString = string.Empty;
                PEditInput.ClosePopup();
            }
        }

        private void PEditInput_Closed(object sender, ClosedEventArgs e)
        {
            if (e.CloseMode == PopupCloseMode.Normal)
            {
                GridView view = PEditInput.Properties.View as GridView;
                if (view != null && view.FocusedRowHandle >= 0)
                {
                    DataRow row = view.GetDataRow(view.FocusedRowHandle);
                    if (row != null)
                    {
                        string temCode = row["TemCode"]?.ToString();
                        if (!string.IsNullOrEmpty(temCode))
                            FilterSlotByTemCode(temCode);
                    }
                }
            }
        }

        private void PEditInput_KeyDown(object sender, KeyEventArgs e)
        {
            EnsurePEditInputEditable();

            if (e.KeyCode == Keys.Enter)
            {
                string input = PEditInput.Text.Trim();
                if (input.Contains(":"))
                {
                    var parts = input.Split(':');
                    if (parts.Length >= 5)
                    {
                        string temcode = parts.Last() + parts[4] + "-" + parts[3];
                        FilterSlotByTemCode(temcode);
                        e.Handled = true;
                    }
                    else
                    {
                        MessageBox.Show("Mã QR không đúng định dạng cấu trúc.");
                    }
                    e.Handled = true;
                    e.SuppressKeyPress = true;
                    PEditInput.Text = "";
                    PEditInput.EditValue = null;
                }
                else
                {
                    // Typed ItemCode: select the first filtered result and apply its TemCode.
                    GridView view = PEditInput.Properties.View as GridView;
                    if (view != null && view.FocusedRowHandle >= 0)
                    {
                        DataRow row = view.GetDataRow(view.FocusedRowHandle);
                        if (row != null)
                        {
                            string temCode = row["TemCode"]?.ToString();
                            if (!string.IsNullOrEmpty(temCode))
                                FilterSlotByTemCode(temCode);
                        }
                    }

                    PEditInput.ClosePopup();
                    PEditInput.SelectAll();
                    e.Handled = true;
                    e.SuppressKeyPress = true;
                }
            }
        }

        private void GridView_KeyDown(object sender, KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Enter)
            {
                if (PEditInput.Properties.View != null && PEditInput.Properties.View.FocusedRowHandle >= 0)
                {
                    DataRow row = PEditInput.Properties.View.GetFocusedDataRow();
                    if (row != null)
                        FilterSlotByTemCode(row["TemCode"]?.ToString());
                }
                PEditInput.ClosePopup();
                e.Handled = true;
                e.SuppressKeyPress = true;
            }
        }

        private void PEditInput_MouseClick(object sender, MouseEventArgs e)
        {
            EnsurePEditInputEditable();
            InitPEditInput();
            PEditInput.Focus();
        }

        private void btnReset_Click(object sender, EventArgs e)
        {
            _currentFilterTemCode = "";
            _currentSelectedSlotData = null;
            pnlMain.Invalidate();
        }
    }
}
