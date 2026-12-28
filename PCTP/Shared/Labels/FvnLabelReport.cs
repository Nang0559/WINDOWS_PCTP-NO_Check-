using System;
using System.Data;
using System.Drawing;
using DevExpress.Drawing;
using DevExpress.Drawing.Printing;
using DevExpress.XtraPrinting;
using DevExpress.XtraPrinting.BarCode;
using DevExpress.XtraReports.UI;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Tem CARTON/PALLET theo UNIFIED_LABEL_STANDARD.md §5.1/§5.2: tiêu đề, PartNo, Site, TOTAL (chỉ khi nhiều LOT cùng Uom),
    /// LabelId, QR FVN và danh sách từng LOT/Qty. Report KHÔNG tự ghép dữ liệu: chỉ gắn cột của <see cref="FvnLabelPrintTable"/>.
    /// Danh sách LOT nằm dưới cùng và tự giãn (CanGrow) để HU nhiều LOT không đè lên các trường khác.
    /// </summary>
    public class FvnLabelReport : XtraReport
    {
        public FvnLabelReport()
        {
            // Kích thước thiết kế gốc của một tem; LabelLayoutGuard sẽ đặt tem vào ô 4 x 4 trên A4.
            const float labelWidth = 520F;
            const float labelHeight = 370F;

            var detail = new DetailBand { HeightF = labelHeight, KeepTogether = true };
            var top = new TopMarginBand { HeightF = 0F };
            var bottom = new BottomMarginBand { HeightF = 0F };
            Bands.Add(top);
            Bands.Add(detail);
            Bands.Add(bottom);
            PaperKind = DXPaperKind.A5;
            Landscape = false;
            Margins = new DXMargins(20F, 20F, 10F, 10F);

            // Khung ngoài và các đường phân vùng theo mẫu tem carton cũ.
            var frame = new XRPanel
            {
                LocationFloat = new DevExpress.Utils.PointFloat(0F, 0F),
                SizeF = new SizeF(labelWidth, labelHeight),
                BackColor = Color.Transparent,
                Borders = BorderSide.All,
                BorderColor = Color.Black,
                BorderWidth = 1F
            };
            detail.Controls.Add(frame);

            AddRule(detail, 0F, 48F, labelWidth, 48F);
            AddRule(detail, 0F, 180F, labelWidth, 180F);
            AddRule(detail, 0F, 215F, labelWidth, 215F);
            AddRule(detail, 0F, 295F, labelWidth, 295F);
            AddRule(detail, 340F, 48F, 340F, 180F);
            AddRule(detail, 60F, 215F, 60F, 295F);

            AddBound(detail, "[" + FvnLabelPrintTable.ColTitle + "]", 14F, 7F, 490F, 34F, 16F, true);
            AddBound(detail, "'PartNo : ' + [" + FvnLabelPrintTable.ColPartNo + "]", 16F, 55F, 305F, 28F, 13F, true);
            AddBound(detail, "'Site : ' + [" + FvnLabelPrintTable.ColSite + "]", 16F, 86F, 305F, 26F, 12F, false);

            XRLabel total = AddBound(detail, "'TOTAL : ' + [" + FvnLabelPrintTable.ColTotalText + "]", 16F, 120F, 305F, 34F, 14F, true);
            total.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Visible", "[" + FvnLabelPrintTable.ColShowTotal + "]"));

            var qr = new XRBarCode
            {
                LocationFloat = new DevExpress.Utils.PointFloat(356F, 55F),
                SizeF = new SizeF(145F, 116F),
                AutoModule = true,
                ShowText = false,
                Symbology = new QRCodeGenerator
                {
                    CompactionMode = QRCodeCompactionMode.Byte,
                    ErrorCorrectionLevel = QRCodeErrorCorrectionLevel.M
                }
            };
            qr.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text", "[" + FvnLabelPrintTable.ColQrPayload + "]"));
            detail.Controls.Add(qr);

            AddBound(detail, "'LabelId: ' + [" + FvnLabelPrintTable.ColLabelId + "]", 16F, 185F, 488F, 25F, 10F, false);

            var lotCaption = new XRLabel
            {
                Text = "LOT :",
                LocationFloat = new DevExpress.Utils.PointFloat(12F, 222F),
                SizeF = new SizeF(43F, 26F),
                Font = new DXFont("Arial", 11F, DXFontStyle.Bold),
                TextAlignment = TextAlignment.MiddleLeft
            };
            detail.Controls.Add(lotCaption);

            XRLabel lots = AddBound(detail, "[" + FvnLabelPrintTable.ColLotLinesText + "]", 68F, 219F, 436F, 72F, 12F, true);
            lots.CanGrow = false;
            lots.Multiline = true;

            AddBound(detail, "[" + FvnLabelPrintTable.ColMetaText + "]", 14F, 300F, 490F, 65F, 9F, false);
        }

        private static void AddRule(DetailBand band, float x1, float y1, float x2, float y2)
        {
            var line = new XRLine
            {
                LocationFloat = new DevExpress.Utils.PointFloat(x1, y1),
                SizeF = new SizeF(Math.Max(1F, x2 - x1), Math.Max(1F, y2 - y1)),
                LineDirection = x1 == x2 ? LineDirection.Vertical : LineDirection.Horizontal,
                LineWidth = 1,
                ForeColor = Color.Black
            };
            band.Controls.Add(line);
        }

        /// <summary>Gắn bảng từ <see cref="FvnLabelPrintTable"/> làm nguồn dữ liệu và trả report sẵn sàng in/xem trước.</summary>
        public static FvnLabelReport Create(DataTable table)
        {
            var report = new FvnLabelReport();
            report.DataSource = table;
            return report;
        }

        private static XRLabel AddBound(DetailBand band, string expression, float x, float y, float w, float h, float size, bool bold)
        {
            var label = new XRLabel
            {
                LocationFloat = new DevExpress.Utils.PointFloat(x, y),
                SizeF = new SizeF(w, h),
                Font = new DXFont("Arial", size, bold ? DXFontStyle.Bold : DXFontStyle.Regular),
                Multiline = true
            };
            label.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text", expression));
            band.Controls.Add(label);
            return label;
        }
    }
}
