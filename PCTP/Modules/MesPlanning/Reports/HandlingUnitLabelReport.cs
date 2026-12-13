using DevExpress.Drawing;
using DevExpress.XtraPrinting;
using DevExpress.XtraReports.UI;

namespace PCTP.Modules.MesPlanning.Reports
{
    /// <summary>Tem thùng HU của màn hình đóng gói LOT. Giữ nguyên QR hiện có của HU.</summary>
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
            var title = new XRLabel { Text = "FCC – TEM THÙNG MES", Font = new DXFont("Arial", 16F, DXFontStyle.Bold), LocationFloat = new PointFloat(20, 10), SizeF = new SizeF(500, 35) };
            detail.Controls.Add(title);
            AddFieldLabel(detail, "Mã hàng: ", "PartNo", 20, 55, 500, 35, 13, true);
            AddFieldLabel(detail, "Mã lô sản xuất: ", "ProductionLotCode", 20, 95, 500, 35, 13, true);
            AddFieldLabel(detail, "LotNo nội bộ: ", "InternalLotNo", 20, 135, 500, 35, 11, true);
            AddFieldLabel(detail, "Số lượng: ", "PackedQty", 20, 175, 500, 35, 13, true);
            AddFieldLabel(detail, "Container: ", "ContainerCode", 20, 215, 500, 30, 10, false);
            var qr = new XRBarCode
            {
                LocationFloat = new PointFloat(150, 260), SizeF = new SizeF(220, 150),
                AutoModule = true, ShowText = false,
                Symbology = new QRCodeGenerator { CompactionMode = QRCodeCompactionMode.Byte, ErrorCorrectionLevel = QRCodeErrorCorrectionLevel.M }
            };
            qr.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text", "[QrPayload]"));
            detail.Controls.Add(qr);
        }

        private static void AddFieldLabel(DetailBand band, string prefix, string column, float x, float y, float w, float h, float size, bool bold)
        {
            var label = new XRLabel { LocationFloat = new PointFloat(x, y), SizeF = new SizeF(w, h), Font = new DXFont("Arial", size, bold ? DXFontStyle.Bold : DXFontStyle.Regular), Multiline = true };
            label.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text", "'" + prefix.Replace("'", "''") + "' + [" + column + "]"));
            band.Controls.Add(label);
        }
    }
}
