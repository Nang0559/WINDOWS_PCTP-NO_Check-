using System;
using System.Collections.Generic;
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
    ///   * kiểm tra số cột x bề rộng cột không vượt vùng in, chiều cao một hàng không vượt vùng in; vượt thì ném lỗi rõ ràng thay vì in lệch.
    /// </summary>
    public static class LabelLayoutGuard
    {
        public static void Enforce(XtraReport report)
        {
            if (report == null) throw new ArgumentNullException(nameof(report));
            foreach (DetailBand band in Detail(report))
            {
                if (band.MultiColumn == null || band.MultiColumn.Mode == MultiColumnMode.None) continue;
                band.KeepTogether = true;
                foreach (XRControl control in band.Controls)
                    Lock(control);
                Verify(report, band);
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

        private static void Lock(XRControl control)
        {
            var label = control as XRLabel;
            if (label != null)
            {
                label.CanGrow = false;
                label.CanShrink = false;
                label.WordWrap = true;
                SetTextFitShrinkOnly(label);
            }
            foreach (XRControl child in control.Controls) Lock(child);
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

        private static void Verify(XtraReport report, DetailBand band)
        {
            var mc = band.MultiColumn;
            float pageWidth = report.PageWidth - report.Margins.Left - report.Margins.Right;
            float pageHeight = report.PageHeight - report.Margins.Top - report.Margins.Bottom;
            if (mc.Mode == MultiColumnMode.UseColumnCount && mc.ColumnCount > 0)
            {
                float used = mc.ColumnCount * mc.ColumnWidth + (mc.ColumnCount - 1) * mc.ColumnSpacing;
                if (used > pageWidth + 0.5F)
                    throw new InvalidOperationException("Layout tem sai: " + mc.ColumnCount + " cột x " + mc.ColumnWidth + " = " + used +
                        " rộng hơn vùng in " + pageWidth + " (đơn vị báo cáo). Tem sẽ bị cắt mép phải; sửa bề rộng cột trong Thiết kế layout tem.");
            }
            if (band.HeightF > pageHeight + 0.5F)
                throw new InvalidOperationException("Layout tem sai: một hàng tem cao " + band.HeightF + " hơn vùng in " + pageHeight +
                    " (đơn vị báo cáo); tem không thể in nguyên vẹn trên một trang.");
        }
    }
}
