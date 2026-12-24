using System;
using System.Collections.Generic;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Một dòng chứng từ kho dùng cho kiểm tra điều kiện in (không phụ thuộc DataTable / CSDL).</summary>
    public sealed class WarehouseVoucherLineState
    {
        public decimal PlannedQty;
        public decimal PostedQty;
        public string ShortageNote;
        public bool IsShort { get { return PostedQty < PlannedQty; } }
    }

    /// <summary>
    /// Quy tắc nghiệp vụ thuần (không truy cập CSDL) của chứng từ KHO LINH KIỆN tự khai báo (migration 196).
    /// SQL vẫn là nơi cưỡng chế cuối cùng; lớp này chỉ để màn hình báo lỗi sớm, đúng thông điệp và kiểm thử được.
    /// </summary>
    public static class WarehouseVoucherRules
    {
        public const string NoTrackIssue = "NO_TRACK_ISSUE";
        public const string ExtraIssue = "EXTRA_ISSUE";
        public const string ReturnToPart = "RETURN_TO_PART";
        public const int MaxQrLength = PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength;

        public static readonly string[] AllTypes = { NoTrackIssue, ExtraIssue, ReturnToPart };

        public static string TypeLabel(string type)
        {
            switch ((type ?? string.Empty).Trim().ToUpperInvariant())
            {
                case NoTrackIssue: return "Cấp mã NO_TRACK (PART → WIP)";
                case ExtraIssue: return "Cấp bổ sung ngoài BOM (PART → WIP)";
                case ReturnToPart: return "Trả linh kiện thừa về PART (WIP → PART)";
                default: return type ?? string.Empty;
            }
        }

        public static string PrintTitle(string type)
        {
            switch ((type ?? string.Empty).Trim().ToUpperInvariant())
            {
                case NoTrackIssue: return "CHỨNG TỪ CẤP LINH KIỆN NO_TRACK (PART → WIP)";
                case ExtraIssue: return "CHỨNG TỪ CẤP BỔ SUNG LINH KIỆN NGOÀI BOM (PART → WIP)";
                case ReturnToPart: return "CHỨNG TỪ TRẢ LINH KIỆN THỪA VỀ KHO PART (WIP → PART)";
                default: return "CHỨNG TỪ KHO LINH KIỆN";
            }
        }

        public static string StatusLabel(string status)
        {
            switch ((status ?? string.Empty).Trim().ToUpperInvariant())
            {
                case "DRAFT": return "Chưa ghi nhận";
                case "POSTED_SHORT": return "Đã ghi - chưa đủ";
                case "POSTED_FULL": return "Đã ghi - đủ";
                default: return status ?? string.Empty;
            }
        }

        /// <summary>Khu vực nguồn / đích của loại chứng từ: cấp = PART → WIP; trả = WIP → PART.</summary>
        public static string SourceArea(string type)
        {
            return string.Equals(type, ReturnToPart, StringComparison.OrdinalIgnoreCase) ? "WIP" : "PART";
        }

        public static string TargetArea(string type)
        {
            return string.Equals(type, ReturnToPart, StringComparison.OrdinalIgnoreCase) ? "PART" : "WIP";
        }

        /// <summary>
        /// QR định danh thùng được kho/sản xuất chấp nhận: QR FVN v3 hợp lệ (FvnLabelCodec). Alias cũ chỉ còn được đọc tạm thời
        /// qua QrKindRegistry cho tới đợt cutover SQL. SQL vẫn là nơi cưỡng chế cuối cùng: QR phải trùng chính xác QrPayload của một thùng SEALED.
        /// </summary>
        public static bool IsHandlingUnitQr(string raw)
        {
            string text = (raw ?? string.Empty).Trim();
            if (text.Length == 0 || text.Length > MaxQrLength) return false;
            if (PCTP.Shared.Labels.FvnLabelCodec.IsReference(text)) return true;
            // QR FVN v3 mang đủ LOT/Qty/Uom trong contents[]: chỉ cần giải mã hợp lệ, không ép về khuôn lot|stt.
            if (text.StartsWith(PCTP.Shared.Labels.FvnLabelCodec.Prefix, StringComparison.OrdinalIgnoreCase) ||
                text.StartsWith(PCTP.Shared.Labels.FvnLabelCodec.CompactComponentPrefix, StringComparison.OrdinalIgnoreCase))
            {
                PCTP.Shared.Labels.FvnLabelSnapshot v3; string v3Error;
                return PCTP.Shared.QrKindRegistry.TryDecodeFvn(text, out v3, out v3Error);
            }
            var kind = PCTP.Shared.QrKindRegistry.Classify(text);
            if (kind == PCTP.Shared.QrKind.Unknown || kind == PCTP.Shared.QrKind.PalletOrProcess) return false;
            if (kind == PCTP.Shared.QrKind.Component)
                return PCTP.Modules.NhapKho.ComponentReceiving.ComponentLabelQr.TryParse(text, true, out _, out _, out _);
            if (kind == PCTP.Shared.QrKind.FinishedGood)
                return PCTP.Shared.QrKindRegistry.TryParseHandlingUnitQr(text, out _, out _, out _);
            PCTP.Shared.QrKind k; string lot; int tem;
            return PCTP.Shared.QrKindRegistry.TryParseTem(text, out k, out lot, out tem) && tem > 0;
        }

        public static string QrFormatHint
        {
            get
            {
                return PCTP.Shared.QrKindRegistry.FormatHintV3(null);
            }
        }

        /// <summary>
        /// Số lượng ghi cho một lần quét thùng: tối đa = min(còn thiếu của dòng, còn lại của thùng).
        /// <paramref name="requested"/> null = lấy tối đa; có giá trị thì phải &gt; 0 và không vượt tối đa.
        /// </summary>
        public static decimal PlanScanQuantity(decimal lineRemaining, decimal cartonQty, decimal? requested)
        {
            if (lineRemaining <= 0M)
                throw new InvalidOperationException("Dòng chứng từ đã ghi đủ số lượng dự kiến.");
            if (cartonQty <= 0M)
                throw new InvalidOperationException("Thùng không còn số lượng có thể ghi nhận tại khu vực nguồn.");
            decimal max = Math.Min(lineRemaining, cartonQty);
            if (!requested.HasValue) return max;
            if (requested.Value <= 0M)
                throw new InvalidOperationException("Số lượng nhập tay phải lớn hơn 0 (để trống = ghi tối đa).");
            if (requested.Value > max)
                throw new InvalidOperationException("Số lượng nhập tay " + requested.Value.ToString("N3") +
                    " vượt mức tối đa cho thùng này (" + max.ToString("N3") + ").");
            return requested.Value;
        }

        /// <summary>Dòng chưa đủ số lượng mà chưa có ghi chú giao bù thì chưa được in.</summary>
        public static bool NeedsShortageNote(decimal planned, decimal posted, string note)
        {
            return posted < planned && string.IsNullOrWhiteSpace(note);
        }

        /// <summary>
        /// Lý do KHÔNG cho in, hoặc null nếu được in: (1) chưa có thao tác nào được ghi nhận trên phần mềm;
        /// (2) còn dòng chưa đủ mà chưa có ghi chú giao bù. Khớp đúng hai điều kiện của usp_FVN_WhVoucher_GetPrint.
        /// </summary>
        public static string PrintBlockReason(int postingCount, IEnumerable<WarehouseVoucherLineState> lines)
        {
            if (postingCount <= 0)
                return "Chưa ghi nhận thao tác xuất / trả nào trên phần mềm nên chưa được in chứng từ.";
            if (lines != null)
                foreach (WarehouseVoucherLineState l in lines)
                    if (l != null && NeedsShortageNote(l.PlannedQty, l.PostedQty, l.ShortageNote))
                        return "Còn dòng chưa đủ số lượng nhưng chưa có ghi chú giao bù. Nhập ghi chú trước khi in.";
            return null;
        }
    }
}
