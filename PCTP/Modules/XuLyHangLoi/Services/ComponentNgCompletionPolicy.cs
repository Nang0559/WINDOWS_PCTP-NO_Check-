using System;

namespace PCTP.Modules.XuLyHangLoi.Services
{
    /// <summary>Trạng thái hồ sơ NG linh kiện + yêu cầu giao bù (MES.FVN_ComponentRequest, RequestType=REPLACEMENT) của một phiếu xử lý bất thường.</summary>
    public sealed class ComponentReplacementInfo
    {
        public long NgReturnId { get; set; }
        public string NgReturnNo { get; set; }
        /// <summary>Null nếu chưa tạo yêu cầu giao bù.</summary>
        public string RequestNo { get; set; }
        /// <summary>REQUESTED | PARTIAL | ISSUED | CANCELLED; null nếu chưa có yêu cầu.</summary>
        public string RequestStatus { get; set; }
        /// <summary>OPEN | QUARANTINED | DISPOSED | CANCELLED.</summary>
        public string NgStatus { get; set; }
        /// <summary>Số dòng NG của hồ sơ; -1 nếu DB chưa áp migration 193.</summary>
        public int LineCount { get; set; }
        /// <summary>Số dòng NG đã cách ly tại PART nhưng chưa xử lý (trả NCC / scrap / nhả dùng lại); -1 nếu chưa có migration 193.</summary>
        public int PendingLineCount { get; set; }
        public bool HasRequest { get { return !string.IsNullOrEmpty(RequestNo); } }
        public bool IsFullyIssued { get { return string.Equals(RequestStatus, "ISSUED", StringComparison.Ordinal); } }
        public bool IsCancelled { get { return string.Equals(RequestStatus, "CANCELLED", StringComparison.Ordinal); } }
    }

    /// <summary>
    /// Điều kiện để phiếu xử lý bất thường nguồn LinhKienNG được hoàn tất. Hàm thuần, không đọc DB, để test được.
    /// Trả null nếu hợp lệ; ngược lại trả lý do tiếng Việt.
    /// </summary>
    public static class ComponentNgCompletionPolicy
    {
        public static string CheckCanComplete(ComponentReplacementInfo info, bool requireReplacement)
        {
            if (info == null)
                return "Phiếu chưa có hồ sơ NG linh kiện trong MES. Hãy mở hồ sơ NG (Điều hành sản xuất → XỬ LÝ NG LINH KIỆN) trước khi hoàn tất.";
            if (info.LineCount < 0 || info.PendingLineCount < 0)
                return "Chưa đọc được số dòng NG của hồ sơ " + info.NgReturnNo + ". Hãy áp migration 193 cho DB FVN_PCTP.";
            if (info.LineCount == 0)
                return "Hồ sơ NG " + info.NgReturnNo + " chưa có dòng NG nào (chưa tiếp nhận / scrap).";
            if (info.PendingLineCount > 0)
                return "Hồ sơ NG " + info.NgReturnNo + " còn " + info.PendingLineCount +
                       " dòng đang cách ly tại PART chưa xử lý (trả NCC / scrap / nhả dùng lại).";

            bool activeRequest = info.HasRequest && !info.IsCancelled;
            if (activeRequest && !info.IsFullyIssued)
                return "Yêu cầu giao bù " + info.RequestNo + " chưa được kho cấp đủ (trạng thái " + info.RequestStatus +
                       "). Cấp đủ hoặc hủy yêu cầu trước khi hoàn tất phiếu.";
            if (requireReplacement && !activeRequest)
                return "Phiếu hướng ChiGiaoBu nhưng chưa có yêu cầu giao bù hợp lệ.";
            return null;
        }
    }
}
