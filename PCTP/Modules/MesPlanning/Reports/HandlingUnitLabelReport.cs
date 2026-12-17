using System.Drawing;
using DevExpress.Drawing;
using DevExpress.Drawing.Printing;
using DevExpress.XtraPrinting;
using DevExpress.XtraPrinting.BarCode;
using DevExpress.XtraReports.UI;

namespace PCTP.Modules.MesPlanning.Reports
{
    /// <summary>Tem thùng HU của màn hình đóng gói LOT. Giữ nguyên QR hiện có của HU; tem ghép hiện tiêu đề "TEM GHÉP", mã lô ghép và danh sách LOT (dữ liệu qua <c>MergedTemLabel.Prepare</c>).</summary>
    public sealed class HandlingUnitLabelReport : XtraReport
    {
        public HandlingUnitLabelReport()
        {
            var detail = new DetailBand { HeightF = 430F };
            Bands.Add(new TopMarginBand { HeightF = 10F });
            Bands.Add(detail);
            Bands.Add(new BottomMarginBand { HeightF = 10F });
            PaperKind = DXPaperKind.A5;
            Landscape = false;
            Margins = new DXMargins(20F, 20F, 10F, 10F);

            var title = new XRLabel
            {
                Font = new DXFont("Arial", 16F, DXFontStyle.Bold),
                LocationFloat = new DevExpress.Utils.PointFloat(20F, 10F),
                SizeF = new SizeF(500F, 35F)
            };
            title.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text", "Iif(IsNullOrEmpty([LabelTitle]), 'FCC – TEM THÙNG MES', [LabelTitle])"));
            detail.Controls.Add(title);

            AddFieldLabel(detail, "Mã hàng: ", "PartNo", 20F, 55F, 500F, 35F, 13F, true);
            AddFieldLabel(detail, "Mã lô sản xuất: ", "ProductionLotCode", 20F, 95F, 500F, 35F, 13F, true);
            AddFieldLabel(detail, "LotNo nội bộ: ", "InternalLotNo", 20F, 135F, 500F, 35F, 11F, true);
            AddFieldLabel(detail, "Số lượng: ", "PackedQty", 20F, 175F, 500F, 35F, 13F, true);
            AddFieldLabel(detail, "Container: ", "ContainerCode", 20F, 215F, 500F, 30F, 10F, false);

            // Chỉ hiện với tem ghép: mã lô ghép + "LOT1: 300 | LOT2: 200". Tem thường: hai ô này ẩn.
            AddFieldLabel(detail, "Mã lô ghép: ", "MergedLotCode", 20F, 245F, 500F, 28F, 12F, true)
                .ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Visible", "Not IsNullOrEmpty([MergedLotCode])"));
            AddFieldLabel(detail, "LOT: ", "LotListText", 20F, 275F, 500F, 40F, 11F, true)
                .ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Visible", "Not IsNullOrEmpty([LotListText])"));

            var qr = new XRBarCode
            {
                LocationFloat = new DevExpress.Utils.PointFloat(150F, 320F),
                SizeF = new SizeF(220F, 105F),
                AutoModule = true,
                ShowText = false,
                Symbology = new QRCodeGenerator
                {
                    CompactionMode = QRCodeCompactionMode.Byte,
                    ErrorCorrectionLevel = QRCodeErrorCorrectionLevel.M
                }
            };
            qr.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text", "[QrPayload]"));
            detail.Controls.Add(qr);
        }

        private static XRLabel AddFieldLabel(DetailBand band, string prefix, string column,
            float x, float y, float w, float h, float size, bool bold)
        {
            var label = new XRLabel
            {
                LocationFloat = new DevExpress.Utils.PointFloat(x, y),
                SizeF = new SizeF(w, h),
                Font = new DXFont("Arial", size, bold ? DXFontStyle.Bold : DXFontStyle.Regular),
                Multiline = true
            };
            label.ExpressionBindings.Add(new ExpressionBinding(
                "BeforePrint", "Text", "'" + prefix.Replace("'", "''") + "' + [" + column + "]"));
            band.Controls.Add(label);
            return label;
        }
    }
}
