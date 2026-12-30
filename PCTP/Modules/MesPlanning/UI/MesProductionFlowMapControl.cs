using System.Drawing;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Sơ đồ "Quy trình &amp; luồng dữ liệu điều hành sản xuất MES" 5 cột:
    /// Khởi tạo &amp; lập kế hoạch → Phát hành lệnh → Vận hành sản xuất thực tế → Tạo LOT sản xuất &amp; BOM → Hoàn thành &amp; đóng lệnh.
    /// Thứ tự nghiệp vụ: RELEASE → START → TẠO LOT → TIÊU HAO → GHI OK/NG → COMPLETE → CLOSE.
    /// Mỗi ô lệnh vừa hiển thị trạng thái (đã xong / đang ở bước này / có thể bấm / chưa thể bấm) vừa là nút lệnh;
    /// các nhãn (DRAFT, RELEASED, LOT CREATED, RUNNING, PAUSED, COMPLETED, CLOSED) sáng lên theo trạng thái lệnh.
    /// Khóa ô lệnh: select, create, release, lot, consume, output, ngreturn, start, pause, resume, complete, close, history.
    /// Khóa nhãn: draft, released, lotcreated, running, paused, completed, closed, ok, ng.
    /// </summary>
    public sealed class MesProductionFlowMapControl : MesFlowCanvasControl
    {
        public MesProductionFlowMapControl()
        {
            var blue = Color.FromArgb(46, 110, 190);
            var green = Color.FromArgb(34, 139, 84);
            var orange = Color.FromArgb(214, 122, 0);
            var purple = Color.FromArgb(96, 84, 170);
            var teal = Color.FromArgb(0, 112, 160);
            var slate = Color.FromArgb(84, 100, 120);
            var gray = Color.FromArgb(110, 120, 135);
            var note = Color.FromArgb(70, 80, 95);

            AddLane("KHỞI TẠO & LẬP KẾ HOẠCH", 0, 233);
            AddLane("PHÁT HÀNH LỆNH", 233, 438);
            AddLane("VẬN HÀNH SẢN XUẤT THỰC TẾ", 438, 853);
            AddLane("TẠO LOT SẢN XUẤT & BOM", 853, 1059);
            AddLane("HOÀN THÀNH & ĐÓNG LỆNH", 1059, MesFlowCanvasControl.CanvasWidth);

            // Cột 0
            AddBox(45, 56, 157, 48, "Kế hoạch sản xuất FIRM", "(ProductionPlanLineId)");
            AddBox(91, 128, 64, 25, "OrderNo", null);
            AddNode("select", "CHỌN KẾ HOẠCH FIRM", 34, 177, 179, 38, blue);
            AddNode("create", "TẠO LỆNH TỪ KẾ HOẠCH", 34, 226, 179, 38, blue);
            AddNote(116, 216, "&", true, note);
            AddPill("draft", "DRAFT / KHỞI TẠO", 66, 281, 115, 24, gray, false);
            AddNote(187, 140, "ProductionPlanLineId\nOrderNo", false, note);
            AddConnector(false, 123, 104, 123, 128);
            AddConnector(true, 123, 153, 123, 177);
            AddConnector(false, 123, 264, 123, 281);

            // Cột 1
            AddNode("release", "RELEASE LỆNH", 253, 192, 165, 40, blue);
            AddPill("released", "RELEASED / ĐÃ PHÁT HÀNH", 256, 253, 160, 24, blue, false);
            AddBox(265, 303, 142, 25, "Tạo ProductionOrderId", null);
            AddNote(392, 150, "ProductionOrderId", false, note);
            AddConnector(true, 213, 215, 233, 215, 233, 212, 253, 212);
            AddConnector(false, 335, 232, 335, 253);
            AddConnector(true, 335, 277, 335, 303);

            // Cột 2 - vận hành (START trước khi tạo LOT)
            AddGroup(459, 56, 374, 278, "VẬN HÀNH & THEO DÕI SẢN XUẤT", "(Production Runtime)");
            AddPill("running", "RUNNING\nĐANG SẢN XUẤT", 583, 120, 126, 40, green, false);
            AddNode("start", "START LỆNH", 477, 192, 126, 40, green);
            AddNode("pause", "PAUSE LỆNH", 688, 192, 126, 40, orange);
            AddPill("paused", "PAUSED / TẠM DỪNG", 688, 238, 126, 22, orange, false);
            AddNode("resume", "RESUME LỆNH", 583, 271, 126, 40, blue);
            AddConnector(true, 418, 212, 477, 212);
            AddConnector(true, 540, 192, 540, 140, 583, 140);
            AddConnector(true, 709, 140, 751, 140, 751, 192);
            AddConnector(true, 751, 260, 751, 291, 709, 291);
            AddConnector(true, 583, 291, 540, 291, 540, 232);

            // Cột 3 - tạo LOT & tiêu hao
            AddNode("lot", "TẠO LOT SẢN XUẤT", 874, 192, 164, 40, blue);
            AddPill("lotcreated", "LOT CREATED / ĐÃ TẠO LOT", 876, 253, 160, 24, gray, false);
            AddBox(892, 303, 128, 25, "Tạo ProductionLotId", null);
            AddNote(962, 342, "Component LOT", false, note);
            AddNode("consume", "TIÊU HAO LOT\nLINH KIỆN", 874, 374, 164, 51, purple);
            AddNote(874, 432, "Truy vấn Cấu trúc Sản phẩm BOM\n(Bill of Materials)\n•  Quét/Trừ tồn LOT linh kiện\n•  Khớp danh mục BOM vật tư", false, note);
            AddConnector(true, 833, 212, 874, 212);
            AddConnector(false, 956, 232, 956, 253);
            AddConnector(true, 956, 277, 956, 303);
            AddConnector(true, 956, 328, 956, 374);

            // Ghi nhận sản lượng (sau tiêu hao, đọc từ phải sang trái)
            AddConnector(true, 874, 399, 852, 399, 852, 420, 831, 420);
            AddNode("output", "GHI NHẬN SẢN LƯỢNG\n(Output Recording)", 660, 395, 171, 51, gray);
            AddConnector(false, 660, 420, 630, 420);
            AddConnector(true, 630, 420, 630, 382, 566, 382);
            AddConnector(true, 630, 420, 630, 448, 566, 448);
            AddPill("ok", "Số lượng OK", 475, 369, 91, 26, green, true);
            AllowPillClick("ok");
            AddNote(475, 399, "LOT thành phẩm", true, Color.FromArgb(30, 36, 46));
            AddNote(475, 414, "(Finished Goods LOT)", false, note);
            AddPill("ng", "Số lượng NG", 475, 441, 91, 26, Color.FromArgb(200, 55, 45), true);
            AddNote(475, 471, "Defect/Scrap", true, Color.FromArgb(30, 36, 46));
            AddNote(475, 486, "Phế phẩm & Lỗi", false, note);
            AddNode("ngreturn", "XỬ LÝ NG LINH KIỆN", 660, 474, 171, 38, Color.FromArgb(190, 65, 55));
            AddConnector(true, 566, 461, 600, 461, 600, 493, 660, 493);

            // Cột 4
            AddNode("complete", "COMPLETE LỆNH", 1080, 192, 175, 40, teal);
            AddPill("completed", "COMPLETED / HOÀN THÀNH", 1085, 253, 165, 24, teal, false);
            AddNode("close", "CLOSE LỆNH", 1080, 314, 175, 40, slate);
            AddPill("closed", "CLOSED / ĐÃ ĐÓNG", 1107, 376, 123, 24, slate, false);
            AddNode("history", "LỊCH SỬ LỆNH", 1080, 437, 175, 40, gray);
            // đi phía trên cột LOT để không cắt qua ô TẠO LOT
            AddConnector(true, 833, 80, 1167, 80, 1167, 192);
            AddConnector(false, 1167, 232, 1167, 253);
            AddConnector(true, 1167, 277, 1167, 314);
            AddConnector(false, 1167, 354, 1167, 376);
            AddConnector(true, 1167, 400, 1167, 437);

            SetBanner("Lệnh/LOT/công đoạn/tiêu hao đều ghi vào MES; DIRECT không tạo tồn WIP, VIA_WIP dùng ledger chung.");
        }

        /// <summary>Sáng các nhãn trạng thái theo mã trạng thái lệnh (0 mới tạo, 10 phát hành, 20 chạy, 30 tạm dừng, 40 hoàn thành, 50 đóng); -1 = chưa có lệnh.</summary>
        public void ApplyOrderStatus(int status, bool hasLot)
        {
            SetPill("draft", status == 0);
            SetPill("released", status == 10);
            SetPill("lotcreated", hasLot && status >= 10 && status < 900);
            SetPill("running", status == 20);
            SetPill("paused", status == 30);
            SetPill("completed", status == 40);
            SetPill("closed", status == 50);
            int lane = status == 0 ? 0 : status == 10 ? 1 : status == 20 || status == 30 ? 2 : status == 40 || status == 50 ? 4 : -1;
            if (hasLot && (status == 10 || status == 20)) lane = 3;
            SetActiveLane(lane);
        }
    }
}
