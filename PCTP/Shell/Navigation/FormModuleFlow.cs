using DevExpress.XtraEditors;
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

namespace PCTP.Shell.Navigation
{
    /// <summary>
    /// Sơ đồ chức năng của một module: các bước nối tiếp nhau theo dòng chảy nghiệp vụ, bấm vào bước để mở màn hình.
    /// Form chỉ vẽ và điều hướng; quyền VIEW do Shell quyết định qua <c>isAvailable</c> (bước không có quyền bị làm mờ).
    /// </summary>
    public sealed class FormModuleFlow : XtraForm
    {
        private readonly ModuleFlowCanvas _canvas;
        private readonly string _moduleKey;

        public FormModuleFlow(ModuleFlowDefinition definition, Func<string, bool> isAvailable, Action<string> open)
        {
            if (definition == null) throw new ArgumentNullException("definition");
            _moduleKey = definition.Key;
            Text = "Sơ đồ chức năng - " + definition.Title;
            StartPosition = FormStartPosition.CenterScreen;
            Size = new Size(1180, 640);
            MinimumSize = new Size(760, 420);

            var scroll = new XtraScrollableControl { Dock = DockStyle.Fill };
            _canvas = new ModuleFlowCanvas(definition, isAvailable ?? (n => true), open ?? (n => { }));
            scroll.Controls.Add(_canvas);
            Controls.Add(scroll);
            Resize += (s, e) => _canvas.RecalculateLayout();
        }

        public string HelpKey
        {
            get
            {
                switch (_moduleKey)
                {
                    case ModuleFlowCatalog.LinhKien: return "MES.Components";
                    case ModuleFlowCatalog.SanXuat: return "MES.ProductionFlow";
                    case ModuleFlowCatalog.ThanhPham: return "MES.FinishedGoods";
                    case ModuleFlowCatalog.GiaoHang: return "GiaoHang.HVN";
                    case ModuleFlowCatalog.KiemKe: return "WMS.Stocktake";
                    case ModuleFlowCatalog.Master: return "MES.MasterData";
                    case ModuleFlowCatalog.HeThong: return "System.Configuration";
                    default: return "Help.NotMapped";
                }
            }
        }
    }

    /// <summary>Vùng vẽ sơ đồ (GDI+): khối nguồn dữ liệu, mũi tên xuống, rồi từng dòng chảy gồm các ô bước nối bằng mũi tên.</summary>
    internal sealed class ModuleFlowCanvas : Control
    {
        private const int Margin0 = 28;
        private const int BoxWidth = 176;
        private const int BoxHeight = 78;
        private const int Gap = 38;
        private const int LaneTitleHeight = 34;
        private const int LaneSpacing = 26;
        private const int HeaderHeight = 118;

        private readonly ModuleFlowDefinition _definition;
        private readonly Func<string, bool> _isAvailable;
        private readonly Action<string> _open;
        private readonly List<Placed> _placed = new List<Placed>();
        private readonly List<LaneBand> _bands = new List<LaneBand>();
        private readonly ToolTip _tip = new ToolTip();
        private Placed _hover;
        private int _contentHeight;

        private sealed class Placed
        {
            public FlowStage Stage;
            public Rectangle Bounds;
            public int Number;
            public bool Available;
            public bool ChainedToPrevious;   // vẽ mũi tên từ ô liền trước (cùng hàng)
        }

        private sealed class LaneBand
        {
            public string Title;
            public Rectangle TitleBounds;
        }

        public ModuleFlowCanvas(ModuleFlowDefinition definition, Func<string, bool> isAvailable, Action<string> open)
        {
            _definition = definition;
            _isAvailable = isAvailable;
            _open = open;
            SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
            Location = Point.Empty;
            BackColor = Color.FromArgb(244, 247, 246);
            RecalculateLayout();
        }

        public void RecalculateLayout()
        {
            Control host = Parent;
            int width = host != null ? Math.Max(host.ClientSize.Width, 720) : 1100;
            Width = width;

            _placed.Clear();
            _bands.Clear();
            int y = HeaderHeight + 30;
            int number = 1;
            int perRow = Math.Max(1, (width - 2 * Margin0 + Gap) / (BoxWidth + Gap));

            foreach (FlowLane lane in _definition.Lanes)
            {
                _bands.Add(new LaneBand { Title = lane.Title, TitleBounds = new Rectangle(Margin0, y, width - 2 * Margin0, LaneTitleHeight) });
                y += LaneTitleHeight + 6;
                int col = 0;
                foreach (FlowStage stage in lane.Stages)
                {
                    if (col == perRow) { col = 0; y += BoxHeight + 22; }
                    var rect = new Rectangle(Margin0 + col * (BoxWidth + Gap), y, BoxWidth, BoxHeight);
                    _placed.Add(new Placed
                    {
                        Stage = stage,
                        Bounds = rect,
                        Number = number++,
                        Available = SafeAvailable(stage.ItemName),
                        ChainedToPrevious = col > 0
                    });
                    col++;
                }
                y += BoxHeight + LaneSpacing;
            }

            _contentHeight = y + Margin0;
            Height = _contentHeight;
            Invalidate();
        }

        private bool SafeAvailable(string itemName)
        {
            try { return _isAvailable(itemName); }
            catch { return false; }
        }

        protected override void OnParentChanged(EventArgs e)
        {
            base.OnParentChanged(e);
            RecalculateLayout();
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            Placed hit = _placed.Find(p => p.Bounds.Contains(e.Location));
            if (!ReferenceEquals(hit, _hover))
            {
                _hover = hit;
                Cursor = hit != null && hit.Available ? Cursors.Hand : Cursors.Default;
                _tip.SetToolTip(this, hit == null ? string.Empty
                    : hit.Available ? (hit.Stage.Hint ?? hit.Stage.Caption) : "Bạn không có quyền mở chức năng này.");
                Invalidate();
            }
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            base.OnMouseLeave(e);
            if (_hover != null) { _hover = null; Cursor = Cursors.Default; Invalidate(); }
        }

        protected override void OnMouseClick(MouseEventArgs e)
        {
            base.OnMouseClick(e);
            if (e.Button != MouseButtons.Left) return;
            Placed hit = _placed.Find(p => p.Bounds.Contains(e.Location));
            if (hit != null && hit.Available) _open(hit.Stage.ItemName);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            base.OnPaint(e);
            Graphics g = e.Graphics;
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.ClearTypeGridFit;

            DrawHeader(g);
            using (var titleFont = new Font("Segoe UI Semibold", 11f))
            using (var textBrush = new SolidBrush(Color.FromArgb(15, 98, 82)))
            using (var linePen = new Pen(Color.FromArgb(190, 215, 208), 1.5f))
                foreach (LaneBand band in _bands)
                {
                    g.DrawString(band.Title.ToUpperInvariant(), titleFont, textBrush, band.TitleBounds.X, band.TitleBounds.Y + 4);
                    g.DrawLine(linePen, band.TitleBounds.X, band.TitleBounds.Bottom - 6, band.TitleBounds.Right, band.TitleBounds.Bottom - 6);
                }

            Placed previous = null;
            foreach (Placed p in _placed)
            {
                if (p.ChainedToPrevious && previous != null) DrawArrow(g, previous.Bounds, p.Bounds);
                DrawStage(g, p, ReferenceEquals(p, _hover));
                previous = p;
            }
        }

        private void DrawHeader(Graphics g)
        {
            var header = new Rectangle(Margin0, 18, Width - 2 * Margin0, HeaderHeight - 10);
            using (var brush = new LinearGradientBrush(header, Color.FromArgb(7, 94, 84), Color.FromArgb(18, 140, 113), LinearGradientMode.Horizontal))
            using (GraphicsPath path = RoundedRect(header, 14))
                g.FillPath(brush, path);

            using (var titleFont = new Font("Segoe UI Semibold", 18f))
            using (var subFont = new Font("Segoe UI", 10f))
            using (var srcFont = new Font("Segoe UI Semibold", 9f))
            using (var white = new SolidBrush(Color.White))
            using (var soft = new SolidBrush(Color.FromArgb(215, 240, 233)))
            {
                g.DrawString(_definition.Title, titleFont, white, header.X + 22, header.Y + 12);
                var subRect = new RectangleF(header.X + 22, header.Y + 50, header.Width - 44, 34);
                g.DrawString(_definition.Subtitle ?? string.Empty, subFont, soft, subRect);
                if (!string.IsNullOrWhiteSpace(_definition.Source))
                    g.DrawString("NGUỒN DỮ LIỆU:  " + _definition.Source, srcFont, white, header.X + 22, header.Bottom - 26);
            }
        }

        private void DrawStage(Graphics g, Placed p, bool hover)
        {
            Rectangle r = p.Bounds;
            Color fill = !p.Available ? Color.FromArgb(235, 238, 237) : hover ? Color.FromArgb(226, 246, 240) : Color.White;
            Color border = !p.Available ? Color.FromArgb(205, 210, 208) : hover ? Color.FromArgb(18, 140, 113) : Color.FromArgb(190, 215, 208);
            Color caption = !p.Available ? Color.FromArgb(150, 156, 154) : Color.FromArgb(24, 52, 46);
            Color hint = !p.Available ? Color.FromArgb(165, 170, 168) : Color.FromArgb(96, 120, 114);

            using (GraphicsPath path = RoundedRect(r, 12))
            using (var fillBrush = new SolidBrush(fill))
            using (var borderPen = new Pen(border, hover ? 2.2f : 1.4f))
            {
                g.FillPath(fillBrush, path);
                g.DrawPath(borderPen, path);
            }

            var badge = new Rectangle(r.X + 10, r.Y + 10, 24, 24);
            using (var badgeBrush = new SolidBrush(p.Available ? Color.FromArgb(18, 140, 113) : Color.FromArgb(180, 186, 184)))
            using (var badgeFont = new Font("Segoe UI Semibold", 9f))
            using (var white = new SolidBrush(Color.White))
            using (var fmt = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center })
            {
                g.FillEllipse(badgeBrush, badge);
                g.DrawString(p.Number.ToString(), badgeFont, white, badge, fmt);
            }

            var textRect = new RectangleF(r.X + 42, r.Y + 8, r.Width - 50, 34);
            using (var capFont = new Font("Segoe UI Semibold", 10f))
            using (var capBrush = new SolidBrush(caption))
            using (var fmt = new StringFormat { LineAlignment = StringAlignment.Center, Trimming = StringTrimming.EllipsisCharacter })
                g.DrawString(p.Stage.Caption, capFont, capBrush, textRect, fmt);

            var hintRect = new RectangleF(r.X + 12, r.Y + 44, r.Width - 22, r.Height - 48);
            using (var hintFont = new Font("Segoe UI", 8.5f))
            using (var hintBrush = new SolidBrush(hint))
                g.DrawString(p.Available ? (p.Stage.Hint ?? string.Empty) : "Không có quyền", hintFont, hintBrush, hintRect);
        }

        private static void DrawArrow(Graphics g, Rectangle from, Rectangle to)
        {
            int y = from.Y + from.Height / 2;
            int x1 = from.Right + 6, x2 = to.X - 6;
            using (var pen = new Pen(Color.FromArgb(18, 140, 113), 2f) { EndCap = LineCap.ArrowAnchor })
                g.DrawLine(pen, x1, y, x2, y);
        }

        private static GraphicsPath RoundedRect(Rectangle r, int radius)
        {
            int d = radius * 2;
            var path = new GraphicsPath();
            path.AddArc(r.X, r.Y, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) _tip.Dispose();
            base.Dispose(disposing);
        }
    }
}
