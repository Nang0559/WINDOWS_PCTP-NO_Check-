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
            var detail = new DetailBand { HeightF = 370F };
            Bands.Add(new TopMarginBand { HeightF = 10F });
            Bands.Add(detail);
            Bands.Add(new BottomMarginBand { HeightF = 10F });
            PaperKind = DXPaperKind.A5;
            Landscape = false;
            Margins = new DXMargins(20F, 20F, 10F, 10F);

            AddBound(detail, "[" + FvnLabelPrintTable.ColTitle + "]", 20F, 10F, 500F, 35F, 16F, true);
            AddBound(detail, "'PartNo : ' + [" + FvnLabelPrintTable.ColPartNo + "]", 20F, 55F, 300F, 30F, 13F, true);
            AddBound(detail, "'Site : ' + [" + FvnLabelPrintTable.ColSite + "]", 20F, 90F, 300F, 30F, 13F, false);

            XRLabel total = AddBound(detail, "'TOTAL : ' + [" + FvnLabelPrintTable.ColTotalText + "]", 20F, 125F, 300F, 30F, 13F, true);
            total.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Visible", "[" + FvnLabelPrintTable.ColShowTotal + "]"));

            var qr = new XRBarCode
            {
                LocationFloat = new DevExpress.Utils.PointFloat(330F, 50F),
                SizeF = new SizeF(170F, 130F),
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

            AddBound(detail, "'LabelId: ' + [" + FvnLabelPrintTable.ColLabelId + "]", 20F, 185F, 500F, 25F, 10F, false);

            var lotCaption = new XRLabel
            {
                Text = "LOT :",
                LocationFloat = new DevExpress.Utils.PointFloat(20F, 215F),
                SizeF = new SizeF(50F, 28F),
                Font = new DXFont("Arial", 12F, DXFontStyle.Bold)
            };
            detail.Controls.Add(lotCaption);

            XRLabel lots = AddBound(detail, "[" + FvnLabelPrintTable.ColLotLinesText + "]", 70F, 215F, 450F, 80F, 12F, true);
            lots.CanGrow = true;
            AddBound(detail, "[" + FvnLabelPrintTable.ColMetaText + "]", 20F, 300F, 500F, 70F, 10F, false);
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
