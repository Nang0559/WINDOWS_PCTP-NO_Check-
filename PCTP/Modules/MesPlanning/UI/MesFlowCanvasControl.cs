using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
using System.Windows.Forms;

namespace PCTP.Modules.MesPlanning.UI
{
    public enum FlowNodeVisual { Disabled, Ready, Done, Current }

    public sealed class FlowNodeEventArgs : EventArgs
    {
        public FlowNodeEventArgs(string key, bool enabled, string tooltip) { Key = key; Enabled = enabled; Tooltip = tooltip ?? string.Empty; }
        public string Key { get; private set; }
        public bool Enabled { get; private set; }
        public string Tooltip { get; private set; }
    }

    /// <summary>
    /// Nền vẽ sơ đồ quy trình MES theo "canvas logic" cố định (1288 x 580) rồi co giãn đều theo kích thước control,
    /// nên chữ luôn đúng tỉ lệ. Khi control rộng hơn tỉ lệ thiết kế, các cột / ô được GIÃN NGANG (tối đa 1,5 lần) để sơ đồ phủ đều chiều rộng
    /// thay vì để trống một dải bên phải; chữ trong ô tự thu nhỏ vừa ô, không bị đè hay cắt. Control chỉ vẽ và phát sự kiện NodeClicked; việc cho phép bấm do form quyết định.
    /// Thành phần: cột (lane), khung nhóm, ô thông tin, ô lệnh (bấm được), nhãn trạng thái (pill), ghi chú, đường nối và dải cảnh báo.
    /// </summary>
    public abstract class MesFlowCanvasControl : Control
    {
        public const float CanvasWidth = 1288f;
        public const float CanvasHeight = 580f;

        private sealed class Lane { public string Title; public float X0, X1; public bool Done; }
        private sealed class Group { public RectangleF Rect; public string Title, Subtitle; }
        private sealed class Box { public RectangleF Rect; public string Text, Sub; }
        private sealed class Pill { public string Key; public RectangleF Rect; public string Text; public Color Accent; public bool Active, Always, Clickable; }
        private sealed class Note { public PointF At; public string Text; public bool Bold; public Color Color; }
        private sealed class Connector { public PointF[] Points; public bool Arrow; public string Label; public PointF LabelAt; }

        private sealed class Node
        {
            public string Key, Caption, Tip = string.Empty;
            public Color Accent;
            public FlowNodeVisual Visual = FlowNodeVisual.Disabled;
            public bool Enabled;
            public string AlertText = string.Empty;
            public Color AlertColor = Color.FromArgb(46, 110, 190);
            public RectangleF Rect;
        }

        private readonly List<Lane> _lanes = new List<Lane>();
        private readonly List<Group> _groups = new List<Group>();
        private readonly List<Box> _boxes = new List<Box>();
        private readonly List<Pill> _pills = new List<Pill>();
        private readonly List<Note> _notes = new List<Note>();
        private readonly List<Connector> _connectors = new List<Connector>();
        private readonly List<Node> _nodes = new List<Node>();
        private readonly Dictionary<string, Node> _nodeByKey = new Dictionary<string, Node>();
        private readonly Dictionary<string, Pill> _pillByKey = new Dictionary<string, Pill>();
        private readonly ToolTip _toolTip = new ToolTip();
        private Node _hot;
        private int _activeLane = -1;
        private string _banner = string.Empty;
        private const float MaxStretch = 1.5f;
        private float _scale = 1f, _offsetX, _offsetY, _stretch = 1f;

        // Zoom / di chuyển (pan) theo toạ độ MÀN HÌNH, nằm ngoài phép co giãn canvas: 1.0 = vừa khung như trước.
        private const float MinZoom = 1f, MaxZoom = 3f, ZoomStep = 1.15f;
        private float _zoom = 1f, _panX, _panY;
        private bool _dragging, _overChip;
        private Point _dragStart;
        private PointF _panStart;
        private const int ChipButton = 22, ChipHeight = 20, ChipMargin = 6;

        public event EventHandler<FlowNodeEventArgs> NodeClicked;

        protected MesFlowCanvasControl()
        {
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            MinimumSize = new Size(760, 340);
            Size = new Size(1000, 450);
            Font = new Font("Segoe UI", 9F);
        }

        // ------------------------------------------------------------------ dựng sơ đồ (dùng ở constructor lớp con)
        protected void AddLane(string title, float x0, float x1)
        {
            _lanes.Add(new Lane { Title = title, X0 = x0, X1 = x1 });
        }

        protected void AddGroup(float x, float y, float w, float h, string title, string subtitle)
        {
            _groups.Add(new Group { Rect = new RectangleF(x, y, w, h), Title = title, Subtitle = subtitle });
        }

        protected void AddBox(float x, float y, float w, float h, string text, string sub)
        {
            _boxes.Add(new Box { Rect = new RectangleF(x, y, w, h), Text = text, Sub = sub });
        }

        protected void AddNode(string key, string caption, float x, float y, float w, float h, Color accent)
        {
            var node = new Node { Key = key, Caption = caption, Accent = accent, Rect = new RectangleF(x, y, w, h) };
            _nodes.Add(node);
            _nodeByKey[key] = node;
        }

        /// <summary>Nhãn trạng thái. always=true: luôn tô màu (ví dụ Số lượng OK / NG).</summary>
        protected void AddPill(string key, string text, float x, float y, float w, float h, Color accent, bool always)
        {
            var pill = new Pill { Key = key, Text = text, Rect = new RectangleF(x, y, w, h), Accent = accent, Always = always };
            _pills.Add(pill);
            if (!string.IsNullOrEmpty(key)) _pillByKey[key] = pill;
        }

        /// <summary>Cho phép bấm một nhãn trạng thái như một ô thao tác (phát NodeClicked với khóa của nhãn).</summary>
        protected void AllowPillClick(string key)
        {
            Pill pill;
            if (_pillByKey.TryGetValue(key, out pill)) pill.Clickable = true;
        }

        private Pill HitClickablePill(Point point)
        {
            UpdateTransform();
            PointF p = ToCanvas(point);
            foreach (var pill in _pills)
                if (pill.Clickable && Sx(pill.Rect).Contains(p)) return pill;
            return null;
        }

        protected void AddNote(float x, float y, string text, bool bold, Color color)
        {
            _notes.Add(new Note { At = new PointF(x, y), Text = text, Bold = bold, Color = color });
        }

        protected void AddConnector(bool arrow, params float[] xy)
        {
            var points = new PointF[xy.Length / 2];
            for (int i = 0; i < points.Length; i++) points[i] = new PointF(xy[i * 2], xy[i * 2 + 1]);
            _connectors.Add(new Connector { Points = points, Arrow = arrow });
        }

        protected void AddLabeledConnector(string label, float labelX, float labelY, params float[] xy)
        {
            var points = new PointF[xy.Length / 2];
            for (int i = 0; i < points.Length; i++) points[i] = new PointF(xy[i * 2], xy[i * 2 + 1]);
            _connectors.Add(new Connector { Points = points, Arrow = true, Label = label, LabelAt = new PointF(labelX, labelY) });
        }

        protected void SetBanner(string text)
        {
            _banner = text ?? string.Empty;
        }

        // ------------------------------------------------------------------ API cho form
        public void SetNode(string key, FlowNodeVisual visual, bool enabled, string tooltip)
        {
            Node node;
            if (!_nodeByKey.TryGetValue(key, out node)) return;
            string tip = tooltip ?? string.Empty;
            if (node.Visual == visual && node.Enabled == enabled && node.Tip == tip) return;
            node.Visual = visual;
            node.Enabled = enabled;
            node.Tip = tip;
            Invalidate();
        }

        /// <summary>Badge cảnh báo tùy chọn trên node; text rỗng sẽ trở về biểu tượng thông tin mặc định.</summary>
        public void SetNodeAlert(string key, string text, Color color)
        {
            Node node;
            if (!_nodeByKey.TryGetValue(key, out node)) return;
            string value = text ?? string.Empty;
            if (node.AlertText == value && node.AlertColor == color) return;
            node.AlertText = value;
            node.AlertColor = color;
            Invalidate();
        }

        public void SetPill(string key, bool active)
        {
            Pill pill;
            if (!_pillByKey.TryGetValue(key, out pill) || pill.Active == active) return;
            pill.Active = active;
            Invalidate();
        }

        public void SetPillText(string key, string text)
        {
            Pill pill;
            if (!_pillByKey.TryGetValue(key, out pill) || pill.Text == text) return;
            pill.Text = text;
            Invalidate();
        }

        /// <summary>Cột đã hoàn tất: tô xanh nhạt và thêm dấu ✔ ở tiêu đề (cột đang ở bước hiện tại vẫn ưu tiên màu "đang làm").</summary>
        public void SetLaneDone(int lane, bool done)
        {
            if (lane < 0 || lane >= _lanes.Count || _lanes[lane].Done == done) return;
            _lanes[lane].Done = done;
            Invalidate();
        }

        /// <summary>Cột đang ở bước hiện tại được tô nền; -1 = không tô.</summary>
        public void SetActiveLane(int lane)
        {
            if (_activeLane == lane) return;
            _activeLane = lane;
            Invalidate();
        }

        // ------------------------------------------------------------------ vẽ
        private void UpdateTransform()
        {
            float sx = ClientSize.Width / CanvasWidth;
            float sy = ClientSize.Height / CanvasHeight;
            _scale = Math.Max(0.2f, Math.Min(sx, sy));
            // Control rộng hơn tỉ lệ thiết kế: giãn bố cục theo chiều ngang (chữ giữ nguyên tỉ lệ vì chỉ giãn hình học).
            _stretch = Math.Min(MaxStretch, Math.Max(1f, ClientSize.Width / (CanvasWidth * _scale)));
            _offsetX = Math.Max(0f, (ClientSize.Width - CanvasWidth * _stretch * _scale) / 2f);
            _offsetY = 0f;
        }

        private RectangleF Sx(RectangleF r)
        {
            return new RectangleF(r.X * _stretch, r.Y, r.Width * _stretch, r.Height);
        }

        private PointF Sx(PointF p)
        {
            return new PointF(p.X * _stretch, p.Y);
        }

        private PointF ToCanvas(Point p)
        {
            return new PointF(((p.X - _panX) / _zoom - _offsetX) / _scale, ((p.Y - _panY) / _zoom - _offsetY) / _scale);
        }

        private static Font PixelFont(float px, FontStyle style)
        {
            return new Font("Segoe UI", px, style, GraphicsUnit.Pixel);
        }

        /// <summary>Font có cỡ lớn nhất (không quá basePx, không nhỏ hơn 8px) để chữ vừa khung; người gọi tự Dispose.</summary>
        private static Font FitFont(Graphics g, string text, float basePx, FontStyle style, SizeF area, bool wrap)
        {
            float px = basePx;
            while (px > 8f)
            {
                using (var f = PixelFont(px, style))
                {
                    SizeF s = wrap ? g.MeasureString(text, f, Math.Max(1, (int)area.Width)) : g.MeasureString(text, f, 100000);
                    if (s.Height <= area.Height + 1f && (wrap || s.Width <= area.Width)) break;
                }
                px -= 0.5f;
            }
            return PixelFont(Math.Max(8f, px), style);
        }

        private static void DrawFit(Graphics g, string text, RectangleF rect, float basePx, FontStyle style, Brush brush, StringFormat format, bool wrap)
        {
            using (var f = FitFont(g, text, basePx, style, rect.Size, wrap))
                g.DrawString(text, f, brush, rect, format);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAlias;
            g.Clear(Color.FromArgb(247, 249, 252));
            UpdateTransform();
            g.TranslateTransform(_panX, _panY);
            g.ScaleTransform(_zoom, _zoom);
            g.TranslateTransform(_offsetX, _offsetY);
            g.ScaleTransform(_scale, _scale);

            using (var small = PixelFont(11f, FontStyle.Regular))
            using (var center = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center, Trimming = StringTrimming.EllipsisCharacter })
            using (var oneLine = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center, Trimming = StringTrimming.None, FormatFlags = StringFormatFlags.NoWrap })
            using (var left = new StringFormat { Alignment = StringAlignment.Near, LineAlignment = StringAlignment.Near })
            {
                DrawLanes(g, center);
                foreach (var group in _groups) DrawGroup(g, group, Sx(group.Rect), oneLine);
                foreach (var c in _connectors) DrawConnector(g, c, small, center);
                foreach (var box in _boxes) DrawBox(g, box, Sx(box.Rect), oneLine);
                foreach (var pill in _pills) DrawPill(g, pill, Sx(pill.Rect), oneLine);
                foreach (var note in _notes) DrawNote(g, note, small, left);
                foreach (var node in _nodes) DrawNode(g, node, Sx(node.Rect), oneLine);
                DrawBanner(g);
            }
            g.ResetTransform();
            DrawZoomChip(g);
        }

        // ------------------------------------------------------------------ zoom / pan
        private Rectangle ChipRect(int index)
        {
            // 3 nút: [-] [+] [reset]; neo góc phải trên của control (toạ độ màn hình, không bị zoom).
            int right = ClientSize.Width - ChipMargin;
            int x = right - ChipButton * (3 - index);
            return new Rectangle(x, 2, ChipButton, ChipHeight);
        }

        private int ChipHit(Point p)
        {
            for (int i = 0; i < 3; i++)
                if (ChipRect(i).Contains(p)) return i;
            return -1;
        }

        private void DrawZoomChip(Graphics g)
        {
            string[] glyph = { "\u2212", "+", "\u27F2" };
            using (var font = new Font("Segoe UI", 9.5F, FontStyle.Bold))
            using (var fmt = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            using (var border = new Pen(Color.FromArgb(190, 198, 210)))
            using (var text = new SolidBrush(Color.FromArgb(50, 60, 75)))
            using (var dim = new SolidBrush(Color.FromArgb(150, 158, 170)))
            {
                for (int i = 0; i < 3; i++)
                {
                    Rectangle r = ChipRect(i);
                    bool enabled = i == 0 ? _zoom > MinZoom + 0.001f : i == 1 ? _zoom < MaxZoom - 0.001f : _zoom > MinZoom + 0.001f;
                    using (var back = new SolidBrush(Color.FromArgb(enabled ? 235 : 190, 255, 255, 255)))
                        g.FillRectangle(back, r);
                    g.DrawRectangle(border, r);
                    g.DrawString(glyph[i], font, enabled ? text : dim, r, fmt);
                }
            }
        }

        private void ClampPan()
        {
            float minX = ClientSize.Width * (1f - _zoom), minY = ClientSize.Height * (1f - _zoom);
            _panX = Math.Max(minX, Math.Min(0f, _panX));
            _panY = Math.Max(minY, Math.Min(0f, _panY));
        }

        private void SetZoom(float zoom, PointF anchor)
        {
            zoom = Math.Max(MinZoom, Math.Min(MaxZoom, zoom));
            if (zoom < MinZoom + 0.02f) zoom = MinZoom;
            if (Math.Abs(zoom - _zoom) < 0.0001f) return;
            float ratio = zoom / _zoom;
            _panX = anchor.X - (anchor.X - _panX) * ratio;
            _panY = anchor.Y - (anchor.Y - _panY) * ratio;
            _zoom = zoom;
            if (_zoom <= MinZoom) { _panX = 0f; _panY = 0f; }
            ClampPan();
            Invalidate();
        }

        /// <summary>Về 100% (vừa khung).</summary>
        public void ResetZoom()
        {
            _zoom = 1f; _panX = 0f; _panY = 0f;
            Invalidate();
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            ClampPan();
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            if ((ModifierKeys & Keys.Control) == Keys.Control)
            {
                SetZoom(e.Delta > 0 ? _zoom * ZoomStep : _zoom / ZoomStep, e.Location);
                var handled = e as HandledMouseEventArgs;
                if (handled != null) handled.Handled = true;
                return;
            }
            if (_zoom > MinZoom)
            {
                float step = e.Delta / 120f * 48f;
                if ((ModifierKeys & Keys.Shift) == Keys.Shift) _panX += step; else _panY += step;
                ClampPan();
                Invalidate();
                var handled = e as HandledMouseEventArgs;
                if (handled != null) handled.Handled = true;
                return;
            }
            base.OnMouseWheel(e);
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            base.OnMouseDown(e);
            Focus();   // để nhận Ctrl + lăn chuột / phím tắt sau khi bấm vào sơ đồ
            if (e.Button != MouseButtons.Left || _zoom <= MinZoom || ChipHit(e.Location) >= 0 || HitTest(e.Location) != null || HitClickablePill(e.Location) != null) return;
            _dragging = true;
            _dragStart = e.Location;
            _panStart = new PointF(_panX, _panY);
            Cursor = Cursors.SizeAll;
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            base.OnMouseUp(e);
            if (!_dragging) return;
            _dragging = false;
            Cursor = Cursors.Default;
        }

        protected override void OnMouseDoubleClick(MouseEventArgs e)
        {
            base.OnMouseDoubleClick(e);
            if (e.Button == MouseButtons.Left && ChipHit(e.Location) < 0 && HitTest(e.Location) == null) ResetZoom();
        }

        protected override bool IsInputKey(Keys keyData)
        {
            return (keyData & Keys.Control) == Keys.Control || base.IsInputKey(keyData);
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            base.OnKeyDown(e);
            if (!e.Control) return;
            PointF centre = new PointF(ClientSize.Width / 2f, ClientSize.Height / 2f);
            if (e.KeyCode == Keys.D0 || e.KeyCode == Keys.NumPad0) { ResetZoom(); e.Handled = true; }
            else if (e.KeyCode == Keys.Oemplus || e.KeyCode == Keys.Add) { SetZoom(_zoom * ZoomStep, centre); e.Handled = true; }
            else if (e.KeyCode == Keys.OemMinus || e.KeyCode == Keys.Subtract) { SetZoom(_zoom / ZoomStep, centre); e.Handled = true; }
        }

        private void DrawLanes(Graphics g, StringFormat center)
        {
            using (var sep = new Pen(Color.FromArgb(218, 223, 231)))
            using (var activeBrush = new SolidBrush(Color.FromArgb(46, 110, 190)))
            using (var normalBrush = new SolidBrush(Color.FromArgb(40, 48, 60)))
            using (var tint = new SolidBrush(Color.FromArgb(232, 240, 251)))
            using (var doneTint = new SolidBrush(Color.FromArgb(234, 246, 238)))
            using (var doneBrush = new SolidBrush(Color.FromArgb(24, 110, 66)))
            {
                for (int i = 0; i < _lanes.Count; i++)
                {
                    var l = _lanes[i];
                    float x0 = l.X0 * _stretch, x1 = l.X1 * _stretch;
                    bool active = i == _activeLane;
                    bool done = l.Done && !active;
                    if (active) g.FillRectangle(tint, x0, 4, x1 - x0, 500);
                    else if (done) g.FillRectangle(doneTint, x0, 4, x1 - x0, 500);
                    if (i > 0) g.DrawLine(sep, x0, 8, x0, 500);
                    // Tiêu đề cột được phép xuống dòng nhưng tự thu nhỏ để luôn nằm gọn trong 50px phía trên.
                    DrawFit(g, done ? "\u2714 " + l.Title : l.Title, new RectangleF(x0 + 4, 4, x1 - x0 - 8, 50), 14f, FontStyle.Bold,
                        active ? activeBrush : done ? doneBrush : normalBrush, center, true);
                }
            }
        }

        private static void DrawGroup(Graphics g, Group group, RectangleF rect, StringFormat oneLine)
        {
            using (var path = RoundedRectangle(rect, 10f))
            using (var fill = new SolidBrush(Color.White))
            using (var border = new Pen(Color.FromArgb(214, 220, 229), 1.2f))
            using (var text = new SolidBrush(Color.FromArgb(30, 36, 46)))
            using (var sub = new SolidBrush(Color.FromArgb(95, 105, 120)))
            {
                g.FillPath(fill, path);
                g.DrawPath(border, path);
                DrawFit(g, group.Title, new RectangleF(rect.X + 6, rect.Y + 8, rect.Width - 12, 20), 13f, FontStyle.Bold, text, oneLine, false);
                if (!string.IsNullOrEmpty(group.Subtitle))
                    DrawFit(g, group.Subtitle, new RectangleF(rect.X + 6, rect.Y + 28, rect.Width - 12, 18), 11f, FontStyle.Regular, sub, oneLine, false);
            }
        }

        private void DrawConnector(Graphics g, Connector c, Font small, StringFormat center)
        {
            var points = new PointF[c.Points.Length];
            for (int i = 0; i < points.Length; i++) points[i] = Sx(c.Points[i]);
            using (var pen = new Pen(Color.FromArgb(125, 140, 160), 1.6f))
            {
                if (c.Arrow) pen.CustomEndCap = new AdjustableArrowCap(4.5f, 4.5f, true);
                g.DrawLines(pen, points);
            }
            if (string.IsNullOrEmpty(c.Label)) return;
            PointF at = Sx(c.LabelAt);
            SizeF size = g.MeasureString(c.Label, small);
            var r = new RectangleF(at.X - size.Width / 2f - 3, at.Y - size.Height / 2f, size.Width + 6, size.Height);
            using (var back = new SolidBrush(Color.FromArgb(247, 249, 252)))
            using (var text = new SolidBrush(Color.FromArgb(60, 70, 85)))
            {
                g.FillRectangle(back, r);
                g.DrawString(c.Label, small, text, r, center);
            }
        }

        private static void DrawBox(Graphics g, Box box, RectangleF rect, StringFormat oneLine)
        {
            using (var path = RoundedRectangle(rect, 7f))
            using (var fill = new SolidBrush(Color.White))
            using (var border = new Pen(Color.FromArgb(190, 198, 210), 1.2f))
            using (var text = new SolidBrush(Color.FromArgb(30, 36, 46)))
            using (var sub = new SolidBrush(Color.FromArgb(95, 105, 120)))
            {
                g.FillPath(fill, path);
                g.DrawPath(border, path);
                float pad = 6f;
                if (string.IsNullOrEmpty(box.Sub))
                    DrawFit(g, box.Text, new RectangleF(rect.X + pad, rect.Y, rect.Width - 2 * pad, rect.Height), 12.5f, FontStyle.Regular, text, oneLine, false);
                else
                {
                    var top = new RectangleF(rect.X + pad, rect.Y + 2, rect.Width - 2 * pad, rect.Height / 2f);
                    var bottom = new RectangleF(rect.X + pad, rect.Y + rect.Height / 2f - 2, rect.Width - 2 * pad, rect.Height / 2f);
                    DrawFit(g, box.Text, top, 12.5f, FontStyle.Regular, text, oneLine, false);
                    DrawFit(g, box.Sub, bottom, 11f, FontStyle.Regular, sub, oneLine, false);
                }
            }
        }

        private static void DrawPill(Graphics g, Pill pill, RectangleF rect, StringFormat oneLine)
        {
            bool filled = pill.Active || pill.Always;
            Color fill = filled ? pill.Accent : Color.FromArgb(238, 241, 245);
            Color border = filled ? pill.Accent : Color.FromArgb(170, 180, 195);
            Color text = filled ? Color.White : Color.FromArgb(70, 80, 95);
            using (var path = RoundedRectangle(rect, rect.Height / 2f))
            using (var fillBrush = new SolidBrush(fill))
            using (var borderPen = new Pen(border, 1.2f))
            using (var textBrush = new SolidBrush(text))
            {
                g.FillPath(fillBrush, path);
                g.DrawPath(borderPen, path);
                DrawFit(g, pill.Text, new RectangleF(rect.X + 8, rect.Y, rect.Width - 16, rect.Height), 11f, FontStyle.Regular, textBrush, oneLine, false);
            }
        }

        private void DrawNote(Graphics g, Note note, Font small, StringFormat left)
        {
            using (var font = new Font(small, note.Bold ? FontStyle.Bold : FontStyle.Regular))
            using (var brush = new SolidBrush(note.Color))
                g.DrawString(note.Text, font, brush, Sx(note.At), left);
        }

        private void DrawNode(Graphics g, Node node, RectangleF rect, StringFormat oneLine)
        {
            Color fill, border, text;
            string caption = node.Caption;
            switch (node.Visual)
            {
                case FlowNodeVisual.Current:
                    fill = node.Accent; border = node.Accent; text = Color.White; break;
                case FlowNodeVisual.Done:
                    fill = Color.FromArgb(226, 243, 233); border = Color.FromArgb(34, 139, 84);
                    text = Color.FromArgb(24, 110, 66); caption = "✔  " + caption; break;
                case FlowNodeVisual.Ready:
                    fill = node == _hot ? Color.FromArgb(226, 238, 252) : Color.FromArgb(244, 249, 255);
                    border = node.Accent; text = Color.FromArgb(30, 36, 46); break;
                default:
                    fill = Color.FromArgb(240, 241, 243); border = Color.FromArgb(205, 209, 215);
                    text = Color.FromArgb(140, 146, 156); break;
            }
            var shadow = rect;
            shadow.Offset(0, 2);
            using (var shadowPath = RoundedRectangle(shadow, 8f))
            using (var shadowBrush = new SolidBrush(Color.FromArgb(24, 30, 50, 80)))
                g.FillPath(shadowBrush, shadowPath);
            using (var path = RoundedRectangle(rect, 8f))
            using (var fillBrush = new SolidBrush(fill))
            using (var borderPen = new Pen(border, node.Visual == FlowNodeVisual.Ready || node.Visual == FlowNodeVisual.Current ? 2f : 1.3f))
            using (var textBrush = new SolidBrush(text))
            {
                g.FillPath(fillBrush, path);
                g.DrawPath(borderPen, path);
                var inner = rect;
                inner.Inflate(-8, -2);
                DrawFit(g, caption, inner, 13f, FontStyle.Bold, textBrush, oneLine, false);
                // Biểu tượng thông tin hiện trên mọi node; badge cảnh báo thay thế khi form cung cấp dữ liệu thực.
                float d = 17f;
                Color badgeColor = string.IsNullOrEmpty(node.AlertText) ? Color.FromArgb(65, 125, 190) : node.AlertColor;
                using (var badgeBrush = new SolidBrush(badgeColor))
                using (var badgeText = new SolidBrush(Color.White))
                using (var badgeFont = new Font("Segoe UI", 9f, FontStyle.Bold))
                {
                    string glyph = string.IsNullOrEmpty(node.AlertText) ? "i" : node.AlertText;
                    // Số đếm 2-3 ký tự (vd. "99+") làm badge rộng ra thành viên thuốc, vẫn neo ở góc trên phải node.
                    float w = Math.Max(d, g.MeasureString(glyph, badgeFont).Width - 2f);
                    var badge = new RectangleF(rect.Right - w - 5, rect.Top - 5, w, d);
                    using (var badgePath = RoundedRectangle(badge, d / 2f))
                        g.FillPath(badgeBrush, badgePath);
                    g.DrawString(glyph, badgeFont, badgeText, badge, oneLine);
                }
            }
        }

        private void DrawBanner(Graphics g)
        {
            if (_banner.Length == 0) return;
            var r = new RectangleF(14, 524, CanvasWidth * _stretch - 28, 40);
            using (var path = RoundedRectangle(r, 6f))
            using (var fill = new SolidBrush(Color.FromArgb(255, 244, 214)))
            using (var accent = new SolidBrush(Color.FromArgb(240, 170, 20)))
            using (var border = new Pen(Color.FromArgb(235, 205, 130), 1f))
            using (var text = new SolidBrush(Color.FromArgb(60, 50, 20)))
            using (var format = new StringFormat { Alignment = StringAlignment.Near, LineAlignment = StringAlignment.Center, Trimming = StringTrimming.None, FormatFlags = StringFormatFlags.NoWrap })
            {
                g.FillPath(fill, path);
                g.DrawPath(border, path);
                g.FillRectangle(accent, r.X, r.Y + 4, 5, r.Height - 8);
                DrawFit(g, "⚠  " + _banner, new RectangleF(r.X + 14, r.Y, r.Width - 24, r.Height), 12.5f, FontStyle.Regular, text, format, false);
            }
        }

        private static GraphicsPath RoundedRectangle(RectangleF r, float radius)
        {
            float d = Math.Min(radius * 2, Math.Min(r.Width, r.Height));
            var path = new GraphicsPath();
            path.AddArc(r.Left, r.Top, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Top, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.Left, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        // ------------------------------------------------------------------ chuột
        private Node HitTest(Point point)
        {
            UpdateTransform();
            PointF p = ToCanvas(point);
            foreach (var node in _nodes)
            {
                RectangleF r = Sx(node.Rect);
                if (r.Contains(p)) return node;
                // Badge số đếm neo ở góc trên phải và nhô lên 5px khỏi node: bấm vào badge cũng là bấm node.
                if (new RectangleF(r.Right - 44f, r.Top - 6f, 44f, 6f).Contains(p)) return node;
            }
            return null;
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            if (_dragging)
            {
                _panX = _panStart.X + (e.X - _dragStart.X);
                _panY = _panStart.Y + (e.Y - _dragStart.Y);
                ClampPan();
                Invalidate();
                return;
            }
            if (ChipHit(e.Location) >= 0)
            {
                _overChip = true;
                Cursor = Cursors.Hand;
                _hot = null;
                _toolTip.SetToolTip(this, "Phóng to / thu nhỏ: Ctrl + lăn chuột (bấm vào sơ đồ trước). Kéo để di chuyển. Nhấp đúp nền hoặc ⟲ để về 100% (" + (int)Math.Round(_zoom * 100) + "% hiện tại).");
                Invalidate();
                return;
            }
            if (_overChip)
            {
                _overChip = false;
                _hot = null;
                Cursor = Cursors.Default;
                _toolTip.SetToolTip(this, string.Empty);
            }
            var node = HitTest(e.Location);
            if (node == null && HitClickablePill(e.Location) != null)
            {
                _hot = null;
                Cursor = Cursors.Hand;
                Invalidate();
                return;
            }
            if (node == _hot) { if (node == null) Cursor = Cursors.Default; return; }
            _hot = node;
            Cursor = node != null && node.Enabled ? Cursors.Hand : Cursors.Default;
            _toolTip.SetToolTip(this, node != null && node.Tip.Length > 0 ? node.Tip : string.Empty);
            Invalidate();
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            base.OnMouseLeave(e);
            _overChip = false;
            if (_hot == null) return;
            _hot = null;
            Cursor = Cursors.Default;
            Invalidate();
        }

        protected override void OnMouseClick(MouseEventArgs e)
        {
            base.OnMouseClick(e);
            if (e.Button != MouseButtons.Left) return;
            int chip = ChipHit(e.Location);
            if (chip >= 0)
            {
                PointF centre = new PointF(ClientSize.Width / 2f, ClientSize.Height / 2f);
                if (chip == 0) SetZoom(_zoom / ZoomStep, centre);
                else if (chip == 1) SetZoom(_zoom * ZoomStep, centre);
                else ResetZoom();
                return;
            }
            var node = HitTest(e.Location);
            var handler = NodeClicked;
            if (node == null)
            {
                var pill = HitClickablePill(e.Location);
                if (pill != null && handler != null) handler(this, new FlowNodeEventArgs(pill.Key, true, string.Empty));
                return;
            }
            if (handler != null) handler(this, new FlowNodeEventArgs(node.Key, node.Enabled, node.Tip));
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) _toolTip.Dispose();
            base.Dispose(disposing);
        }
    }
}
