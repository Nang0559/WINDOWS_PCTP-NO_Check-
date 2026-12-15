using System;
using System.Data;
using System.Drawing;
using System.Drawing.Printing;
using DevExpress.XtraPrinting;
using DevExpress.XtraPrinting.BarCode;
using DevExpress.XtraReports.UI;

namespace PCTP.Modules.KhoLinhKien.Reports
{
    /// <summary>Hàm dựng control dùng chung cho 2 phiếu (dựng bằng code, không cần Designer/resx).</summary>
    internal static class SlipReportKit
    {
        public static readonly Color HeaderFill = Color.FromArgb(246, 194, 107);

        public static XRBarCode Qr(string text, float x, float y, float size)
        {
            var qr = new XRBarCode
            {
                Symbology = new QRCodeGenerator(),
                AutoModule = true,
                ShowText = false,
                Text = text ?? string.Empty,
                LocationF = new PointF(x, y),
                SizeF = new SizeF(size, size),
                Alignment = TextAlignment.MiddleCenter,
                Borders = BorderSide.None
            };
            return qr;
        }

        public static XRLabel Label(string text, float x, float y, float w, float h, float font = 9f,
            bool bold = false, TextAlignment align = TextAlignment.MiddleLeft)
        {
            return new XRLabel
            {
                Text = text ?? string.Empty,
                LocationF = new PointF(x, y),
                SizeF = new SizeF(w, h),
                Font = new Font("Times New Roman", font, bold ? FontStyle.Bold : FontStyle.Regular),
                TextAlignment = align,
                Borders = BorderSide.None,
                Padding = new PaddingInfo(2, 2, 0, 0, 100f)
            };
        }

        public static XRTableCell Cell(string text, float width, bool bold = false, TextAlignment align = TextAlignment.MiddleLeft,
            string binding = null, bool fill = false, float font = 9f)
        {
            var c = new XRTableCell
            {
                Text = text ?? string.Empty,
                WidthF = width,
                Font = new Font("Times New Roman", font, bold ? FontStyle.Bold : FontStyle.Regular),
                TextAlignment = align,
                Borders = BorderSide.All,
                Padding = new PaddingInfo(3, 3, 1, 1, 100f),
                CanGrow = false,
                WordWrap = true
            };
            if (fill) c.BackColor = HeaderFill;
            if (!string.IsNullOrEmpty(binding))
                c.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text", "[" + binding + "]"));
            return c;
        }

        public static XRTable Table(float x, float y, float rowHeight, params XRTableCell[] cells)
        {
            var table = new XRTable { LocationF = new PointF(x, y), Borders = BorderSide.None };
            table.BeginInit();
            var row = new XRTableRow { HeightF = rowHeight };
            foreach (var c in cells) row.Cells.Add(c);
            table.Rows.Add(row);
            float w = 0;
            foreach (var c in cells) w += c.WidthF;
            table.SizeF = new SizeF(w, rowHeight);
            table.EndInit();
            return table;
        }
    }

    /// <summary>
    /// DANH SÁCH PHIẾU YÊU CẦU LINH KIỆN — mỗi ngày bộ phận sản xuất in 1 phiếu theo chuyền gửi kho Linh kiện (A4 ngang).
    /// Mỗi dòng 1 phiếu yêu cầu, mã QR = số phiếu yêu cầu (RequestNo).
    /// DataSource: bảng từ ComponentSlipData.PrepareRequestList (toàn bộ cột là chuỗi đã định dạng).
    /// </summary>
    public sealed class ComponentRequestDailyListReport : XtraReport
    {
        // Tổng 1129 = A4 ngang (1169) - lề 20 x 2
        private static readonly float[] W = { 34, 60, 60, 65, 110, 150, 150, 80, 60, 65, 80, 60, 65, 90 };

        public ComponentRequestDailyListReport(DataTable data, string headerText, string printedBy)
        {
            PaperKind = DevExpress.Drawing.Printing.DXPaperKind.A4;
            Landscape = true;
            Margins = new Margins(20, 20, 20, 25);
            DisplayName = "Danh sách phiếu yêu cầu linh kiện";
            DataSource = data;

            // Nhóm theo chuyền: mỗi chuyền 1 trang riêng. Tiêu đề phiếu nằm TRONG band nhóm (lặp ở mỗi trang của chuyền).
            // Không dùng ReportHeaderBand: PageBreak.BeforeBand của nhóm đầu tiên sẽ đẩy nhóm sang trang 2,
            // để lại trang 1 chỉ có tiêu đề.
            const float TitleBlock = 62;
            var group = new GroupHeaderBand { HeightF = TitleBlock + 62, RepeatEveryPage = true, PageBreak = PageBreak.BeforeBand };
            group.GroupFields.Add(new GroupField("ProductionLineCode"));
            group.Controls.Add(SlipReportKit.Label("DANH SÁCH PHIẾU YÊU CẦU LINH KIỆN", 0, 0, 1129, 34, 20, true, TextAlignment.MiddleCenter));
            group.Controls.Add(SlipReportKit.Label(headerText, 0, 36, 1129, 22, 10, false, TextAlignment.MiddleCenter));
            var groupLabel = SlipReportKit.Label("", 0, TitleBlock, 1129, 24, 11, true);
            groupLabel.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text",
                "'Chuyền: ' + [ProductionLineCode] + '     Bộ phận: ' + [DepartmentCode]"));
            group.Controls.Add(groupLabel);
            string[] heads = { "STT", "Bộ phận", "Chuyền", "Model", "Số phiếu YC", "Mã sản phẩm", "Tên sản phẩm",
                               "Ngày yêu cầu", "Số lượng", "PD xác nhận", "Ngày nhận", "Số lượng", "PC xác nhận", "QR" };
            var headCells = new XRTableCell[heads.Length];
            for (int i = 0; i < heads.Length; i++)
                headCells[i] = SlipReportKit.Cell(heads[i], W[i], true, TextAlignment.MiddleCenter, null, true, 9.5f);
            group.Controls.Add(SlipReportKit.Table(0, TitleBlock + 26, 34, headCells));
            Bands.Add(group);

            var detail = new DetailBand { HeightF = 70 };
            string[] cols = { "Seq", "DepartmentCode", "ProductionLineCode", "ModelCode", "RequestNo", "ProductPartNo",
                              "ProductDescription", "NeededDate", "PlannedQtyText", null, "ReceivedDate", null, null, null };
            TextAlignment[] al = { TextAlignment.MiddleCenter, TextAlignment.MiddleCenter, TextAlignment.MiddleCenter,
                TextAlignment.MiddleCenter, TextAlignment.MiddleLeft, TextAlignment.MiddleLeft, TextAlignment.MiddleLeft,
                TextAlignment.MiddleCenter, TextAlignment.MiddleRight, TextAlignment.MiddleCenter, TextAlignment.MiddleCenter,
                TextAlignment.MiddleRight, TextAlignment.MiddleCenter, TextAlignment.MiddleCenter };
            var cells = new XRTableCell[cols.Length];
            for (int i = 0; i < cols.Length; i++)
                cells[i] = SlipReportKit.Cell("", W[i], false, al[i], cols[i]);
            detail.Controls.Add(SlipReportKit.Table(0, 0, 70, cells));
            float qrX = 0;
            for (int i = 0; i < W.Length - 1; i++) qrX += W[i];
            var qr = SlipReportKit.Qr("", qrX + 12, 4, 62);
            qr.ExpressionBindings.Add(new ExpressionBinding("BeforePrint", "Text", "[RequestNo]"));
            detail.Controls.Add(qr);
            Bands.Add(detail);

            var groupFoot = new GroupFooterBand { HeightF = 110 };
            string[] sign = { "Người lập (Sản xuất)", "Trưởng bộ phận", "Kho Linh kiện nhận" };
            for (int i = 0; i < sign.Length; i++)
                groupFoot.Controls.Add(SlipReportKit.Label(sign[i], 120 + i * 360, 14, 240, 22, 10, true, TextAlignment.MiddleCenter));
            Bands.Add(groupFoot);

            var footer = new PageFooterBand { HeightF = 24 };
            footer.Controls.Add(SlipReportKit.Label("In bởi: " + printedBy + "   -   " +
                DateTime.Now.ToString("dd/MM/yyyy HH:mm", System.Globalization.CultureInfo.InvariantCulture), 0, 0, 700, 20, 8));
            footer.Controls.Add(new XRPageInfo
            {
                PageInfo = PageInfo.NumberOfTotal,
                Format = "Trang {0}/{1}",
                LocationF = new PointF(929, 0),
                SizeF = new SizeF(200, 20),
                TextAlignment = TextAlignment.MiddleRight,
                Font = new Font("Times New Roman", 8f)
            });
            Bands.Add(footer);
        }
    }

    /// <summary>Thông tin đầu phiếu xuất linh kiện (chuỗi đã định dạng).</summary>
    public sealed class ComponentIssueSlipHeader
    {
        public string IssueNo = "", RequestNos = "", Model = "", ProductPartNo = "", ProductName = "", Quantity = "";
        public string Department = "", Requester = "", IssuedDate = "", NeededDate = "", Shift = "", IssuedBy = "";
        // Tuỳ chọn để tái dùng mẫu cho chứng từ khác (vd chứng từ kho NO_TRACK). Để null = mẫu "Phiếu xuất linh kiện".
        public string Title = "PHIẾU XUẤT LINH KIỆN";
        public string[] RightLabels;   // 4 nhãn cột phải của đầu phiếu
        public string[] RightValues;   // 4 giá trị tương ứng
        public string[] SignTitles;    // 4 chức danh ký
        public string[] SignDepts;     // 4 bộ phận ký
    }

    /// <summary>
    /// PHIẾU XUẤT LINH KIỆN (A4 dọc) theo mẫu bản giấy: đầu phiếu + bảng SỐ LƯỢNG YÊU CẦU / SỐ LƯỢNG CUNG CẤP + 4 chữ ký.
    /// Mã QR = số phiếu xuất (IssueNo). DataSource: ComponentSlipData.PrepareIssueRows (cột chuỗi, đã ẩn lặp lại ở các lô sau).
    /// </summary>
    public sealed class ComponentIssueSlipReport : XtraReport
    {
        private static readonly float[] LW = { 105, 125, 70, 38, 50, 50 };          // 438
        private static readonly float[] RW = { 32, 150, 55, 92 };                    // 329

        public ComponentIssueSlipReport(DataTable rows, ComponentIssueSlipHeader h)
        {
            PaperKind = DevExpress.Drawing.Printing.DXPaperKind.A4;
            Landscape = false;
            Margins = new Margins(30, 30, 30, 30);
            DisplayName = "Phiếu xuất linh kiện";
            DataSource = rows;

            var head = new ReportHeaderBand { HeightF = 345 };

            var logo = new XRPictureBox
            {
                LocationF = new PointF(0, 0),
                SizeF = new SizeF(70, 70),
                Sizing = ImageSizeMode.Squeeze
            };
            try { logo.ImageSource = new DevExpress.XtraPrinting.Drawing.ImageSource(global::PCTP.Properties.Resources.logo, true); }
            catch { /* thiếu logo vẫn in được phiếu */ }
            head.Controls.Add(logo);
            head.Controls.Add(SlipReportKit.Label("FCC (VIETNAM) CO., LTD", 76, 2, 380, 18, 10, true));
            head.Controls.Add(SlipReportKit.Label("Plot A5, Thang Long Industrial Park, Dong Anh District, Ha Noi", 76, 21, 380, 16, 9));
            head.Controls.Add(SlipReportKit.Label("Tel: +84-243-955 0030", 76, 37, 380, 16, 9));
            head.Controls.Add(SlipReportKit.Label("Fax: +84-243-955 0031", 76, 53, 380, 16, 9));

            // Khung duyệt góc phải trên
            float[] aw = { 28, 62, 48, 54, 52, 53 }; // 297
            string[] ah = { "STT", "Ngày lập", "Lý do", "Người lập", "Xác nhận", "Duyệt" };
            string[] av = { "1", h.IssuedDate, "Lập mới", h.IssuedBy, "", "" };
            var hc = new XRTableCell[6]; var vc = new XRTableCell[6];
            for (int i = 0; i < 6; i++)
            {
                hc[i] = SlipReportKit.Cell(ah[i], aw[i], true, TextAlignment.MiddleCenter, null, false, 7.5f);
                vc[i] = SlipReportKit.Cell(av[i], aw[i], false, TextAlignment.MiddleCenter, null, false, 7.5f);
            }
            head.Controls.Add(SlipReportKit.Table(470, 0, 18, hc));
            head.Controls.Add(SlipReportKit.Table(470, 18, 20, vc));

            // QR số phiếu xuất
            head.Controls.Add(SlipReportKit.Qr(h.IssueNo, 697, 44, 70));
            head.Controls.Add(SlipReportKit.Label(h.IssueNo, 560, 116, 207, 16, 8, false, TextAlignment.MiddleRight));

            head.Controls.Add(SlipReportKit.Label(string.IsNullOrEmpty(h.Title) ? "PHIẾU XUẤT LINH KIỆN" : h.Title, 0, 100, 767, 34, h.Title != null && h.Title.Length > 30 ? 14f : 20f, true, TextAlignment.MiddleCenter));

            // Thông tin chung
            float y = 148;
            string[,] left = { { "Model:", h.Model }, { "Mã SP:", h.ProductPartNo }, { "Tên SP:", h.ProductName }, { "Số lượng:", h.Quantity } };
            string[,] right = (h.RightLabels != null && h.RightLabels.Length == 4 && h.RightValues != null && h.RightValues.Length == 4)
                ? new string[,] { { h.RightLabels[0], h.RightValues[0] }, { h.RightLabels[1], h.RightValues[1] },
                                  { h.RightLabels[2], h.RightValues[2] }, { h.RightLabels[3], h.RightValues[3] } }
                : new string[,] { { "Số phiếu xuất:", h.IssueNo }, { "Bộ phận yêu cầu:", h.Department },
                                  { "Người yêu cầu:", h.Requester }, { "Số phiếu yêu cầu:", h.RequestNos } };
            for (int i = 0; i < 4; i++)
            {
                head.Controls.Add(SlipReportKit.Label(left[i, 0], 0, y + i * 22, 70, 20, 10));
                head.Controls.Add(SlipReportKit.Label(left[i, 1], 72, y + i * 22, 300, 20, 10, true));
                head.Controls.Add(SlipReportKit.Label(right[i, 0], 390, y + i * 22, 110, 20, 10));
                head.Controls.Add(SlipReportKit.Label(right[i, 1], 502, y + i * 22, 265, 20, 10, true));
            }

            // Hai khối tiêu đề
            y = 244;
            head.Controls.Add(SlipReportKit.Table(0, y, 22,
                SlipReportKit.Cell("SỐ LƯỢNG YÊU CẦU", 438, true, TextAlignment.MiddleCenter, null, true, 10),
                SlipReportKit.Cell("SỐ LƯỢNG CUNG CẤP", 329, true, TextAlignment.MiddleCenter, null, false, 10)));
            head.Controls.Add(SlipReportKit.Table(0, y + 22, 20,
                SlipReportKit.Cell("Ngày phát hành:   " + h.IssuedDate, 438, false, TextAlignment.MiddleLeft, null, true, 9),
                SlipReportKit.Cell("Ngày phát hành:   " + h.IssuedDate, 329, false, TextAlignment.MiddleLeft, null, false, 9)));
            head.Controls.Add(SlipReportKit.Table(0, y + 42, 20,
                SlipReportKit.Cell("Ngày yêu cầu:   " + h.NeededDate + (string.IsNullOrEmpty(h.Shift) ? string.Empty : "          Ca: " + h.Shift), 438, false, TextAlignment.MiddleLeft, null, true, 9),
                SlipReportKit.Cell("Ngày yêu cầu:   " + h.NeededDate + (string.IsNullOrEmpty(h.Shift) ? string.Empty : "          Ca: " + h.Shift), 329, false, TextAlignment.MiddleLeft, null, false, 9)));

            string[] lh = { "Mã linh kiện", "Tên linh kiện", "Nhà cung cấp", "Hệ số", "Số lượng", "Tổng" };
            string[] rh = { "STT", "Số lô", "Số lượng", "Ghi chú" };
            var hcells = new XRTableCell[10];
            for (int i = 0; i < 6; i++) hcells[i] = SlipReportKit.Cell(lh[i], LW[i], true, TextAlignment.MiddleCenter, null, true, 9);
            for (int i = 0; i < 4; i++) hcells[6 + i] = SlipReportKit.Cell(rh[i], RW[i], true, TextAlignment.MiddleCenter, null, true, 9);
            head.Controls.Add(SlipReportKit.Table(0, y + 62, 32, hcells));
            head.HeightF = y + 62 + 32;
            Bands.Add(head);

            // Dòng chi tiết: mỗi lô 1 dòng, thông tin linh kiện chỉ hiện ở dòng đầu của mã
            string[] cols = { "ComponentPartNo", "ComponentName", "Supplier", "Factor", "RequiredQtyText", "TotalQtyText",
                              "Seq", "LotNo", "LotQtyText", "Note" };
            TextAlignment[] al = { TextAlignment.MiddleLeft, TextAlignment.MiddleLeft, TextAlignment.MiddleLeft, TextAlignment.MiddleCenter,
                TextAlignment.MiddleRight, TextAlignment.MiddleRight, TextAlignment.MiddleCenter, TextAlignment.MiddleLeft,
                TextAlignment.MiddleRight, TextAlignment.MiddleLeft };
            var dcells = new XRTableCell[10];
            for (int i = 0; i < 10; i++)
                dcells[i] = SlipReportKit.Cell("", i < 6 ? LW[i] : RW[i - 6], false, al[i], cols[i], false, 9);
            var detail = new DetailBand { HeightF = 22 };
            detail.Controls.Add(SlipReportKit.Table(0, 0, 22, dcells));
            Bands.Add(detail);

            var foot = new ReportFooterBand { HeightF = 190 };
            string[] st = (h.SignTitles != null && h.SignTitles.Length == 4) ? h.SignTitles
                : new[] { "Người xác nhận", "Người cung cấp", "Người kiểm tra", "Người nhận hàng" };
            string[] sd = (h.SignDepts != null && h.SignDepts.Length == 4) ? h.SignDepts
                : new[] { "Part Control", "Part Control", string.IsNullOrEmpty(h.Department) ? "ASSY" : h.Department,
                          string.IsNullOrEmpty(h.Department) ? "ASSY" : h.Department };
            for (int i = 0; i < 4; i++)
            {
                foot.Controls.Add(SlipReportKit.Label(st[i], i * 191.75f, 14, 191.75f, 20, 10, false, TextAlignment.MiddleCenter));
                foot.Controls.Add(SlipReportKit.Label("Bộ phận", i * 191.75f, 62, 191.75f, 18, 10, false, TextAlignment.MiddleCenter));
                foot.Controls.Add(SlipReportKit.Label(sd[i], i * 191.75f, 80, 191.75f, 18, 10, false, TextAlignment.MiddleCenter));
            }
            foot.Controls.Add(SlipReportKit.Label(
                "Yêu cầu:  PC: Sau khi chuẩn bị linh kiện, phải kiểm tra lại tên, mã, số lượng và ký tên vào mục CHECK(PC).",
                0, 126, 767, 20, 9.5f, true, TextAlignment.MiddleCenter));
            foot.Controls.Add(SlipReportKit.Label(
                "PD: Sau khi nhận linh kiện, phải kiểm tra lại tên, mã, số lượng và ký tên vào mục CHECK(PD).",
                0, 148, 767, 20, 9.5f, true, TextAlignment.MiddleCenter));
            Bands.Add(foot);
        }
    }
}
