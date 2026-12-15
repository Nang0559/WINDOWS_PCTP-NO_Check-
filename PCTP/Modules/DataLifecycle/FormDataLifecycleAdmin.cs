using System;
using System.Data;
using System.Drawing;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraGrid;
using DevExpress.XtraGrid.Views.Grid;
using DevExpress.XtraTab;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Common;

namespace PCTP.Modules.DataLifecycle
{
    /// <summary>Quản trị vòng đời dữ liệu 20 năm: tăng trưởng &amp; dự báo, chính sách HOT/WARM, Data hold. Không xóa / di chuyển dữ liệu.</summary>
    public sealed class FormDataLifecycleAdmin : XtraForm
    {
        public const string FunctionCode = "SYSTEM.DATA_LIFECYCLE";
        private readonly DataLifecycleRepository _repo = new DataLifecycleRepository();
        private readonly string _site = AppSettingsSiteContext.Default.SiteCode;
        private readonly GridControl _gGrowth = new GridControl { Dock = DockStyle.Fill };
        private readonly GridControl _gPolicy = new GridControl { Dock = DockStyle.Fill };
        private readonly GridControl _gHold = new GridControl { Dock = DockStyle.Fill };
        private readonly GridView _vGrowth, _vPolicy, _vHold;
        private readonly LabelControl _status = new LabelControl { Dock = DockStyle.Bottom, Height = 28 };
        private readonly SpinEdit _hot = new SpinEdit { Width = 70 };
        private readonly SpinEdit _warm = new SpinEdit { Width = 70 };
        private readonly ComboBoxEdit _scope = new ComboBoxEdit { Width = 100 };
        private readonly TextEdit _scopeValue = new TextEdit { Width = 160 };
        private readonly TextEdit _reason = new TextEdit { Width = 300 };
        private readonly CheckEdit _activeOnly = new CheckEdit { Text = "Chỉ hold đang hiệu lực", Checked = true, Width = 170 };

        public FormDataLifecycleAdmin()
        {
            AuthorizationGuard.Demand(FunctionCode, "VIEW");
            _vGrowth = new GridView(_gGrowth); _vPolicy = new GridView(_gPolicy); _vHold = new GridView(_gHold);
            Text = "Vòng đời dữ liệu 20 năm: tăng trưởng, chính sách, data hold";
            StartPosition = FormStartPosition.CenterParent;
            Size = new Size(1200, 640);
            BuildUi();
            Shown += (s, e) => ReloadAll();
        }

        private static void Setup(GridControl g, GridView v)
        {
            g.MainView = v; g.ViewCollection.Add(v);
            v.OptionsBehavior.Editable = false;
            v.OptionsView.ShowAutoFilterRow = true;
            v.OptionsView.ColumnAutoWidth = false;
        }

        private void BuildUi()
        {
            Setup(_gGrowth, _vGrowth); Setup(_gPolicy, _vPolicy); Setup(_gHold, _vHold);
            _vPolicy.FocusedRowChanged += (s, e) =>
            {
                DataRow r = _vPolicy.GetFocusedDataRow();
                if (r == null) return;
                _hot.Value = Convert.ToDecimal(r["HotDays"]); _warm.Value = Convert.ToDecimal(r["WarmDays"]);
            };
            _hot.Properties.MinValue = 7; _hot.Properties.MaxValue = 36500; _warm.Properties.MinValue = 8; _warm.Properties.MaxValue = 36500;
            _scope.Properties.Items.AddRange(new object[] { "LOT", "PART", "CUSTOMER", "ORDER", "SITE" });
            _scope.SelectedIndex = 0;

            var tabs = new XtraTabControl { Dock = DockStyle.Fill };

            // ── Tăng trưởng ──
            var pGrowth = tabs.TabPages.Add("Tăng trưởng & dự báo 20 năm");
            var gBar = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 40, Padding = new Padding(6) };
            var capture = new SimpleButton { Text = "Chụp số liệu ngay", Width = 140, Height = 28 };
            capture.Click += (s, e) => Run(() => { _repo.CaptureGrowth("manual-ui"); LoadGrowth(); _status.Text = "Đã chụp số liệu tăng trưởng."; });
            var rg = new SimpleButton { Text = "Tải lại", Width = 90, Height = 28 };
            rg.Click += (s, e) => Run(LoadGrowth);
            gBar.Controls.Add(capture); gBar.Controls.Add(rg);
            gBar.Controls.Add(new LabelControl { Text = "Dự báo là đường thẳng từ hai lần chụp cách nhau ≥ 7 ngày; chỉ để ước lượng dung lượng.", Margin = new Padding(10, 8, 3, 0) });
            pGrowth.Controls.Add(_gGrowth); pGrowth.Controls.Add(gBar);

            // ── Chính sách ──
            var pPolicy = tabs.TabPages.Add("Chính sách HOT / WARM / COLD");
            var pBar = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 46, Padding = new Padding(6) };
            var saveZ = new SimpleButton { Text = "Lưu ngưỡng", Width = 100, Height = 28 };
            saveZ.Click += (s, e) => Run(SaveZones);
            pBar.Controls.Add(new LabelControl { Text = "HOT (ngày):", Margin = new Padding(3, 8, 3, 0) }); pBar.Controls.Add(_hot);
            pBar.Controls.Add(new LabelControl { Text = "WARM (ngày):", Margin = new Padding(10, 8, 3, 0) }); pBar.Controls.Add(_warm);
            pBar.Controls.Add(saveZ);
            pBar.Controls.Add(new LabelControl { Text = "Phân vùng hiện là phân loại theo tuổi; chưa có dữ liệu nào bị chuyển hoặc xóa (PurgeAllowed = 0).", Margin = new Padding(10, 8, 3, 0) });
            pPolicy.Controls.Add(_gPolicy); pPolicy.Controls.Add(pBar);

            // ── Data hold ──
            var pHold = tabs.TabPages.Add("Data hold (giữ dữ liệu)");
            var hTop = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 40, Padding = new Padding(6) };
            _activeOnly.CheckedChanged += (s, e) => Run(LoadHolds);
            hTop.Controls.Add(_activeOnly);
            var release = new SimpleButton { Text = "Gỡ hold đang chọn", Width = 140, Height = 28 };
            release.Click += (s, e) => Run(ReleaseSelected);
            hTop.Controls.Add(release);
            var hBot = new FlowLayoutPanel { Dock = DockStyle.Bottom, Height = 46, Padding = new Padding(6) };
            var place = new SimpleButton { Text = "Đặt hold", Width = 90, Height = 28 };
            place.Click += (s, e) => Run(PlaceHold);
            hBot.Controls.Add(new LabelControl { Text = "Phạm vi:", Margin = new Padding(3, 8, 3, 0) }); hBot.Controls.Add(_scope);
            hBot.Controls.Add(new LabelControl { Text = "Giá trị:", Margin = new Padding(10, 8, 3, 0) }); hBot.Controls.Add(_scopeValue);
            hBot.Controls.Add(new LabelControl { Text = "Lý do:", Margin = new Padding(10, 8, 3, 0) }); hBot.Controls.Add(_reason);
            hBot.Controls.Add(place);
            pHold.Controls.Add(_gHold); pHold.Controls.Add(hTop); pHold.Controls.Add(hBot);

            Controls.Add(tabs); Controls.Add(_status);
        }

        private void Run(Action a)
        {
            try { a(); }
            catch (Exception ex)
            { XtraMessageBox.Show(this, ex.GetBaseException().Message, Text, MessageBoxButtons.OK, MessageBoxIcon.Warning); }
        }

        private void ReloadAll()
        {
            Run(LoadGrowth); Run(LoadPolicy); Run(LoadHolds);
        }

        private void LoadGrowth()
        {
            _gGrowth.DataSource = _repo.GrowthTrend();
            _vGrowth.BestFitColumns();
        }

        private void LoadPolicy()
        {
            _gPolicy.DataSource = _repo.Policies();
            _vPolicy.BestFitColumns();
        }

        private void LoadHolds()
        {
            _gHold.DataSource = _repo.Holds(_activeOnly.Checked);
            _vHold.BestFitColumns();
        }

        private void SaveZones()
        {
            AuthorizationGuard.Demand(FunctionCode, "EDIT");
            DataRow r = _vPolicy.GetFocusedDataRow();
            if (r == null) { _status.Text = "Chọn một lớp dữ liệu."; return; }
            _repo.SetZones(Convert.ToString(r["DataClass"]), Convert.ToInt32(_hot.Value), Convert.ToInt32(_warm.Value), AuthorizationGuard.ActorCode);
            LoadPolicy();
            _status.Text = "Đã lưu ngưỡng cho " + Convert.ToString(r["DataClass"]) + " (có ghi nhật ký).";
        }

        private void PlaceHold()
        {
            AuthorizationGuard.Demand(FunctionCode, "EDIT");
            string value = (_scopeValue.Text ?? string.Empty).Trim(), reason = (_reason.Text ?? string.Empty).Trim();
            if (value.Length == 0 || reason.Length == 0) { _status.Text = "Nhập giá trị phạm vi và lý do."; return; }
            _repo.PlaceHold(_site, Convert.ToString(_scope.SelectedItem), value, reason, AuthorizationGuard.ActorCode);
            _scopeValue.Text = string.Empty; _reason.Text = string.Empty;
            LoadHolds();
            _status.Text = "Đã đặt data hold.";
        }

        private void ReleaseSelected()
        {
            AuthorizationGuard.Demand(FunctionCode, "EDIT");
            DataRow r = _vHold.GetFocusedDataRow();
            if (r == null || Convert.ToString(r["HoldStatus"]) != "ACTIVE") { _status.Text = "Chọn một hold đang hiệu lực."; return; }
            string reason = (_reason.Text ?? string.Empty).Trim();
            if (reason.Length == 0) { _status.Text = "Nhập lý do gỡ hold vào ô Lý do."; return; }
            if (XtraMessageBox.Show(this, "Gỡ hold #" + r["HoldId"] + " (" + r["ScopeType"] + " = " + r["ScopeValue"] + ")?", Text,
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            _repo.ReleaseHold(Convert.ToInt64(r["HoldId"]), reason, AuthorizationGuard.ActorCode);
            _reason.Text = string.Empty;
            LoadHolds();
            _status.Text = "Đã gỡ hold.";
        }
    }
}
