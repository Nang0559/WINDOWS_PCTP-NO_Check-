using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace PCTP.Modules.BaoCao.UI
{
    /// <summary>
    /// Timeline dạng node + đường nối: đường dọc ở giữa, mỗi sự kiện là một vòng tròn đánh số,
    /// nét đứt nối sang thẻ nội dung (trái/phải xen kẽ khi đủ rộng, một bên khi hẹp).
    /// Tự vẽ (GDI+), cuộn dọc, bấm vào thẻ/node để chọn.
    /// </summary>
    [DesignerCategory("Code")]
    public sealed class TraceTimelineControl : ScrollableControl
    {
        private const int BaseRowHeight = 100;
        private const int BaseCardHeight = 84;
        private const int BaseCircleRadius = 17;
        private const int BaseTopPadding = 14;
        private const int BaseNarrowWidth = 640;

        // Zoom: Ctrl + lăn chuột, Ctrl + (+/-), Ctrl + 0 để đặt lại 100%.
        public const float MinZoom = 0.5F;
        public const float MaxZoom = 3.0F;
        private const float ZoomStep = 1.15F;
        private float _zoom = 1F;
        // > 0: bố cục theo bề rộng cố định (dùng khi dựng bản in, không phụ thuộc kích thước control).
        private int _layoutWidthOverride;
        // Chế độ in có chi tiết: mỗi node là một thẻ cao thay đổi, hiện đầy đủ chi tiết như panel chi tiết trên màn hình.
        private bool _detailMode;
        private int _maxCardHeight;
        private readonly List<int> _rowTops = new List<int>();
        private readonly List<int> _rowHeights = new List<int>();

        private int RowHeight { get { return S(BaseRowHeight); } }
        private int CardHeight { get { return S(BaseCardHeight); } }
        private int CircleRadius { get { return S(BaseCircleRadius); } }
        private int TopPadding { get { return S(BaseTopPadding); } }
        private int NarrowWidth { get { return S(BaseNarrowWidth); } }

        private int S(int value) { return (int)Math.Round(value * _zoom); }

        // _all = toàn bộ node; _nodes = các node đang hiển thị (đã ẩn node của nhóm BOM đang thu gọn).
        private readonly List<TraceTimelineNode> _all = new List<TraceTimelineNode>();
        private readonly HashSet<string> _collapsed = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        private readonly List<TraceTimelineNode> _nodes = new List<TraceTimelineNode>();
        private readonly List<Rectangle> _cards = new List<Rectangle>();
        private readonly List<Point> _centers = new List<Point>();
        private readonly List<bool> _cardOnRight = new List<bool>();
        private Font _titleFont;
        private Font _timeFont;
        private Font _bodyFont;
        private Font _numberFont;
        private int _selected = -1;
        private string _emptyText = string.Empty;

        public event EventHandler SelectedNodeChanged;

        public TraceTimelineControl()
        {
            SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                     ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw |
                     ControlStyles.Selectable, true);
            BackColor = Color.White;
            AutoScroll = true;
            BuildFonts();
        }

        /// <summary>Hệ số zoom (1 = 100%). Giới hạn trong [MinZoom, MaxZoom].</summary>
        [Browsable(false), DesignerSerializationVisibility(DesignerSerializationVisibility.Hidden)]
        public float ZoomFactor
        {
            get { return _zoom; }
            set { SetZoom(value, null); }
        }

        public void ZoomIn() { SetZoom(_zoom * ZoomStep, null); }
        public void ZoomOut() { SetZoom(_zoom / ZoomStep, null); }
        public void ResetZoom() { SetZoom(1F, null); }

        private void BuildFonts()
        {
            DisposeFonts();
            _titleFont = new Font("Segoe UI", 8.5F * _zoom, FontStyle.Bold);
            _timeFont = new Font("Segoe UI", 10F * _zoom, FontStyle.Bold);
            _bodyFont = new Font("Segoe UI", 8.5F * _zoom, FontStyle.Regular);
            _numberFont = new Font("Segoe UI", 10F * _zoom, FontStyle.Bold);
        }

        private void DisposeFonts()
        {
            if (_titleFont != null) _titleFont.Dispose();
            if (_timeFont != null) _timeFont.Dispose();
            if (_bodyFont != null) _bodyFont.Dispose();
            if (_numberFont != null) _numberFont.Dispose();
        }

        // anchor: điểm (toạ độ client) giữ nguyên vị trí nội dung khi zoom; null = giữa khung nhìn.
        private void SetZoom(float value, Point? anchor)
        {
            float newZoom = Math.Max(MinZoom, Math.Min(MaxZoom, (float)Math.Round(value, 3)));
            if (Math.Abs(newZoom - _zoom) < 0.001F) return;

            Point a = anchor ?? new Point(ClientSize.Width / 2, ClientSize.Height / 2);
            // Vị trí dọc (theo toạ độ nội dung chưa zoom) dưới con trỏ, để zoom xong vẫn nhìn đúng chỗ đó.
            double logicalY = (-AutoScrollPosition.Y + a.Y) / _zoom;

            _zoom = newZoom;
            BuildFonts();
            RecomputeLayout();

            int newTop = (int)Math.Round(logicalY * _zoom) - a.Y;
            AutoScrollPosition = new Point(0, Math.Max(0, newTop));
            Invalidate();
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            if ((ModifierKeys & Keys.Control) == Keys.Control)
            {
                SetZoom(e.Delta > 0 ? _zoom * ZoomStep : _zoom / ZoomStep, e.Location);
                var handled = e as HandledMouseEventArgs;
                if (handled != null) handled.Handled = true;
                return; // không cuộn khi đang zoom
            }
            base.OnMouseWheel(e);
        }

        protected override void OnMouseEnter(EventArgs e)
        {
            base.OnMouseEnter(e);
            // Cần focus để nhận Ctrl + lăn chuột (WinForms gửi wheel cho control đang focus).
            Form form = FindForm();
            if (!Focused && form != null && form == Form.ActiveForm) Focus();
        }

        public TraceTimelineNode SelectedNode
        {
            get { return _selected >= 0 && _selected < _nodes.Count ? _nodes[_selected] : null; }
        }

        public void SetNodes(IList<TraceTimelineNode> nodes, string emptyText)
        {
            _all.Clear();
            _collapsed.Clear();
            if (nodes != null) _all.AddRange(nodes);
            // Mặc định thu gọn mọi nhóm cây BOM; người dùng bấm vào node đầu nhóm để mở.
            foreach (TraceTimelineNode n in _all)
                if (n != null && n.IsGroupHeader && !string.IsNullOrEmpty(n.GroupLot)) _collapsed.Add(n.GroupLot);
            RebuildVisible();
            _emptyText = emptyText ?? string.Empty;
            _selected = _nodes.Count > 0 ? 0 : -1;
            AutoScrollPosition = new Point(0, 0);
            RecomputeLayout();
            Invalidate();
            RaiseSelected();
        }

        private void RebuildVisible()
        {
            _nodes.Clear();
            foreach (TraceTimelineNode n in _all)
            {
                if (n == null) continue;
                if (n.Collapsible && !string.IsNullOrEmpty(n.GroupLot) && _collapsed.Contains(n.GroupLot)) continue;
                _nodes.Add(n);
            }
        }

        /// <summary>Mở / thu gọn nhóm cây BOM của node đầu nhóm; giữ nguyên node đang chọn và vị trí cuộn.</summary>
        public void ToggleGroup(TraceTimelineNode header)
        {
            if (header == null || !header.IsGroupHeader || string.IsNullOrEmpty(header.GroupLot)) return;
            SetGroupExpanded(header, _collapsed.Contains(header.GroupLot));
        }

        public bool IsGroupExpanded(TraceTimelineNode header)
        {
            return header != null && header.IsGroupHeader && !string.IsNullOrEmpty(header.GroupLot) && !_collapsed.Contains(header.GroupLot);
        }

        private void SetGroupExpanded(TraceTimelineNode header, bool expanded)
        {
            if (header == null || !header.IsGroupHeader || string.IsNullOrEmpty(header.GroupLot)) return;
            if (expanded == IsGroupExpanded(header)) return;
            if (expanded) _collapsed.Remove(header.GroupLot); else _collapsed.Add(header.GroupLot);

            TraceTimelineNode keep = SelectedNode ?? header;
            int scrollY = -AutoScrollPosition.Y;
            RebuildVisible();
            // Nếu node đang chọn vừa bị ẩn (thuộc nhóm vừa thu gọn) thì chọn lại node đầu nhóm.
            _selected = _nodes.IndexOf(keep);
            if (_selected < 0) _selected = _nodes.IndexOf(header);
            RecomputeLayout();
            AutoScrollPosition = new Point(0, scrollY);
            Invalidate();
            RaiseSelected();
        }

        public void Clear(string emptyText)
        {
            SetNodes(null, emptyText);
        }

        public void SelectNode(int index)
        {
            if (index < 0 || index >= _nodes.Count || index == _selected) return;
            _selected = index;
            Invalidate();
            RaiseSelected();
        }

        private void RaiseSelected()
        {
            EventHandler handler = SelectedNodeChanged;
            if (handler != null) handler(this, EventArgs.Empty);
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            RecomputeLayout();
        }

        protected override void OnScroll(ScrollEventArgs se)
        {
            base.OnScroll(se);
            Invalidate();
        }

        private void RecomputeLayout()
        {
            if (_detailMode) { RecomputeDetailLayout(); return; }
            _cards.Clear();
            _centers.Clear();
            _cardOnRight.Clear();

            int width = Math.Max(S(240), _layoutWidthOverride > 0 ? _layoutWidthOverride : ClientSize.Width);
            bool narrow = width < NarrowWidth;
            int lineX = narrow ? S(34) : width / 2;
            int gap = S(34);

            for (int i = 0; i < _nodes.Count; i++)
            {
                int cy = TopPadding + i * RowHeight + RowHeight / 2;
                _centers.Add(new Point(lineX, cy));

                bool right = narrow || i % 2 == 1;
                _cardOnRight.Add(right);
                Rectangle card;
                if (right)
                {
                    int x = lineX + CircleRadius + gap;
                    card = new Rectangle(x, cy - CardHeight / 2, Math.Max(S(160), width - x - S(14)), CardHeight);
                }
                else
                {
                    int right0 = lineX - CircleRadius - gap;
                    int x = S(14);
                    card = new Rectangle(x, cy - CardHeight / 2, Math.Max(S(160), right0 - x), CardHeight);
                }
                _cards.Add(card);
            }

            int total = _nodes.Count == 0 ? 0 : TopPadding * 2 + _nodes.Count * RowHeight;
            AutoScrollMinSize = new Size(0, total);
        }

        // ------------------------------------------------------------------ Chế độ in có chi tiết node

        private void RecomputeDetailLayout()
        {
            _cards.Clear();
            _centers.Clear();
            _cardOnRight.Clear();
            _rowTops.Clear();
            _rowHeights.Clear();

            int width = Math.Max(S(240), _layoutWidthOverride > 0 ? _layoutWidthOverride : ClientSize.Width);
            int lineX = S(34);
            int x = lineX + CircleRadius + S(34);
            int cardW = Math.Max(S(160), width - x - S(14));
            int y = TopPadding;

            using (var probe = new Bitmap(1, 1))
            using (Graphics g = Graphics.FromImage(probe))
            {
                for (int i = 0; i < _nodes.Count; i++)
                {
                    var measure = new Rectangle(0, 0, cardW, 0);
                    int h = WalkDetail(g, measure, _nodes[i], Color.Black, false);
                    if (_maxCardHeight > 0) h = Math.Min(h, _maxCardHeight);

                    int cardTop = y + S(6);
                    _rowTops.Add(y);
                    _rowHeights.Add(h + S(12));
                    _cards.Add(new Rectangle(x, cardTop, cardW, h));
                    _centers.Add(new Point(lineX, cardTop + S(17)));
                    _cardOnRight.Add(true);
                    y += h + S(12);
                }
            }
            AutoScrollMinSize = new Size(0, _nodes.Count == 0 ? 0 : y + TopPadding);
        }

        /// <summary>
        /// Đo (draw=false) hoặc vẽ (draw=true) phần chi tiết của thẻ: lưới hai cột cho trường ngắn, cả hàng cho trường dài.
        /// Một đường đi duy nhất cho cả đo và vẽ nên chiều cao đo luôn khớp chiều cao vẽ. Trả về chiều cao thẻ cần thiết.
        /// </summary>
        private int WalkDetail(Graphics g, Rectangle card, TraceTimelineNode node, Color color, bool draw)
        {
            int pad = S(9);
            int inner = card.Width - pad * 2;
            int gapX = S(14);
            int colW = (inner - gapX) / 2;
            int labelW = S(92);
            int y = card.Top + S(54);
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;

            using (var fmt = new StringFormat { Trimming = StringTrimming.Word })
            using (var labelBrush = new SolidBrush(Darken(color)))
            using (var valueBrush = new SolidBrush(Color.FromArgb(40, 40, 40)))
            {
                Func<TraceDetailField, int, int> cellHeight = (f, width) =>
                {
                    int valueW = Math.Max(S(40), width - labelW);
                    int hv = (int)Math.Ceiling(g.MeasureString(f.Value ?? string.Empty, _bodyFont, valueW, fmt).Height);
                    int hl = (int)Math.Ceiling(g.MeasureString(f.Label, _titleFont, labelW, fmt).Height);
                    return Math.Max(hv, hl);
                };
                Action<TraceDetailField, int, int, int> drawCell = (f, cx, cy, width) =>
                {
                    int valueW = Math.Max(S(40), width - labelW);
                    int hh = cellHeight(f, width) + S(2);
                    g.DrawString(f.Label, _titleFont, labelBrush, new RectangleF(cx, cy, labelW - S(4), hh), fmt);
                    g.DrawString(f.Value ?? string.Empty, _bodyFont, valueBrush, new RectangleF(cx + labelW, cy, valueW, hh), fmt);
                };

                TraceDetailField pending = null;
                Action flushPending = () =>
                {
                    if (pending == null) return;
                    int hh = cellHeight(pending, colW) + S(3);
                    if (draw) drawCell(pending, card.Left + pad, y, colW);
                    y += hh;
                    pending = null;
                };

                foreach (TraceDetailField f in node.DetailFields())
                {
                    if (f.Wide)
                    {
                        flushPending();
                        int hh = cellHeight(f, inner) + S(3);
                        if (draw) drawCell(f, card.Left + pad, y, inner);
                        y += hh;
                    }
                    else if (pending == null)
                    {
                        pending = f;
                    }
                    else
                    {
                        int hh = Math.Max(cellHeight(pending, colW), cellHeight(f, colW)) + S(3);
                        if (draw)
                        {
                            drawCell(pending, card.Left + pad, y, colW);
                            drawCell(f, card.Left + pad + colW + gapX, y, colW);
                        }
                        y += hh;
                        pending = null;
                    }
                }
                flushPending();
            }

            return y - card.Top + S(8);
        }

        private void DrawDetailCard(Graphics g, Rectangle card, TraceTimelineNode node, Color color)
        {
            int pad = S(9);
            int innerWidth = card.Width - pad * 2;
            GraphicsState state = g.Save();
            try
            {
                g.IntersectClip(card); // thẻ bị giới hạn chiều cao (node quá dài): phần thừa không tràn sang node kế

                string title = node.IsGroupHeader ? (IsGroupExpanded(node) ? "▼ " : "▶ ") + node.Title : node.Title;
                int pillWidth = Math.Min(innerWidth, TextWidth(g, title, _titleFont) + S(18));
                var pill = new Rectangle(card.Left + pad, card.Top + S(7), pillWidth, S(20));
                using (var path = RoundedRect(pill, S(10)))
                using (var brush = new SolidBrush(Color.FromArgb(46, color)))
                    g.FillPath(brush, path);
                DrawText(g, title, _titleFont, pill, Darken(color), StringAlignment.Center, StringAlignment.Center, false);

                string time = node.EventTime.HasValue ? node.EventTime.Value.ToString("dd/MM/yyyy HH:mm") : "Không có thời gian";
                DrawText(g, time, _timeFont, new Rectangle(card.Left + pad, card.Top + S(30), innerWidth, S(20)),
                    Darken(color), StringAlignment.Near, StringAlignment.Center, false);

                int needed = WalkDetail(g, card, node, color, true);
                if (needed > card.Height)
                {
                    // Node dài hơn một trang: nói rõ là bị cắt, đầy đủ nằm ở bảng chi tiết phụ lục.
                    var note = new Rectangle(card.Left + pad, card.Bottom - S(16), innerWidth, S(15));
                    using (var bg = new SolidBrush(Color.White)) g.FillRectangle(bg, note);
                    DrawText(g, "… còn nội dung, xem đầy đủ ở bảng chi tiết phụ lục", _bodyFont, note,
                        Color.FromArgb(198, 40, 40), StringAlignment.Near, StringAlignment.Center, false);
                }
            }
            finally { g.Restore(state); }
        }

        /// <summary>
        /// Dựng timeline thành các ảnh trang (giữ nguyên bố cục: đường dọc, vòng tròn số, thẻ trái/phải, màu theo loại).
        /// Ngắt trang theo ranh giới node nên không cắt đôi thẻ. Node nhóm BOM được mở rộng khi expandAll.
        /// layoutWidth/pageLayoutHeight là kích thước trang theo toạ độ bố cục (zoom 100%); scale nhân độ phân giải ảnh.
        /// Người gọi chịu trách nhiệm Dispose các Bitmap trả về.
        /// </summary>
        public static List<Bitmap> RenderPages(IList<TraceTimelineNode> nodes, int layoutWidth,
            int pageLayoutHeight, bool expandAll, float scale)
        {
            return RenderPages(nodes, layoutWidth, pageLayoutHeight, expandAll, scale, false);
        }

        /// <summary>
        /// Như <see cref="RenderPages(IList{TraceTimelineNode}, int, int, bool, float)"/>; includeDetail = true: mỗi node là một thẻ cao
        /// thay đổi hiện đầy đủ chi tiết (như panel chi tiết trên màn hình), ngắt trang theo chiều cao thật của thẻ.
        /// </summary>
        public static List<Bitmap> RenderPages(IList<TraceTimelineNode> nodes, int layoutWidth,
            int pageLayoutHeight, bool expandAll, float scale, bool includeDetail)
        {
            var pages = new List<Bitmap>();
            if (nodes == null || nodes.Count == 0) return pages;
            layoutWidth = Math.Max(700, layoutWidth); // >= NarrowWidth để giữ bố cục hai phía
            scale = Math.Max(1F, scale);

            using (var c = new TraceTimelineControl())
            {
                c._layoutWidthOverride = layoutWidth;
                c._detailMode = includeDetail;
                c._maxCardHeight = includeDetail ? Math.Max(60, pageLayoutHeight - 2 * c.TopPadding - 12) : 0;
                c.SetNodes(nodes, string.Empty);
                if (expandAll)
                {
                    c._collapsed.Clear();
                    c.RebuildVisible();
                }
                c._selected = -1;
                c.RecomputeLayout();

                int count = c._nodes.Count;
                if (count == 0) return pages;
                int pad = c.TopPadding;
                int avail = pageLayoutHeight - 2 * pad;

                // Chia node vào các trang: bố cục thường = số hàng cố định mỗi trang; có chi tiết = gói theo chiều cao thật của thẻ.
                var ranges = new List<int[]>(); // {firstNode, endNode(exclusive), top, bottom}
                if (!includeDetail)
                {
                    int rowH = c.RowHeight;
                    int rowsPerPage = Math.Max(1, avail / rowH);
                    for (int first = 0; first < count; first += rowsPerPage)
                    {
                        int top = pad + first * rowH;
                        ranges.Add(new[] { first, Math.Min(count, first + rowsPerPage), top, top + rowsPerPage * rowH });
                    }
                }
                else
                {
                    int i = 0;
                    while (i < count)
                    {
                        int first = i, used = 0;
                        while (i < count && (i == first || used + c._rowHeights[i] <= avail))
                        {
                            used += c._rowHeights[i];
                            i++;
                        }
                        int top = c._rowTops[first];
                        ranges.Add(new[] { first, i, top, top + used });
                    }
                }

                foreach (int[] range in ranges)
                {
                    var bmp = new Bitmap((int)Math.Round(layoutWidth * scale), (int)Math.Round(pageLayoutHeight * scale),
                        System.Drawing.Imaging.PixelFormat.Format24bppRgb);
                    bmp.SetResolution(96F * scale, 96F * scale);
                    using (Graphics g = Graphics.FromImage(bmp))
                    {
                        g.Clear(Color.White);
                        g.SmoothingMode = SmoothingMode.AntiAlias;
                        g.ScaleTransform(scale, scale);
                        g.TranslateTransform(0, -(range[2] - pad));
                        c.PaintNodes(g, range[2], range[3], false); // đúng các node của trang này
                    }
                    pages.Add(bmp);
                }
            }
            return pages;
        }

        public static Color KindColor(TraceNodeKind kind)
        {
            switch (kind)
            {
                case TraceNodeKind.Delivery: return Color.FromArgb(33, 150, 243);
                case TraceNodeKind.DeliveryLot: return Color.FromArgb(0, 172, 193);
                case TraceNodeKind.Production: return Color.FromArgb(255, 152, 0);
                case TraceNodeKind.StockIn: return Color.FromArgb(76, 175, 80);
                case TraceNodeKind.StockOut: return Color.FromArgb(142, 68, 173);
                case TraceNodeKind.StockOther: return Color.FromArgb(96, 125, 139);
                case TraceNodeKind.Component: return Color.FromArgb(121, 85, 72);
                case TraceNodeKind.BomGroup: return Color.FromArgb(78, 52, 46);
                case TraceNodeKind.Missing: return Color.FromArgb(229, 57, 53);
                default: return Color.FromArgb(198, 40, 40);
            }
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            Graphics g = e.Graphics;
            g.Clear(BackColor);
            g.SmoothingMode = SmoothingMode.AntiAlias;

            if (_nodes.Count == 0)
            {
                DrawText(g, _emptyText, _bodyFont, ClientRectangle, Color.Gray,
                    StringAlignment.Center, StringAlignment.Center, true);
                return;
            }

            g.TranslateTransform(AutoScrollPosition.X, AutoScrollPosition.Y);

            PaintNodes(g, -AutoScrollPosition.Y, -AutoScrollPosition.Y + ClientSize.Height, true);

            // Nhãn zoom (cố định góc phải dưới, không cuộn theo nội dung).
            g.ResetTransform();
            if (Math.Abs(_zoom - 1F) > 0.001F)
            {
                string label = "Zoom " + Math.Round(_zoom * 100) + "%  (Ctrl+0: đặt lại)";
                using (var font = new Font("Segoe UI", 8F, FontStyle.Regular))
                {
                    int w = TextWidth(g, label, font) + 12;
                    var box = new Rectangle(ClientSize.Width - w - 6, ClientSize.Height - 24, w, 18);
                    using (var bg = new SolidBrush(Color.FromArgb(200, 40, 48, 60)))
                        g.FillRectangle(bg, box);
                    DrawText(g, label, font, box, Color.White, StringAlignment.Center, StringAlignment.Center, false);
                }
            }
        }


        /// <summary>
        /// Vẽ đường nối + thẻ + vòng tròn trong dải [viewTop, viewBottom] (toạ độ bố cục, đã nhân zoom).
        /// Dùng chung cho màn hình (OnPaint) và bản in/PDF (RenderPages) để hai nơi luôn giống nhau.
        /// </summary>
        private void PaintNodes(Graphics g, int viewTop, int viewBottom, bool showSelection)
        {
            // Đường dọc nối các node.
            if (_centers.Count > 1)
            {
                using (var pen = new Pen(Color.FromArgb(176, 184, 196), 3F * _zoom))
                    g.DrawLine(pen, _centers[0], _centers[_centers.Count - 1]);
            }

            for (int i = 0; i < _nodes.Count; i++)
            {
                Rectangle card = _cards[i];
                if (card.Bottom < viewTop - 4 || card.Top > viewBottom + 4) continue;

                TraceTimelineNode node = _nodes[i];
                Color color = KindColor(node.Kind);
                Point c = _centers[i];
                bool selected = showSelection && i == _selected;
                bool onRight = _cardOnRight[i];

                // Nét đứt nối vòng tròn -> thẻ.
                using (var dash = new Pen(color, 1.6F * _zoom) { DashStyle = DashStyle.Dash })
                {
                    int x1 = onRight ? c.X + CircleRadius : c.X - CircleRadius;
                    int x2 = onRight ? card.Left : card.Right;
                    g.DrawLine(dash, x1, c.Y, x2, c.Y);
                }

                // Thẻ nội dung.
                using (var path = RoundedRect(card, S(8)))
                {
                    using (var fill = new SolidBrush(selected ? Color.FromArgb(255, 248, 235) : Color.White))
                        g.FillPath(fill, path);
                    using (var border = new Pen(selected ? color : Color.FromArgb(214, 220, 228), (selected ? 2F : 1F) * _zoom))
                        g.DrawPath(border, path);
                }

                if (_detailMode) DrawDetailCard(g, card, node, color);
                else DrawCardText(g, card, node, color);

                // Vòng tròn đánh số.
                var circle = new Rectangle(c.X - CircleRadius, c.Y - CircleRadius, CircleRadius * 2, CircleRadius * 2);
                using (var white = new SolidBrush(Color.White))
                    g.FillEllipse(white, circle);
                using (var ring = new Pen(color, 3.5F * _zoom))
                    g.DrawEllipse(ring, circle);
                DrawText(g, (i + 1).ToString(), _numberFont, circle, color,
                    StringAlignment.Center, StringAlignment.Center, false);
            }
        }

        // Graphics.DrawString (không dùng TextRenderer) vì TextRenderer bỏ qua TranslateTransform:
        // chữ bị lệch khỏi thẻ/vòng tròn và mất khi cuộn.
        private static void DrawText(Graphics g, string text, Font font, Rectangle rect, Color color,
            StringAlignment h, StringAlignment v, bool wrap)
        {
            using (var brush = new SolidBrush(color))
            using (var fmt = new StringFormat())
            {
                fmt.Alignment = h;
                fmt.LineAlignment = v;
                fmt.Trimming = StringTrimming.EllipsisCharacter;
                fmt.FormatFlags = wrap ? StringFormatFlags.LineLimit : (StringFormatFlags.NoWrap | StringFormatFlags.LineLimit);
                g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;
                g.DrawString(text ?? string.Empty, font, brush, new RectangleF(rect.X, rect.Y, rect.Width, rect.Height), fmt);
            }
        }

        private static int TextWidth(Graphics g, string text, Font font)
        {
            return (int)Math.Ceiling(g.MeasureString(text ?? string.Empty, font, 10000).Width);
        }

        private void DrawCardText(Graphics g, Rectangle card, TraceTimelineNode node, Color color)
        {
            int pad = S(9);
            int innerWidth = card.Width - pad * 2;

            // Nhãn (pill) tiêu đề. Node đầu nhóm BOM có ▼ (đang mở) / ▶ (đang thu gọn).
            string title = node.IsGroupHeader ? (IsGroupExpanded(node) ? "▼ " : "▶ ") + node.Title : node.Title;
            int pillWidth = Math.Min(innerWidth, TextWidth(g, title, _titleFont) + S(18));
            var pill = new Rectangle(card.Left + pad, card.Top + S(7), pillWidth, S(20));
            using (var path = RoundedRect(pill, S(10)))
            using (var brush = new SolidBrush(Color.FromArgb(46, color)))
                g.FillPath(brush, path);
            DrawText(g, title, _titleFont, pill, Darken(color),
                StringAlignment.Center, StringAlignment.Center, false);

            // Thời gian (nổi bật như năm trong mẫu timeline).
            string time = node.EventTime.HasValue ? node.EventTime.Value.ToString("dd/MM/yyyy HH:mm") : "Không có thời gian";
            var timeRect = new Rectangle(card.Left + pad, card.Top + S(30), innerWidth, S(20));
            DrawText(g, time, _timeFont, timeRect, Darken(color),
                StringAlignment.Near, StringAlignment.Center, false);

            // Mô tả: LOT + chi tiết.
            string body = "LOT: " + TraceTimelineNode.ValueOrDash(node.LotNo) + Environment.NewLine + (node.Subtitle ?? string.Empty);
            var bodyRect = new Rectangle(card.Left + pad, card.Top + S(51), innerWidth, card.Height - S(55));
            DrawText(g, body, _bodyFont, bodyRect, Color.FromArgb(60, 60, 60),
                StringAlignment.Near, StringAlignment.Near, true);
        }

        protected override void OnMouseClick(MouseEventArgs e)
        {
            base.OnMouseClick(e);
            Focus();
            int index = HitTest(e.Location);
            if (index < 0) return;
            SelectNode(index);
            // Bấm vào node đầu nhóm cây BOM: mở / thu gọn các LOT linh kiện của nhóm.
            TraceTimelineNode node = index < _nodes.Count ? _nodes[index] : null;
            if (node != null && node.IsGroupHeader) ToggleGroup(node);
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            Cursor = HitTest(e.Location) >= 0 ? Cursors.Hand : Cursors.Default;
        }

        protected override bool IsInputKey(Keys keyData)
        {
            return keyData == Keys.Up || keyData == Keys.Down || keyData == Keys.Left || keyData == Keys.Right ||
                   keyData == Keys.Enter || keyData == Keys.Space || base.IsInputKey(keyData);
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (e.Control)
            {
                if (e.KeyCode == Keys.Oemplus || e.KeyCode == Keys.Add) { ZoomIn(); e.Handled = true; return; }
                if (e.KeyCode == Keys.OemMinus || e.KeyCode == Keys.Subtract) { ZoomOut(); e.Handled = true; return; }
                if (e.KeyCode == Keys.D0 || e.KeyCode == Keys.NumPad0) { ResetZoom(); e.Handled = true; return; }
            }
            TraceTimelineNode current = SelectedNode;
            if (current != null && current.IsGroupHeader)
            {
                if (e.KeyCode == Keys.Enter || e.KeyCode == Keys.Space) { ToggleGroup(current); e.Handled = true; return; }
                if (e.KeyCode == Keys.Right) { SetGroupExpanded(current, true); e.Handled = true; return; }
                if (e.KeyCode == Keys.Left) { SetGroupExpanded(current, false); e.Handled = true; return; }
            }
            if (e.KeyCode == Keys.Down) { SelectNode(Math.Min(_nodes.Count - 1, _selected + 1)); EnsureVisible(_selected); e.Handled = true; }
            else if (e.KeyCode == Keys.Up) { SelectNode(Math.Max(0, _selected - 1)); EnsureVisible(_selected); e.Handled = true; }
        }

        private void EnsureVisible(int index)
        {
            if (index < 0 || index >= _cards.Count) return;
            Rectangle card = _cards[index];
            int top = -AutoScrollPosition.Y;
            if (card.Top < top) AutoScrollPosition = new Point(0, Math.Max(0, card.Top - S(8)));
            else if (card.Bottom > top + ClientSize.Height) AutoScrollPosition = new Point(0, card.Bottom - ClientSize.Height + S(8));
        }

        private int HitTest(Point clientPoint)
        {
            var p = new Point(clientPoint.X - AutoScrollPosition.X, clientPoint.Y - AutoScrollPosition.Y);
            for (int i = 0; i < _cards.Count; i++)
            {
                if (_cards[i].Contains(p)) return i;
                int dx = p.X - _centers[i].X, dy = p.Y - _centers[i].Y;
                if (dx * dx + dy * dy <= CircleRadius * CircleRadius) return i;
            }
            return -1;
        }

        private static GraphicsPath RoundedRect(Rectangle r, int radius)
        {
            int d = Math.Max(2, Math.Min(radius * 2, Math.Min(r.Width, r.Height)));
            var path = new GraphicsPath();
            path.AddArc(r.Left, r.Top, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Top, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        private static Color Darken(Color c)
        {
            return Color.FromArgb(c.A, (int)(c.R * 0.78), (int)(c.G * 0.78), (int)(c.B * 0.78));
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                DisposeFonts();
            }
            base.Dispose(disposing);
        }
    }
}
