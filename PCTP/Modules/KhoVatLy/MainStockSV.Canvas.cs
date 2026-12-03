
using DevExpress.XtraEditors;
using PCTP.Modules.KhoCore.Models;
using PCTP.Modules.KhoVatLy.CanVas;
using PCTP.Modules.KhoVatLy.UCControls;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Linq;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace PCTP.Modules.KhoVatLy
{
    public partial class MainStockSV
    {

        private void OnSlotClicked(Slot slot)
        {
            if (slot == null) return;

            if (BulkImportConfig.IsBulkSlot(slot.whname, slot.RackName))
            {
                var view = new FormBulkSlotView(slot, _slotService);
                view.ShowDialog(this);
                return;
            }

            try
            {
                if (slot.IsOccupied)
                {
                    var exportForm = new ExportFormSV(slot, slot.RackName, slot.whname, this, _slotService, _exportService, _printService, _waitForm);
                    exportForm.ShowDialog(this);
                }
                else
                {
                    FormEnterItemSV.ShowThenReturnToProgress(this, this);
                }
            }
            catch (Exception ex)
            {
                XtraMessageBox.Show($"Lỗi thực hiện điều hướng ô chứa:\n{ex.Message}", "Thông báo", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private void InitCanvasSettings()
        {
            SetDoubleBuffered(pnlMain);
          
            pnlMain.AutoScroll = true;
            pnlMain.VerticalScroll.Enabled = true;
            pnlMain.VerticalScroll.Visible = true;
            pnlMain.Scroll += (s, e) => { pnlMain.Invalidate(); };
            pnlMain.Paint += PnlMain_Paint;
            pnlMain.MouseClick += pnlMain_MouseClick;
            pnlMain.MouseMove += PnlMain_MouseMove;

            _rackPopup = new RackSummaryPopup();
            _rackPopup.MouseEnter += (s, e) => _hidePopupTimer.Stop();
            _rackPopup.MouseLeave += (s, e) => ScheduleHidePopup();
            pnlMain.MouseLeave += (s, e) => ScheduleHidePopup();

            _hidePopupTimer = new System.Windows.Forms.Timer { Interval = 250 };
            _hidePopupTimer.Tick += (s, e) =>
            {
                _hidePopupTimer.Stop();
                if (_rackPopup.Visible && _rackPopup.Bounds.Contains(Cursor.Position)) return;
                _rackPopup.Hide();
                _hoveredRackForPopup = null;
            };
            pnlMain.MouseDoubleClick += pnlMain_MouseDoubleClick;
        }

        private void ScheduleHidePopup()
        {
            _hidePopupTimer.Stop();
            _hidePopupTimer.Start();
        }

        private const int LEGEND_HEIGHT = 30;
        private const int BANNER_HEIGHT = 40;
        private const int A0_SLOT_HEIGHT = 72;
        private string _emptyStateMessage;
        private string _a0MissingMessage;

        private static bool IsBulkRack(RackRenderInfo rack) =>
            rack != null &&
            BulkImportConfig.IsBulkWarehouse(rack.WarehouseName) &&
            string.Equals(rack.RackName, BulkImportConfig.RackName, StringComparison.OrdinalIgnoreCase);

        public async Task LoadAllWarehouses()
        {
            string selectedArea = _selectedAreaCode;
            if (string.IsNullOrWhiteSpace(selectedArea))
            {
                _rackLayouts = new List<RackLayoutInfo>();
                _a0MissingMessage = null;
                _emptyStateMessage = "Tài khoản chưa được cấp quyền khu vực (AREA) nào cho Bản đồ kho.";
                pnlMain.AutoScrollMinSize = new Size(0, 0);
                pnlMain.Invalidate();
                return;
            }

            var rackInfos = await Task.Run(() => LoadRackRenderInfosSync(selectedArea)) ?? new List<RackRenderInfo>();
            // A0 (kho ảo) luôn đứng đầu khu vực, sau đó theo tên Kho / Rack.
            rackInfos = rackInfos
                .OrderBy(r => IsBulkRack(r) ? 0 : 1)
                .ThenBy(r => r.WarehouseName, StringComparer.OrdinalIgnoreCase)
                .ThenBy(r => r.RackName, StringComparer.OrdinalIgnoreCase)
                .ToList();

            string a0Name = BulkImportConfig.WarehouseNameForArea(selectedArea);
            bool hasA0 = rackInfos.Any(IsBulkRack);
            _a0MissingMessage = (!hasA0 && a0Name != null)
                ? $"Chưa có kho A0 ({a0Name}) cho khu vực này tại Site hiện tại. Chạy migration 127 hoặc tạo kho A0 để nhận hàng không cần Slot."
                : null;
            _emptyStateMessage = rackInfos.Count == 0
                ? $"{WarehouseAreaCodes.DefaultName(selectedArea)} chưa có Kho / Rack nào. Dùng \"Đăng ký Rack\" hoặc Thiết lập master → Map Kho PCTP ↔ Kho IFS."
                : null;

            int currentY = RACK_PADDING + LEGEND_HEIGHT;
            if (_a0MissingMessage != null) currentY += BANNER_HEIGHT + RACK_PADDING;
            var newLayouts = new List<RackLayoutInfo>();
            int availableWidth = pnlMain.ClientSize.Width - (RACK_PADDING * 2) - 15;
            if (availableWidth < 300) availableWidth = 300;
            int totalMarginsWidth = SLOT_MARGIN * (STABLE_COLUMNS + 1);
            int dynamicSlotWidth = (availableWidth - totalMarginsWidth) / STABLE_COLUMNS;
            if (dynamicSlotWidth < 50) dynamicSlotWidth = 50;

            foreach (var rackInfo in rackInfos)
            {
                var rackLayout = new RackLayoutInfo { RackData = rackInfo, Slots = new List<SlotLayoutInfo>(), IsBulk = IsBulkRack(rackInfo) };
                int maxRackWidth = availableWidth;
                int rackHeight;

                if (rackLayout.IsBulk)
                {
                    // A0 không có Slot vật lý: một thẻ rộng, vẫn dùng Slot của A0 để mở form nhập / xem lô số lượng lớn.
                    int y = currentY + HEADER_HEIGHT + SLOT_MARGIN;
                    foreach (var slotInfo in rackInfo.Slots.Take(1))
                        rackLayout.Slots.Add(new SlotLayoutInfo
                        {
                            SlotData = slotInfo.Slot,
                            Bounds = new Rectangle(RACK_PADDING + SLOT_MARGIN, y, maxRackWidth - (SLOT_MARGIN * 2), A0_SLOT_HEIGHT)
                        });
                    rackHeight = HEADER_HEIGHT + SLOT_MARGIN + A0_SLOT_HEIGHT + SLOT_MARGIN;
                }
                else
                {
                    int currentSlotX = RACK_PADDING + SLOT_MARGIN;
                    int currentSlotY = currentY + HEADER_HEIGHT + SLOT_MARGIN;
                    int count = 0;
                    foreach (var slotInfo in rackInfo.Slots)
                    {
                        if (count > 0 && count % STABLE_COLUMNS == 0)
                        {
                            currentSlotX = RACK_PADDING + SLOT_MARGIN;
                            currentSlotY += SLOT_HEIGHT + SLOT_MARGIN;
                        }
                        var slotBounds = new Rectangle(currentSlotX, currentSlotY, dynamicSlotWidth, SLOT_HEIGHT);
                        rackLayout.Slots.Add(new SlotLayoutInfo { SlotData = slotInfo.Slot, Bounds = slotBounds });
                        currentSlotX += dynamicSlotWidth + SLOT_MARGIN;
                        count++;
                    }
                    rackHeight = (currentSlotY + SLOT_HEIGHT + SLOT_MARGIN) - currentY;
                }

                rackLayout.Bounds = new Rectangle(RACK_PADDING, currentY, maxRackWidth, rackHeight);
                rackLayout.HeaderBounds = new Rectangle(RACK_PADDING, currentY, maxRackWidth, HEADER_HEIGHT);
                newLayouts.Add(rackLayout);
                currentY += rackHeight + RACK_PADDING;
            }

            _rackLayouts = newLayouts;
            pnlMain.BackColor = Color.FromArgb(244, 246, 250);
            pnlMain.AutoScrollMinSize = new Size(pnlMain.ClientSize.Width - 30, currentY + RACK_PADDING);
            // Nội dung vừa màn hình thì luôn về đầu trang (tránh tiêu đề Rack bị cuộn mất như trước).
            if (pnlMain.AutoScrollMinSize.Height <= pnlMain.ClientSize.Height) pnlMain.AutoScrollPosition = new Point(0, 0);
            pnlMain.Invalidate();
            RefreshDashboardBar();
        }

        private static Color AreaAccent(string areaCode, bool isBulk)
        {
            if (isBulk) return Color.FromArgb(13, 148, 136);
            switch (WarehouseAreaCodes.Normalize(areaCode))
            {
                case WarehouseAreaCodes.Part: return Color.FromArgb(37, 99, 235);
                case WarehouseAreaCodes.Wip: return Color.FromArgb(217, 119, 6);
                case WarehouseAreaCodes.Fg: return Color.FromArgb(22, 163, 74);
                default: return Color.FromArgb(100, 116, 139);
            }
        }

        private static GraphicsPath RoundRect(Rectangle r, int radius)
        {
            int d = Math.Max(2, radius * 2);
            var path = new GraphicsPath();
            path.AddArc(r.X, r.Y, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        private static void FillRound(Graphics g, Rectangle r, int radius, Color fill, Color border, float borderWidth = 1f)
        {
            using (var path = RoundRect(r, radius))
            using (var brush = new SolidBrush(fill))
            using (var pen = new Pen(border, borderWidth))
            {
                g.FillPath(brush, path);
                g.DrawPath(pen, path);
            }
        }

        private void PnlMain_Paint(object sender, PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
            Point scrollOffset = pnlMain.AutoScrollPosition;
            g.TranslateTransform(scrollOffset.X, scrollOffset.Y);

            using (Font headerFont = new Font("Segoe UI", 10.5F, FontStyle.Bold))
            using (Font slotFont = new Font("Segoe UI", 8F, FontStyle.Regular))
            using (Font boldSlotFont = new Font("Segoe UI", 8F, FontStyle.Bold))
            using (Font summaryFont = new Font("Segoe UI", 9F, FontStyle.Regular))
            using (Font bigFont = new Font("Segoe UI", 11F, FontStyle.Bold))
            using (var darkBrush = new SolidBrush(Color.FromArgb(30, 41, 59)))
            using (var mutedBrush = new SolidBrush(Color.FromArgb(100, 116, 139)))
            using (var blueBrush = new SolidBrush(Color.FromArgb(29, 78, 216)))
            using (var redBrush = new SolidBrush(Color.FromArgb(185, 28, 28)))
            {
                DrawLegend(g, slotFont);

                if (_a0MissingMessage != null)
                {
                    var banner = new Rectangle(RACK_PADDING, RACK_PADDING + LEGEND_HEIGHT, Math.Max(300, pnlMain.ClientSize.Width - (RACK_PADDING * 2) - 15), BANNER_HEIGHT);
                    FillRound(g, banner, 6, Color.FromArgb(254, 243, 199), Color.FromArgb(245, 158, 11));
                    g.DrawString("⚠ " + _a0MissingMessage, summaryFont, darkBrush, new RectangleF(banner.X + 10, banner.Y + 4, banner.Width - 20, banner.Height - 6));
                }

                if (_rackLayouts.Count == 0 && !string.IsNullOrEmpty(_emptyStateMessage))
                {
                    var box = new Rectangle(RACK_PADDING, RACK_PADDING + LEGEND_HEIGHT + (_a0MissingMessage != null ? BANNER_HEIGHT + RACK_PADDING : 0),
                        Math.Max(300, pnlMain.ClientSize.Width - (RACK_PADDING * 2) - 15), 90);
                    FillRound(g, box, 8, Color.White, Color.FromArgb(226, 232, 240));
                    g.DrawString(_emptyStateMessage, summaryFont, mutedBrush, new RectangleF(box.X + 16, box.Y + 16, box.Width - 32, box.Height - 24));
                }

                var inputTemCodes = string.IsNullOrWhiteSpace(_currentFilterTemCode) ? new HashSet<string>() :
                    _currentFilterTemCode.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries)
                        .Select(code => code.Split('-')[0].Trim())
                        .ToHashSet(StringComparer.OrdinalIgnoreCase);

                foreach (var rack in _rackLayouts)
                {
                    Rectangle virtualClip = e.ClipRectangle;
                    virtualClip.Offset(-scrollOffset.X, -scrollOffset.Y);
                    if (!virtualClip.IntersectsWith(rack.Bounds)) continue;

                    Color accent = AreaAccent(rack.RackData.AreaCode, rack.IsBulk);
                    FillRound(g, rack.Bounds, 8, Color.White, Color.FromArgb(226, 232, 240));
                    var header = rack.HeaderBounds;
                    FillRound(g, header, 8, Color.FromArgb(241, 245, 249), Color.FromArgb(226, 232, 240));
                    using (var accentBrush = new SolidBrush(accent))
                        g.FillRectangle(accentBrush, header.X + 1, header.Y + 6, 5, header.Height - 12);

                    string titleText = rack.IsBulk
                        ? $"A0 · {rack.RackData.WarehouseName}"
                        : $"{rack.RackData.WarehouseName}  ›  {rack.RackData.RackName}";
                    g.DrawString(titleText, headerFont, darkBrush, header.X + 14, header.Y + 7);
                    SizeF titleSize = g.MeasureString(titleText, headerFont);

                    int occupied = Math.Max(0, rack.RackData.SlotCount - rack.RackData.EmptySlotCount);
                    string trongText = rack.IsBulk ? "KHO ẢO" : $"Trống {rack.RackData.EmptySlotCount}/{rack.RackData.SlotCount}";
                    SizeF trongSize = g.MeasureString(trongText, summaryFont);
                    float trongX = header.Right - trongSize.Width - 12;
                    g.DrawString(trongText, summaryFont, rack.IsBulk ? blueBrush : darkBrush, trongX, header.Y + 9);

                    if (!rack.IsBulk && rack.RackData.SlotCount > 0)
                    {
                        // Thanh mức lấp đầy của Rack.
                        var bar = new Rectangle((int)trongX - 96, header.Y + 14, 84, 7);
                        FillRound(g, bar, 3, Color.FromArgb(226, 232, 240), Color.FromArgb(226, 232, 240));
                        int fillW = (int)Math.Round(bar.Width * (occupied / (double)rack.RackData.SlotCount));
                        if (fillW > 4)
                            FillRound(g, new Rectangle(bar.X, bar.Y, fillW, bar.Height), 3, accent, accent);
                        trongX -= 104;
                    }

                    float summaryStartX = header.X + 14 + titleSize.Width + 20;
                    float summaryMaxWidth = trongX - summaryStartX - 10;
                    if (rack.RackData.ItemSummary.Count > 0 && summaryMaxWidth > 30)
                    {
                        string fullSummary = string.Join(" | ", rack.RackData.ItemSummary.Select(kvp => $"[{kvp.Key}: vị trí {kvp.Value.Item1}, SL {kvp.Value.Item2}]"));
                        string displayText = TruncateToWidth(g, fullSummary, summaryFont, summaryMaxWidth);
                        var summaryRect = new RectangleF(summaryStartX, header.Y + 9, summaryMaxWidth, 18);
                        g.DrawString(displayText, summaryFont, mutedBrush, summaryRect);
                        rack.SummaryTextBounds = Rectangle.Round(summaryRect);
                    }
                    else rack.SummaryTextBounds = Rectangle.Empty;

                    foreach (var slotLayout in rack.Slots)
                    {
                        Slot slot = slotLayout.SlotData;
                        bool dim = false;
                        if (inputTemCodes.Count > 0)
                        {
                            var slotTemCodes = string.IsNullOrWhiteSpace(slot.TemCode)
                                ? Enumerable.Empty<string>()
                                : slot.TemCode.Split(new[] { ',' }, StringSplitOptions.RemoveEmptyEntries).Select(code => code.Split('-')[0].Trim());
                            dim = !slotTemCodes.Any(code => inputTemCodes.Contains(code));
                        }

                        bool selected = slot == _currentSelectedSlotData;
                        Color fill, border;
                        float borderWidth = 1f;
                        if (dim) { fill = Color.FromArgb(248, 250, 252); border = Color.FromArgb(226, 232, 240); }
                        else if (selected) { fill = Color.FromArgb(219, 234, 254); border = Color.FromArgb(37, 99, 235); borderWidth = 2f; }
                        else if (rack.IsBulk) { fill = Color.FromArgb(224, 247, 244); border = Color.FromArgb(13, 148, 136); }
                        else if (slot.IsOccupied) { fill = Color.FromArgb(255, 237, 213); border = Color.FromArgb(245, 158, 11); }
                        else { fill = Color.FromArgb(238, 242, 247); border = Color.FromArgb(203, 213, 225); }
                        FillRound(g, slotLayout.Bounds, 5, fill, border, borderWidth);
                        if (dim) continue;

                        var b = slotLayout.Bounds;
                        if (rack.IsBulk)
                        {
                            int lots = slot.Lots == null ? 0 : slot.Lots.Count;
                            int qty = slot.Lots == null ? 0 : slot.Lots.Sum(l => l.Quantity);
                            g.DrawString("A0 · kho ảo, không cần Slot vật lý", bigFont, darkBrush, b.X + 14, b.Y + 8);
                            g.DrawString(lots > 0 ? $"{lots:N0} LOT · SL {qty:N0}" : "Chưa có LOT nào trong A0", summaryFont, lots > 0 ? blueBrush : mutedBrush, b.X + 14, b.Y + 32);
                            g.DrawString("Nhấp đúp để nhập / xem lô số lượng lớn", slotFont, mutedBrush, b.X + 14, b.Y + 52);
                            continue;
                        }

                        g.DrawString($"Slot {slot.SlotNumber}", boldSlotFont, darkBrush, b.X + 5, b.Y + 4);
                        if (slot.IsOccupied)
                        {
                            var distinctItemCodes = slot.Lots.Select(l => l.QRInfo?.ItemCode).Where(ic => !string.IsNullOrEmpty(ic)).Distinct().ToList();
                            string itemCodeStr;
                            if (distinctItemCodes.Count == 0) itemCodeStr = "";
                            else if (distinctItemCodes.Count == 1) itemCodeStr = distinctItemCodes[0].Length > 9 ? distinctItemCodes[0].Substring(0, 8) + ".." : distinctItemCodes[0];
                            else itemCodeStr = $"{distinctItemCodes.Count} mã hàng";
                            g.DrawString(itemCodeStr, boldSlotFont, redBrush, b.X + 5, b.Y + 17);

                            string lotNoStr = !string.IsNullOrEmpty(slot.LotNo) ? (slot.LotNo.Length > 10 ? slot.LotNo.Substring(0, 9) + ".." : slot.LotNo) : "";
                            g.DrawString(lotNoStr, slotFont, mutedBrush, b.X + 5, b.Y + 29);
                            g.DrawString($"SL {slot.Quantity:N0}", boldSlotFont, blueBrush, b.X + 5, b.Y + 41);
                        }
                        else
                        {
                            g.DrawString("Trống", slotFont, mutedBrush, b.X + 5, b.Y + 20);
                        }
                    }
                }
            }
            g.ResetTransform();
        }

        /// <summary>Chú giải màu của Bản đồ kho (một dòng ở đầu canvas).</summary>
        private void DrawLegend(Graphics g, Font font)
        {
            var items = new[]
            {
                (Color.FromArgb(238, 242, 247), Color.FromArgb(203, 213, 225), "Slot trống"),
                (Color.FromArgb(255, 237, 213), Color.FromArgb(245, 158, 11), "Có hàng"),
                (Color.FromArgb(219, 234, 254), Color.FromArgb(37, 99, 235), "Đang chọn"),
                (Color.FromArgb(224, 247, 244), Color.FromArgb(13, 148, 136), "A0 (kho ảo)")
            };
            int x = RACK_PADDING;
            int y = (RACK_PADDING / 2) + 4;
            using (var textBrush = new SolidBrush(Color.FromArgb(71, 85, 105)))
            {
                foreach (var item in items)
                {
                    FillRound(g, new Rectangle(x, y, 16, 12), 3, item.Item1, item.Item2);
                    g.DrawString(item.Item3, font, textBrush, x + 21, y - 2);
                    x += 21 + (int)g.MeasureString(item.Item3, font).Width + 18;
                }
            }
        }

        private string TruncateToWidth(Graphics g, string text, Font font, float maxWidth)
        {
            if (g.MeasureString(text, font).Width <= maxWidth) return text;
            const string ellipsis = "...";
            int lo = 0, hi = text.Length;
            string result = ellipsis;
            while (lo < hi)
            {
                int mid = (lo + hi + 1) / 2;
                string candidate = text.Substring(0, mid) + ellipsis;
                if (g.MeasureString(candidate, font).Width <= maxWidth) { result = candidate; lo = mid; }
                else hi = mid - 1;
            }
            return result;
        }

        private void pnlMain_MouseClick(object sender, MouseEventArgs e)
        {
            Point logicalLocation = new Point(e.X - pnlMain.AutoScrollPosition.X, e.Y - pnlMain.AutoScrollPosition.Y);
            foreach (var rack in _rackLayouts)
            {
                if (rack.HeaderBounds.Contains(logicalLocation) && e.Button == MouseButtons.Right)
                {
                    ShowCanvasRackContextMenu(e.Location, rack.RackData);
                    return;
                }
                if (rack.Bounds.Contains(logicalLocation))
                {
                    foreach (var slotLayout in rack.Slots)
                    {
                        if (slotLayout.Bounds.Contains(logicalLocation))
                        {
                            if (e.Button == MouseButtons.Left)
                            {
                                _currentSelectedSlotData = slotLayout.SlotData;
                                pnlMain.Invalidate();
                                _slotDetailPanel.ShowSlot(slotLayout.SlotData, _stockTpLookupService);
                            }
                            else if (e.Button == MouseButtons.Right)
                            {
                                ShowSlotContextMenu(e.Location, slotLayout.SlotData);
                            }
                            return;
                        }
                    }
                }
            }
            _currentSelectedSlotData = null;
            pnlMain.Invalidate();
            _slotDetailPanel.ShowSlot(null, _stockTpLookupService);
        }

        private void pnlMain_MouseDoubleClick(object sender, MouseEventArgs e)
        {
            Point logicalLocation = new Point(e.X - pnlMain.AutoScrollPosition.X, e.Y - pnlMain.AutoScrollPosition.Y);
            foreach (var rack in _rackLayouts)
                if (rack.Bounds.Contains(logicalLocation))
                    foreach (var slotLayout in rack.Slots)
                        if (slotLayout.Bounds.Contains(logicalLocation))
                        {
                            OnSlotClicked(slotLayout.SlotData);
                            return;
                        }
        }

        private void ShowSlotContextMenu(Point mouseLocation, Slot slot)
        {
            var menu = new ContextMenuStrip();
            if (slot.IsOccupied)
            {
                var itemExport = new ToolStripMenuItem("📤 Xuất kho");
                itemExport.Click += (s, e) => OnSlotClicked(slot);
                menu.Items.Add(itemExport);
            }
            else
            {
                var itemImport = new ToolStripMenuItem("📥 Nhập kho vào đây");
                itemImport.Click += (s, e) => OnSlotClicked(slot);
                menu.Items.Add(itemImport);
            }
            var itemHistory = new ToolStripMenuItem("📜 Xem lịch sử Slot");
            itemHistory.Click += (s, e) => { /* mở FormStockHistory lọc theo SlotId nếu cần */ };
            menu.Items.Add(itemHistory);
            menu.Show(pnlMain, mouseLocation);
        }

        private void PnlMain_MouseMove(object sender, MouseEventArgs e)
        {
            bool isHoveringSlot = false;
            Point logicalLocation = new Point(e.X - pnlMain.AutoScrollPosition.X, e.Y - pnlMain.AutoScrollPosition.Y);
            RackLayoutInfo hoveredSummaryRack = null;
            foreach (var rack in _rackLayouts)
            {
                if (rack.SummaryTextBounds != Rectangle.Empty && rack.SummaryTextBounds.Contains(logicalLocation)) hoveredSummaryRack = rack;
                if (rack.Bounds.Contains(logicalLocation))
                    foreach (var slotLayout in rack.Slots)
                        if (slotLayout.Bounds.Contains(logicalLocation)) { isHoveringSlot = true; break; }
                if (isHoveringSlot) break;
            }
            pnlMain.Cursor = isHoveringSlot || hoveredSummaryRack != null ? Cursors.Hand : Cursors.Default;
            if (hoveredSummaryRack != null)
            {
                _hidePopupTimer.Stop();
                if (_hoveredRackForPopup != hoveredSummaryRack.RackData)
                {
                    _hoveredRackForPopup = hoveredSummaryRack.RackData;
                    Point screenPoint = pnlMain.PointToScreen(new Point(e.X + 15, e.Y + 15));
                    _rackPopup.ShowSummary($"Rack: {hoveredSummaryRack.RackData.RackName}", hoveredSummaryRack.RackData.ItemSummary, screenPoint);
                }
            }
            else if (_hoveredRackForPopup != null) ScheduleHidePopup();
        }

        private void ShowExportFormFromCanvas(Slot slotData)
        {
            try
            {
                var exportForm = new ExportFormSV(slotData, slotData.RackName, slotData.whname, this, _slotService, _exportService, _printService,_waitForm);
                exportForm.ShowDialog(this);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Lỗi mở Form xuất kho:\n{ex.Message}", "Lỗi", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private void ShowCanvasRackContextMenu(Point mouseLocation, RackRenderInfo rackInfo)
        {
            var menu = new ContextMenuStrip();
            var itemInfo = new ToolStripMenuItem($"📦 {rackInfo.WarehouseName} | Rack: {rackInfo.RackName} ({rackInfo.EmptySlotCount}/{rackInfo.SlotCount} trống)")
            {
                Enabled = false,
                Font = new Font("Tahoma", 9, FontStyle.Bold)
            };
            menu.Items.Add(itemInfo);
            menu.Items.Add(new ToolStripSeparator());
            bool isEmpty = rackInfo.EmptySlotCount == rackInfo.SlotCount;
            var itemDelete = new ToolStripMenuItem("🗑 Xóa Rack này")
            {
                Enabled = isEmpty,
                ForeColor = isEmpty ? Color.Red : Color.Gray,
                Font = new Font("Tahoma", 9, FontStyle.Bold)
            };
            if (!isEmpty)
            {
                var itemWhy = new ToolStripMenuItem($" ⚠ Rack còn {rackInfo.SlotCount - rackInfo.EmptySlotCount} ô chứa hàng")
                {
                    Enabled = false,
                    Font = new Font("Tahoma", 8, FontStyle.Italic),
                    ForeColor = Color.DarkOrange
                };
                menu.Items.Add(itemWhy);
            }
            itemDelete.Click += (s, e) => DeleteRackFromCanvas(rackInfo);
            menu.Items.Add(itemDelete);
            menu.Show(pnlMain, mouseLocation);
        }

        private void DeleteRackFromCanvas(RackRenderInfo rackInfo)
        {
            var confirm = MessageBox.Show($"Xóa Rack [{rackInfo.RackName}] - Kho [{rackInfo.WarehouseName}]?\nThao tác không thể hoàn tác.", "Xác nhận", MessageBoxButtons.YesNo, MessageBoxIcon.Warning);
            if (confirm != DialogResult.Yes) return;
            try
            {
                _rackService.Delete(rackInfo.RackId);
                _ = LoadAllWarehouses();
                MessageBox.Show("Xóa Rack thành công.", "Thông báo", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show($"Lỗi khi xóa Rack:\n{ex.Message}", "Lỗi", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
        }

        private static void SetDoubleBuffered(Control control)
        {
            typeof(Control).InvokeMember("DoubleBuffered",
                System.Reflection.BindingFlags.SetProperty |
                System.Reflection.BindingFlags.Instance |
                System.Reflection.BindingFlags.NonPublic,
                null, control, new object[] { true });
        }
    }
}
