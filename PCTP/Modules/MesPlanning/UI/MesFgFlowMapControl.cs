using System.Drawing;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Sơ đồ "Quy trình &amp; luồng dữ liệu kho thành phẩm" 6 làn, cùng khuôn với MesComponentFlowMapControl:
    /// Đơn giao theo ngày → Kiểm tồn &amp; FIFO → Hàng chờ giao (pick LOT/QR) → Xuất giao → Kết quả giao → Tồn TP &amp; đã giao trong ngày.
    /// Khóa ô lệnh: order, fifo, queue, issue, trace, return, stock.
    /// Khóa nhãn: onTime, late, fifoOk, fifoBad, queued, issued, ok, ng.
    /// Kết quả giao rẽ hai nhánh: Giao thành công (mọi dòng của phiếu OK) hoặc NG → xử lý hàng trả.
    /// </summary>
    public sealed class MesFgFlowMapControl : MesFlowCanvasControl
    {
        public MesFgFlowMapControl()
        {
            var blue = Color.FromArgb(46, 110, 190);
            var green = Color.FromArgb(34, 139, 84);
            var orange = Color.FromArgb(214, 122, 0);
            var red = Color.FromArgb(190, 50, 50);
            var purple = Color.FromArgb(96, 84, 170);
            var teal = Color.FromArgb(0, 112, 160);
            var slate = Color.FromArgb(84, 100, 120);
            var note = Color.FromArgb(70, 80, 95);

            AddLane("ĐƠN GIAO THEO NGÀY", 0, 215);
            AddLane("KIỂM TỒN & FIFO", 215, 430);
            AddLane("HÀNG CHỜ GIAO (PICK LOT / QR)", 430, 650);
            AddLane("XUẤT GIAO", 650, 870);
            AddLane("KẾT QUẢ GIAO", 870, 1090);
            AddLane("TỒN THÀNH PHẨM & ĐÃ GIAO TRONG NGÀY", 1090, MesFlowCanvasControl.CanvasWidth);

            // Cột 0 - Đơn giao theo ngày
            AddBox(22, 56, 170, 46, "Đơn giao IFS (MP / SP)", "Chọn ngày, khách hàng");
            AddNode("order", "ĐƠN GIAO\nTHEO NGÀY", 22, 140, 170, 44, blue);
            AddPill("onTime", "ĐÚNG GIỜ GIAO", 32, 196, 150, 24, green, false);
            AddPill("late", "TRỄ GIỜ GIAO", 32, 228, 150, 24, red, false);
            AddNote(26, 264, "Trễ = NGAYGIAO + GIOGIAO < giờ hiện tại\n(tính cả ca đêm qua 00:00)", false, note);
            AddConnector(false, 107, 102, 107, 140);
            AddConnector(false, 107, 184, 107, 196);
            AddConnector(false, 107, 220, 107, 228);

            // Cột 1 - Kiểm tồn & FIFO
            AddNode("fifo", "KIỂM TỒN KHO TP\n& FIFO", 232, 140, 182, 44, blue);
            AddPill("fifoOk", "ĐẠT FIFO", 247, 196, 150, 24, green, false);
            AddPill("fifoBad", "SAI THỨ TỰ LOT", 247, 228, 150, 24, red, false);
            AddNote(236, 264, "Chỉ kiểm mã bật EnforceFifo theo Site:\nLOT pick phải là LOT cũ nhất còn tồn", false, note);
            AddBox(232, 312, 182, 40, "KHO THÀNH PHẨM (FG)", "vFVN_PCTP_SlotInventory");
            AddConnector(true, 192, 162, 232, 162);
            AddConnector(false, 323, 184, 323, 196);
            AddConnector(false, 323, 220, 323, 228);

            // Cột 2 - Hàng chờ giao
            AddNode("queue", "HÀNG CHỜ GIAO\n(PICK LOT / QR)", 448, 140, 184, 44, purple);
            AddPill("queued", "CHỜ GIAO", 465, 196, 150, 24, purple, false);
            AddNote(452, 232, "Phiếu chờ + số lượng chờ\nLOT đã pick, vị trí kho", false, note);
            AddConnector(true, 414, 162, 448, 162);
            AddConnector(false, 540, 184, 540, 196);

            // Cột 3 - Xuất giao
            AddNode("issue", "XUẤT GIAO", 668, 140, 184, 44, teal);
            AddPill("issued", "ĐÃ XUẤT GIAO", 685, 196, 150, 24, green, false);
            AddNote(672, 232, "Lưu phiếu giao + lệnh giao\n(ghi qua thao tác giao hàng hiện có)", false, note);
            AddBox(668, 290, 184, 40, "Phiếu giao đã lưu", "FVN_LUUPHIEUGIAOHANG");
            AddConnector(true, 632, 162, 668, 162);
            AddConnector(false, 760, 184, 760, 196);

            // Cột 4 - Kết quả giao (2 nhánh)
            AddPill("ok", "GIAO THÀNH CÔNG\n(mọi dòng OK)", 892, 120, 176, 44, green, false);
            AddPill("ng", "GIAO NG\n(còn dòng NG)", 892, 214, 176, 44, red, false);
            AddNode("return", "XỬ LÝ HÀNG TRẢ", 892, 290, 176, 40, orange);
            AddNote(894, 340, "Phiếu trả đang mở, số lượng NG\nrework / đền bù / hủy", false, note);
            AddConnector(true, 852, 162, 872, 162, 872, 142, 892, 142);
            AddConnector(true, 872, 162, 872, 236, 892, 236);
            AddConnector(false, 980, 258, 980, 290);

            // Cột 5 - Tồn TP & đã giao trong ngày
            AddNode("stock", "TỒN TP KHẢ DỤNG\n(OnHand − Reserved)", 1104, 140, 174, 44, green);
            AddNode("trace", "TRUY VẾT LOT\nGIAO HÀNG", 1104, 210, 174, 44, slate);
            AddPill("stockctl", "ĐÃ GIAO HÔM NAY", 1104, 280, 174, 24, green, true);
            AddNote(1106, 316, "Tồn khả dụng kho FG\n& tổng đã xuất giao trong ngày", false, note);
            AddConnector(true, 1068, 142, 1086, 142, 1086, 162, 1104, 162);
            AddConnector(false, 1191, 184, 1191, 210);
            AddConnector(false, 1191, 254, 1191, 280);

            SetBanner("Đơn giao IFS → kiểm FIFO → hàng chờ giao → xuất giao → kết quả (OK / NG → hàng trả) → tồn TP. Màn hình chỉ đọc; nút ghi gọi lại đúng thao tác giao hàng hiện có.");
        }

        /// <summary>
        /// Sáng nhãn theo dòng đang chọn. docState: "OK" (mọi dòng của phiếu OK), "NG", "ISSUED" (đã lưu phiếu = đã xuất kho), "PENDING" hoặc null.
        /// late / fifoViolation lấy từ dòng lưới.
        /// </summary>
        public void ApplyRowState(string flowStage, string docState, bool late, bool fifoViolation)
        {
            SetPill("late", late);
            SetPill("onTime", !late && flowStage == "ORDER");
            SetPill("fifoOk", flowStage == "FIFO" && !fifoViolation);
            SetPill("fifoBad", flowStage == "FIFO" && fifoViolation);
            SetPill("queued", flowStage == "QUEUE");
            SetPill("issued", flowStage == "ISSUED" || docState == "ISSUED");
            SetPill("ok", docState == "OK");
            SetPill("ng", docState == "NG");
            int lane = flowStage == "ORDER" ? 0 : flowStage == "FIFO" ? 1 : flowStage == "QUEUE" ? 2
                : flowStage == "ISSUED" ? (docState == "OK" || docState == "NG" ? 4 : 3)
                : docState == "ISSUED" ? 3
                : flowStage == "RETURN" ? 4 : flowStage == "STOCK" ? 5 : -1;
            SetActiveLane(lane);
        }
    }
}
