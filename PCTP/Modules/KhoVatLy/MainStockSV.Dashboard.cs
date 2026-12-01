using System;
using DevExpress.XtraEditors;
using PCTP.Common;
using PCTP.Security;
using PCTP.Shared.Common;
using PCTP.Shared.Models;
using PCTP.Modules.KhoVatLy.UCControls;
using System.Drawing;
using System.Windows.Forms;

namespace PCTP.Modules.KhoVatLy
{
    public partial class MainStockSV
    {
        // Thẻ KPI trên đầu bản đồ kho: mỗi chỉ số một thẻ có vạch màu bên trái.
        private Panel _chipStockTp, _chipLech;
        private PanelControl _dashHost;

        private void BuildDashboardBar()
        {
            var pnl = new PanelControl { Dock = DockStyle.Top, Height = 52, BorderStyle = DevExpress.XtraEditors.Controls.BorderStyles.NoBorder };
            _dashHost = pnl;
            var flow = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill,
                FlowDirection = FlowDirection.LeftToRight,
                WrapContents = false,
                Padding = new Padding(10, 7, 0, 0)
            };

            _lblDashTongStockTp = MakeDashLabel("Tổng tồn STOCKTP: --");
            _lblDashTongRack = MakeDashLabel("Trong Rack thật: --");
            _lblDashTongA0 = MakeDashLabel("Trong kho tạm A0: --");
            _lblDashLech = MakeDashLabel("Lệch đối chiếu: --");
            _lblDashLech.Click += (s, e) => ShowDoiChieuLech();
            _lblDashLech.Cursor = Cursors.Hand;

            _chipStockTp = MakeChip(_lblDashTongStockTp, Color.FromArgb(37, 99, 235));
            Panel chipRack = MakeChip(_lblDashTongRack, Color.FromArgb(245, 158, 11));
            Panel chipA0 = MakeChip(_lblDashTongA0, Color.FromArgb(13, 148, 136));
            _chipLech = MakeChip(_lblDashLech, Color.FromArgb(220, 38, 38));
            _chipLech.Cursor = Cursors.Hand;
            _chipLech.Click += (s, e) => ShowDoiChieuLech();

            flow.Controls.AddRange(new Control[] { _chipStockTp, chipRack, chipA0, _chipLech });
            pnl.Controls.Add(flow);
            Controls.Add(pnl);

            ArrangeDockOrder();
        }

        /// <summary>
        /// WinForms dock xử lý control từ chỉ số cao xuống 0: control Fill phải ở chỉ số 0 (xử lý cuối), các cạnh ở chỉ số cao hơn.
        /// Thứ tự cần có (ngoài cùng → trong): dashboard (Top) → thanh công cụ (Top) → panel chi tiết Slot (Right) → canvas (Fill).
        /// Trước đây panelTop.BringToFront() đẩy canvas lên xử lý trước nên canvas phủ cả vùng dưới thanh công cụ
        /// và che mất chú giải / tiêu đề Rack. Gọi lại sau khi mọi control đã được thêm.
        /// </summary>
        private void ArrangeDockOrder()
        {
            if (_dashHost != null) Controls.SetChildIndex(_dashHost, 0);
            Controls.SetChildIndex(panelTop, 0);
            if (_slotDetailPanel != null) Controls.SetChildIndex(_slotDetailPanel, 0);
            Controls.SetChildIndex(pnlMain, 0);
            PerformLayout();
        }

        /// <summary>Thẻ KPI rộng vừa đủ chữ (tên kho A0 dài không bị cắt).</summary>
        private static void FitChip(LabelControl label)
        {
            if (label?.Parent == null) return;
            var font = label.Appearance.Font ?? SystemFonts.DefaultFont;
            int textWidth = TextRenderer.MeasureText(label.Text ?? string.Empty, font).Width;
            label.Parent.Width = Math.Max(180, textWidth + 36);
        }

        /// <summary>Thanh công cụ gọn và dễ đọc hơn: font thống nhất, nút cao bằng nhau, nền sáng.</summary>
        private void ApplyToolbarStyle()
        {
            BackColor = Color.FromArgb(244, 246, 250);
            panelTop.Height = 56;
            foreach (SimpleButton button in new[] { btnRegisterRack, btnEnterItem, btnDKMa, btnReset })
            {
                button.Appearance.Font = new Font("Segoe UI", 9.5F, FontStyle.Bold);
                button.Appearance.Options.UseFont = true;
                button.Height = 56;
            }
            btnRegisterRack.Text = "Đăng ký Rack";
            btnEnterItem.Text = "Nhập kho";
            btnDKMa.Text = "ĐK Mã (KT nhập)";
            btnReset.Text = "Đặt lại hiển thị";
            btnRegisterRack.Width = 140;
            btnEnterItem.Width = 120;
            btnDKMa.Width = 170;
            btnReset.Width = 160;
        }

        private static Panel MakeChip(LabelControl label, Color accent)
        {
            var chip = new Panel
            {
                Height = 38,
                Width = 250,
                Margin = new Padding(0, 0, 12, 0),
                Padding = new Padding(0),
                BackColor = Color.White
            };
            label.AutoSizeMode = LabelAutoSizeMode.None;
            label.Dock = DockStyle.Fill;
            label.Appearance.TextOptions.VAlignment = DevExpress.Utils.VertAlignment.Center;
            label.Padding = new Padding(10, 0, 8, 0);
            chip.Controls.Add(label);
            chip.Controls.Add(new Panel { Dock = DockStyle.Left, Width = 4, BackColor = accent });
            return chip;
        }

        private LabelControl MakeDashLabel(string text) => new LabelControl
        {
            Text = text,
            AutoSizeMode = LabelAutoSizeMode.None,
            Appearance = { Font = new Font("Segoe UI", 10F, FontStyle.Bold) }
        };

        private void BuildSlotDetailPanel()
        {
            _slotDetailPanel = new SlotDetailPanel();
            Controls.Add(_slotDetailPanel);

            // Detail panel không chiếm chỗ màn hình khi mở MainStockSV.
            // Khi click Slot, SlotDetailPanel.ShowSlot() sẽ tự mở panel;
            // VisibleChanged sẽ trigger LoadAllWarehouses() để canvas tính lại chiều rộng.
            _slotDetailPanel.Visible = false;
            _slotDetailPanel.VisibleChanged += SlotDetailPanel_VisibleChanged;
            _slotDetailPanel.BringToFront();
        }

        private void SlotDetailPanel_VisibleChanged(object sender, System.EventArgs e)
        {
            if (!isFirstShown || IsDisposed) return;

            // Dock layout cần được cập nhật trước khi tính lại kích thước Slot.
            PerformLayout();
            _ = LoadAllWarehouses();
        }

        /// <summary>
        /// Số liệu theo khu vực đang chọn. STOCKTP và "Lệch đối chiếu" là số liệu của luồng thành phẩm nên chỉ hiện ở khu vực FG;
        /// Rack thật và A0 luôn tính theo khu vực đang chọn (A0 = KHO_AO_NHAP_LOAT / KHO_AO_PART / KHO_AO_WIP).
        /// </summary>
        private void RefreshDashboardBar()
        {
            string area = WarehouseAreaCodes.Normalize(_selectedAreaCode);
            bool isFg = area == WarehouseAreaCodes.Fg;
            string a0Name = BulkImportConfig.WarehouseNameForArea(area) ?? "A0";

            if (_chipStockTp != null) _chipStockTp.Visible = isFg;
            if (_chipLech != null) _chipLech.Visible = isFg;

            int tongRack = area == null ? 0 : _dashboardService.GetTongTonRackThat(area);
            int tongA0 = area == null ? 0 : _dashboardService.GetTongTonKhoTam(area);
            _lblDashTongRack.Text = $"Trong Rack thật: {tongRack:N0}";
            _lblDashTongA0.Text = $"Trong kho A0 ({a0Name}): {tongA0:N0}";
            FitChip(_lblDashTongRack);
            FitChip(_lblDashTongA0);

            if (!isFg) return;
            int tongStockTp = _dashboardService.GetTongTonStockTp();
            int demLech = _dashboardService.DemLechDoiChieu();
            _lblDashTongStockTp.Text = $"Tổng tồn STOCKTP: {tongStockTp:N0}";
            _lblDashLech.Text = demLech > 0 ? $"Lệch đối chiếu: {demLech} LOT (click xem)" : "Không lệch đối chiếu";
            _lblDashLech.Appearance.ForeColor = demLech > 0 ? Color.Red : Color.SeaGreen;
            FitChip(_lblDashTongStockTp);
            FitChip(_lblDashLech);
        }

        private void ShowDoiChieuLech()
        {
            WarehouseProcessNavigator.OpenNhapKhoTienTrinh(this, this);
        }
    }
}
