using DevExpress.Drawing;
using DevExpress.Drawing.Printing;
using DevExpress.XtraPrinting;
using DevExpress.XtraReports.UI;

namespace PCTP.Modules.MesPlanning.Reports
{
    /// <summary>
    /// Tem thùng thành phẩm của phân chia sản lượng; LabelLayoutGuard chuẩn hóa thành 16 tem trên A4 ngang.
    /// DataSource: <see cref="ProductionOutputPrintData.PrepareCartons"/>.
    /// </summary>
    public sealed class ProductionOutputCartonLabelReport : XtraReport
    {
        public ProductionOutputCartonLabelReport()
        {
            var top = new TopMarginBand { HeightF = 19F, Dpi = 96F };
            var bottom = new BottomMarginBand { HeightF = 19F, Dpi = 96F };
            var detail = new DetailBand { HeightF = 740F, Dpi = 96F, KeepTogether = true };
            Bands.AddRange(new Band[] { top, detail, bottom });
            DefaultPrinterSettingsUsing.UsePaperKind = true;
            Margins = new DXMargins(19F, 19F, 19F, 19F);
            PageWidth = 559;
            PageHeight = 794;
            PaperKind = DXPaperKind.A5;
            ReportUnit = ReportUnit.Pixels;

            var f = ProductionLabelLayout.Arial;
            var c = TextAlignment.MiddleCenter; var l = TextAlignment.MiddleLeft;
            ProductionLabelLayout.Cell(detail, "lblTitle", 0, 0, 520, 36, "TEM THÙNG THÀNH PHẨM", null, f, 16, true, false, c);

            string[] caption = { "Mã hàng", "Tên hàng", "Số lượng", "Lot sản xuất", "Lot nội bộ", "Lệnh SX (WO)", "Mã thùng",
                "Khách hàng", "Sales Part / Mã khách", "Kho nhận" };
            string[] column = { "PartNo", "PartDescription", "QtyText", "LotText", "InternalLotNo", "OrderNo", "ContainerCode",
                "CustomerText", "SalesPartText", "DestinationText" };
            float y = 36;
            for (int i = 0; i < caption.Length; i++)
            {
                float size = i == 0 || i == 2 ? 18F : 10F;
                ProductionLabelLayout.Cell(detail, "lblCap" + i, 0, y, 140, 38, caption[i], null, f, 9, true, false, l);
                ProductionLabelLayout.Cell(detail, "lblVal" + i, 140, y, 380, 38, null, column[i], f, size, true, false, c);
                y += 38;
            }

            ProductionLabelLayout.Qr(detail, "qrCarton", 150, y + 8, 220, 220, "QrPayload");
            ProductionLabelLayout.Cell(detail, "lblSequence", 0, y + 236, 520, 40, null, "SequenceText", f, 10, true, false, c);
        }
    }
}
