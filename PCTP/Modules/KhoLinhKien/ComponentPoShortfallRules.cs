using System;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>
    /// Quy tắc thuần (không SQL, không giao diện) cho xử lý thiếu hàng của PO linh kiện: chốt thiếu theo dòng, cấp tem bù,
    /// thu hồi tem. Phản chiếu các thủ tục migration 220 (usp_FVN_ComponentPoLine_ShortClose / _ReissueRemaining,
    /// usp_FVN_ComponentLot_Void) để nút chỉ bật khi thao tác có thể thành công và để kiểm thử; SQL vẫn là nơi quyết định.
    /// </summary>
    public static class ComponentPoShortfallRules
    {
        /// <summary>Số lượng dòng còn chờ nhận: đặt - đã nhận - đã chốt thiếu (không âm).</summary>
        public static decimal Outstanding(decimal orderQty, decimal receivedQty, decimal shortClosedQty)
        {
            decimal value = orderQty - receivedQty - shortClosedQty;
            return value < 0 ? 0 : value;
        }

        /// <summary>Chốt thiếu theo dòng: chỉ khi PO đã phát hành hoặc đang nhận dở.</summary>
        public static bool CanShortCloseLine(int poStatusCode)
        {
            return poStatusCode == ComponentPoStatus.Released || poStatusCode == ComponentPoStatus.PartiallyReceived;
        }

        /// <summary>Thu hồi tem: PO phát hành / đang nhận dở và LOT chưa nhận gì (LOT đã nhận cần trả hàng, không thu hồi).</summary>
        public static bool CanVoidLot(int poStatusCode, string lotStatus, decimal receivedQty)
        {
            return CanShortCloseLine(poStatusCode)
                && string.Equals((lotStatus ?? string.Empty).Trim(), "ISSUED", StringComparison.OrdinalIgnoreCase)
                && receivedQty == 0;
        }

        /// <summary>Cấp tem bù: PO phát hành, đang nhận dở hoặc đã nhận đủ (nhận dư / mở lại phần đã chốt thiếu).</summary>
        public static bool CanReissue(int poStatusCode)
        {
            return poStatusCode == ComponentPoStatus.Released
                || poStatusCode == ComponentPoStatus.PartiallyReceived
                || poStatusCode == ComponentPoStatus.Received;
        }

        /// <summary>Phần số lượng chưa có tem hoạt động phủ: đặt - đã chốt thiếu - tổng SL của các LOT chưa hủy.</summary>
        public static decimal Uncovered(decimal orderQty, decimal shortClosedQty, decimal activeIssuedQty)
        {
            return orderQty - shortClosedQty - activeIssuedQty;
        }

        /// <summary>Số tem sẽ sinh cho phần chưa phủ theo SL / thùng; cùng giới hạn 5000 tem / dòng với phát hành PO.</summary>
        public static int LabelCount(decimal uncoveredQty, decimal packQty)
        {
            if (uncoveredQty <= 0) throw new ArgumentException("Không còn số lượng nào cần cấp tem.");
            if (packQty <= 0) throw new ArgumentException("SL / thùng phải lớn hơn 0.");
            decimal count = Math.Ceiling(uncoveredQty / packQty);
            if (count > ComponentPackSplit.MaxCartonsPerLine)
                throw new InvalidOperationException("Quy cách đóng gói quá nhỏ so với số lượng: vượt " + ComponentPackSplit.MaxCartonsPerLine + " tem cho một dòng.");
            return (int)count;
        }

        /// <summary>Lý do bắt buộc cho mọi thao tác ngoại lệ; trả về chuỗi đã cắt khoảng trắng.</summary>
        public static string RequireReason(string reason, string action)
        {
            string text = (reason ?? string.Empty).Trim();
            if (text.Length == 0) throw new ArgumentException("Bắt buộc nhập lý do (" + action + ").");
            return text;
        }
    }
}
