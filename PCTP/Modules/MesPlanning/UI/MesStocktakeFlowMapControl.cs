using System.Drawing;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// Sơ đồ "Quy trình &amp; luồng dữ liệu kiểm kê kho" 6 làn, cùng khuôn với MesFgFlowMapControl / MesComponentFlowMapControl:
    /// Lập đợt &amp; snapshot → Đóng kho → Đếm → Nộp &amp; duyệt → Ghi sổ → Mở kho &amp; đối soát.
    /// Khóa ô: create, freeze, count, submit, approve, post, unfreeze, audit.
    /// Khóa nhãn: snap, notFrozen, frozen, counting, recount, drift, pending, noReason, rejected, posted, stillFrozen, done.
    /// Sơ đồ chỉ minh hoạ luồng và sáng nhãn theo đợt đang chọn; không ghi dữ liệu. Quy tắc: tồn chỉ đổi qua ledger
    /// (usp_FVN_PCTP_PostStockMovement), kiểm kê không ghi trực tiếp FVN_STOCKTP / SlotLot / InventoryBalance.
    /// </summary>
    public sealed class MesStocktakeFlowMapControl : MesFlowCanvasControl
    {
        public MesStocktakeFlowMapControl()
        {
            var blue = Color.FromArgb(46, 110, 190);
            var green = Color.FromArgb(34, 139, 84);
            var orange = Color.FromArgb(214, 122, 0);
            var red = Color.FromArgb(190, 50, 50);
            var purple = Color.FromArgb(96, 84, 170);
            var teal = Color.FromArgb(0, 112, 160);
            var slate = Color.FromArgb(84, 100, 120);
            var note = Color.FromArgb(70, 80, 95);

            AddLane("LẬP ĐỢT & SNAPSHOT", 0, 215);
            AddLane("ĐÓNG KHO", 215, 430);
            AddLane("ĐẾM (ĐẾM MÙ)", 430, 650);
            AddLane("NỘP & DUYỆT", 650, 870);
            AddLane("GHI SỔ TỒN", 870, 1090);
            AddLane("MỞ KHO & ĐỐI SOÁT", 1090, MesFlowCanvasControl.CanvasWidth);

            // Làn 0 - Lập đợt
            AddBox(22, 56, 170, 46, "Tồn MES (Ledger)", "FVN_InventoryBalance");
            AddNode("create", "TẠO ĐỢT\nKIỂM KÊ", 22, 140, 170, 44, blue);
            AddPill("snap", "SNAPSHOT TỒN", 32, 196, 150, 24, blue, false);
            AddNote(26, 232, "Chọn Area (PART / WIP / FG) + kho\nChụp tồn theo Location + LOT + trạng thái\nBỏ slot ảo A0", false, note);
            AddConnector(false, 107, 102, 107, 140);
            AddConnector(false, 107, 184, 107, 196);

            // Làn 1 - Đóng kho
            AddNode("freeze", "ĐÓNG KHO\n(KHOÁ GIAO DỊCH)", 232, 140, 182, 44, purple);
            AddPill("notFrozen", "CHƯA ĐÓNG KHO", 247, 196, 150, 24, red, false);
            AddPill("frozen", "KHO ĐANG ĐÓNG", 247, 228, 150, 24, green, false);
            AddNote(236, 264, "Cần WAREHOUSE.STOCKTAKE_FREEZE / CONFIRM\n(thường là người duyệt). Người đếm chỉ có\nEDIT nên không tự đóng được: đóng trước, đếm sau", false, note);
            AddBox(232, 312, 182, 40, "Chặn ledger tại Location", "FVN_InventoryTransaction");
            AddConnector(true, 192, 162, 232, 162);

            // Làn 2 - Đếm
            AddNode("count", "ĐẾM TỪNG LOT\n(TAY / EXCEL / KHỚP)", 448, 140, 184, 44, teal);
            AddPill("counting", "ĐANG ĐẾM", 465, 196, 150, 24, blue, false);
            AddPill("recount", "CẦN ĐẾM LẠI", 465, 228, 150, 24, orange, false);
            AddPill("drift", "DRIFT SAU SNAPSHOT", 465, 260, 150, 24, red, false);
            AddNote(452, 296, "Lệch quá ngưỡng chính sách → người khác đếm lại\nDrift → Đồng bộ lại tồn rồi đếm lại\nDòng ngoài snapshot: thêm kèm lý do", false, note);
            AddConnector(true, 414, 162, 448, 162);

            // Làn 3 - Nộp & duyệt
            AddNode("submit", "NỘP KIỂM KÊ", 668, 120, 184, 40, blue);
            AddNode("approve", "DUYỆT (FOUR-EYES)\nGHI LÝ DO LỆCH", 668, 196, 184, 44, purple);
            AddPill("pending", "CHỜ DUYỆT", 685, 252, 150, 24, purple, false);
            AddPill("noReason", "THIẾU LÝ DO LỆCH", 685, 284, 150, 24, orange, false);
            AddPill("rejected", "BỊ TỪ CHỐI → ĐẾM LẠI", 685, 316, 150, 24, red, false);
            AddNote(672, 350, "Người duyệt khác người đếm / nộp\nThấy số lệch ở bước này (không phải lúc đếm)", false, note);
            AddConnector(true, 632, 142, 668, 142);
            AddConnector(false, 760, 160, 760, 196);

            // Làn 4 - Ghi sổ
            AddNode("post", "GHI SỔ\nADJUST_IN / ADJUST_OUT", 888, 196, 184, 44, green);
            AddPill("posted", "ĐÃ GHI SỔ", 905, 252, 150, 24, green, false);
            AddNote(892, 288, "Mỗi dòng lệch 1 giao dịch idempotent\nLỗi một dòng → hoàn tác cả đợt", false, note);
            AddBox(888, 340, 184, 40, "Ledger tồn", "usp_FVN_PCTP_PostStockMovement");
            AddConnector(true, 852, 218, 888, 218);

            // Làn 5 - Mở kho & đối soát
            AddNode("unfreeze", "MỞ KHO", 1106, 140, 170, 44, purple);
            AddPill("stillFrozen", "GHI SỔ XONG, KHO CÒN ĐÓNG", 1106, 196, 170, 24, orange, false);
            AddNode("audit", "LỊCH SỬ & AUDIT\n(MỖI LẦN ĐẾM / DUYỆT)", 1106, 246, 170, 44, slate);
            AddPill("done", "HOÀN TẤT", 1106, 302, 170, 24, green, false);
            AddNote(1108, 336, "Mở kho cần STOCKTAKE_FREEZE / CANCEL + lý do", false, note);
            AddConnector(true, 1072, 218, 1089, 218, 1089, 162, 1106, 162);
            AddConnector(false, 1191, 184, 1191, 196);
            AddConnector(false, 1191, 224, 1191, 246);
            AddConnector(false, 1191, 290, 1191, 302);

            SetBanner("Lập đợt (snapshot) → đóng kho → đếm → nộp → duyệt → ghi sổ qua ledger → mở kho. Màn hình chỉ đọc; mọi thao tác ở màn Kiểm kê kho MES và được SQL kiểm quyền lại.");
        }

        /// <summary>
        /// Sáng nhãn theo đợt đang chọn. stage: StocktakeStage.*; status: mã Status của đợt; frozen / requireFreeze theo chính sách;
        /// recount / drift / noReason: đợt có dòng cần đếm lại / drift / thiếu lý do (drift &amp; noReason chỉ truyền true khi người xem có quyền duyệt).
        /// </summary>
        public void ApplyRowState(string stage, string status, bool frozen, bool requireFreeze, bool recount, bool drift, bool noReason)
        {
            bool open = status == "COUNTING" || status == "REJECTED" || status == "SUBMITTED" || status == "APPROVED";
            SetPill("snap", !string.IsNullOrEmpty(status));
            SetPill("notFrozen", open && requireFreeze && !frozen);
            SetPill("frozen", frozen);
            SetPill("counting", status == "COUNTING" || status == "REJECTED");
            SetPill("recount", recount);
            SetPill("drift", drift);
            SetPill("pending", status == "SUBMITTED" || status == "APPROVED");
            SetPill("noReason", noReason);
            SetPill("rejected", status == "REJECTED");
            SetPill("posted", status == "POSTED");
            SetPill("stillFrozen", status == "POSTED" && frozen);
            SetPill("done", stage == StocktakeStage.Done && status == "POSTED");
            int lane = stage == StocktakeStage.Freeze ? 1
                : stage == StocktakeStage.Count ? 2
                : stage == StocktakeStage.Review ? 3
                : stage == StocktakeStage.Post || stage == StocktakeStage.Done ? 5
                : -1;

            // Làn "đã hoàn tất" (✔): 0 Lập đợt, 1 Đóng kho, 2 Đếm, 3 Nộp & duyệt, 4 Ghi sổ, 5 Mở kho.
            // Làn 4 "Ghi sổ" không có chặng riêng (APPROVED chỉ tồn tại trong transaction của Duyệt & ghi sổ) nên được đánh dấu xong
            // khi đợt đã POSTED. Đợt bị huỷ không đánh dấu làn nào (không tuyên bố tiến độ), chỉ giữ làn hiện tại như trước.
            bool cancelled = status == "CANCELLED";
            bool finished = stage == StocktakeStage.Done && status == "POSTED";
            int doneThrough = cancelled || string.IsNullOrEmpty(status) ? -1
                : stage == StocktakeStage.Freeze ? 0
                : stage == StocktakeStage.Count ? 1
                : stage == StocktakeStage.Review ? 2
                : stage == StocktakeStage.Post ? 4
                : finished ? 5
                : -1;
            for (int i = 0; i <= 5; i++) SetLaneDone(i, i <= doneThrough);
            SetActiveLane(finished ? -1 : lane);   // đợt hoàn tất: không còn làn "đang làm", cả 6 làn ✔
        }
    }
}
