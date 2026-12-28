using System;
using System.Collections.Generic;
using System.Drawing;
using System.Diagnostics;
using DevExpress.Drawing;
using DevExpress.Drawing.Printing;
using DevExpress.XtraReports.UI;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Giữ nguyên vẹn từng con tem khi in nhiều tem trên một tờ (DetailBand nhiều cột như tem thùng linh kiện 4 x 4).
    /// Lỗi "in tem không đều": nhãn chữ (XRLabel) mặc định CanGrow = true nên một PartName / LotNo dài làm cả hàng Detail cao hơn 179 px,
    /// các hàng sau bị đẩy xuống, tờ chỉ còn 3 hàng, và DetailBand.KeepTogether = false cho phép một hàng tem bị cắt đôi giữa hai trang.
    /// Lớp này chạy SAU khi nạp layout tùy chỉnh (.repx) nên layout đã chỉnh trong Report Designer cũng được bảo vệ:
    ///   * mọi DetailBand nhiều cột: KeepTogether = true (một hàng tem không bị cắt giữa hai trang);
    ///   * mọi XRLabel trong đó: CanGrow = false, CanShrink = false (chiều cao ô tem cố định), và chữ dài được thu nhỏ thay vì tràn (TextFitMode, nếu bản DevExpress có);
    ///   * kiểm tra vùng in và ghi cảnh báo nếu có sai số / layout vượt nhẹ; không chặn mở Preview.
    /// </summary>
    public static class LabelLayoutGuard
    {
        public static string LastWarning { get; private set; }

        public static void Enforce(XtraReport report, LabelLayoutKind kind)
        {
            if (report == null) throw new ArgumentNullException(nameof(report));
            LastWarning = null;
            int pageWidth, pageHeight;
            float margin;
            GetPageMetrics(report.ReportUnit, kind, out pageWidth, out pageHeight, out margin);

            report.DefaultPrinterSettingsUsing.UsePaperKind = true;
            report.PaperKind = kind == LabelLayoutKind.Carton16PerA4 ? DXPaperKind.A4 : DXPaperKind.A5;
            report.Landscape = kind == LabelLayoutKind.Carton16PerA4;
            report.PageWidth = pageWidth;
            report.PageHeight = pageHeight;
            report.Margins = new DXMargins(margin, margin, margin, margin);

            // MarginBand có HeightF=10 trong report gốc nhưng trang đã có Margins riêng.
            // Cộng cả hai sẽ ăn mất 20 đơn vị chiều cao: hàng tem thứ tư bị đẩy sang trang kế tiếp.
            foreach (Band pageBand in report.Bands)
            {
                if (pageBand is TopMarginBand || pageBand is BottomMarginBand)
                    pageBand.HeightF = 0F;
            }

            float printableWidth = pageWidth - margin * 2F;
            float printableHeight = pageHeight - margin * 2F;
            foreach (DetailBand band in Detail(report))
            {
                band.KeepTogether = true;
                if (kind == LabelLayoutKind.Carton16PerA4)
                {
                    float gutter = margin * 0.65F;
                    float columnWidth = (printableWidth - gutter * 3F) / 4F;
                    // Chừa 1 report unit dưới lưới để hấp thụ làm tròn DPI / kích thước ISO A4.
                    float rowHeight = Math.Max(0F, (printableHeight - 1F) / 4F);
                    float sourceWidth = band.MultiColumn != null && band.MultiColumn.Mode != MultiColumnMode.None
                        ? band.MultiColumn.ColumnWidth : MaxRight(band);
                    float sourceHeight = band.HeightF;
                    if (sourceWidth <= 0F) sourceWidth = printableWidth;
                    if (sourceHeight <= 0F) sourceHeight = rowHeight;
                    float scale = Math.Min(columnWidth / sourceWidth, rowHeight / sourceHeight);
                    float offsetX = (columnWidth - sourceWidth * scale) / 2F;
                    float offsetY = (rowHeight - sourceHeight * scale) / 2F;
                    foreach (XRControl control in band.Controls) Scale(control, scale, scale, offsetX, offsetY);
                    band.HeightF = rowHeight;
                    band.MultiColumn.Mode = MultiColumnMode.UseColumnCount;
                    band.MultiColumn.Layout = DevExpress.XtraPrinting.ColumnLayout.AcrossThenDown;
                    band.MultiColumn.ColumnCount = 4;
                    band.MultiColumn.ColumnSpacing = gutter;
                    band.MultiColumn.ColumnWidth = columnWidth;
                    band.PrintOnEmptyDataSource = true;
                }
                else
                {
                    float sourceWidth = MaxRight(band);
                    float sourceHeight = Math.Max(band.HeightF, MaxBottom(band));
                    if (sourceWidth <= 0F) sourceWidth = printableWidth;
                    if (sourceHeight <= 0F) sourceHeight = printableHeight;
                    float scale = Math.Min(printableWidth / sourceWidth, printableHeight / sourceHeight);
                    float offsetX = (printableWidth - sourceWidth * scale) / 2F;
                    float offsetY = (printableHeight - sourceHeight * scale) / 2F;
                    foreach (XRControl control in band.Controls) Scale(control, scale, scale, offsetX, offsetY);
                    band.HeightF = printableHeight;
                    if (band.MultiColumn != null) band.MultiColumn.Mode = MultiColumnMode.None;
                }
            }

            foreach (Band band in report.Bands)
                foreach (XRControl control in band.Controls) LockText(control);
            Verify(report, kind);
        }

        private static void GetPageMetrics(ReportUnit unit, LabelLayoutKind kind, out int width, out int height, out float margin)
        {
            bool carton = kind == LabelLayoutKind.Carton16PerA4;
            if (unit == ReportUnit.Pixels)
            {
                width = carton ? 1123 : 559;
                height = 794;
                margin = 18F;
            }
            else
            {
                width = carton ? 1169 : 583;
                height = 827;
                margin = 15F;
            }
        }

        private static IEnumerable<DetailBand> Detail(XtraReport report)
        {
            foreach (Band b in report.Bands)
            {
                var d = b as DetailBand;
                if (d != null) yield return d;
            }
        }

        private static void LockText(XRControl control)
        {
            var label = control as XRLabel;
            if (label != null)
            {
                label.CanGrow = false;
                label.CanShrink = false;
                label.WordWrap = true;
                SetTextFitShrinkOnly(label);
            }
            foreach (XRControl child in control.Controls) LockText(child);
        }

        private static void Scale(XRControl control, float sx, float sy, float offsetX = 0F, float offsetY = 0F)
        {
            control.LocationFloat = new DevExpress.Utils.PointFloat(control.LocationF.X * sx + offsetX, control.LocationF.Y * sy + offsetY);
            control.SizeF = new SizeF(control.SizeF.Width * sx, control.SizeF.Height * sy);
            foreach (XRControl child in control.Controls) Scale(child, sx, sy);
        }

        private static float MaxRight(DetailBand band)
        {
            float right = 0F;
            foreach (XRControl control in band.Controls) right = Math.Max(right, control.LocationF.X + control.SizeF.Width);
            return right;
        }

        private static float MaxBottom(DetailBand band)
        {
            float bottom = 0F;
            foreach (XRControl control in band.Controls) bottom = Math.Max(bottom, control.LocationF.Y + control.SizeF.Height);
            return bottom;
        }

        /// <summary>XRLabel.TextFitMode có từ DevExpress 21.2; gán qua reflection để không phụ thuộc phiên bản thư viện.</summary>
        private static void SetTextFitShrinkOnly(XRLabel label)
        {
            try
            {
                var prop = label.GetType().GetProperty("TextFitMode");
                if (prop == null || !prop.PropertyType.IsEnum) return;
                prop.SetValue(label, Enum.Parse(prop.PropertyType, "ShrinkOnly"), null);
            }
            catch (Exception) { /* thuộc tính tùy chọn: không có thì chữ dài bị cắt trong ô, vẫn không làm lệch hàng */ }
        }

        private static void Verify(XtraReport report, LabelLayoutKind kind)
        {
            foreach (DetailBand band in Detail(report))
            {
                float pageWidth = report.PageWidth - report.Margins.Left - report.Margins.Right;
                float pageHeight = report.PageHeight - report.Margins.Top - report.Margins.Bottom;
                if (kind == LabelLayoutKind.Carton16PerA4 && band.MultiColumn != null && band.MultiColumn.Mode == MultiColumnMode.UseColumnCount)
                {
                    float used = band.MultiColumn.ColumnCount * band.MultiColumn.ColumnWidth + (band.MultiColumn.ColumnCount - 1) * band.MultiColumn.ColumnSpacing;
                    if (band.MultiColumn.ColumnCount != 4 || used > pageWidth + 1F)
                        Warn("Lưới tem thùng có thể vượt vùng in A4 khoảng " + Math.Max(0F, used - pageWidth).ToString("0.##") + " đơn vị report.");
                }
                float usedHeight = band.HeightF * (kind == LabelLayoutKind.Carton16PerA4 ? 4F : 1F);
                if (usedHeight > pageHeight + 1F)
                    Warn("Layout tem vượt vùng in chuẩn khoảng " + (usedHeight - pageHeight).ToString("0.##") + " đơn vị report; Preview vẫn được mở để kiểm tra.");
            }
        }

        private static void Warn(string message)
        {
            LastWarning = string.IsNullOrWhiteSpace(LastWarning) ? message : LastWarning + " " + message;
            Trace.TraceWarning("LabelLayoutGuard: " + message);
        }
    }
}
