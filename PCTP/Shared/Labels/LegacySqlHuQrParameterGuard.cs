using System;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Guards calls to legacy MES procedures whose @HandlingUnitQrPayload parameter
    /// is still nvarchar(120). The HU v3 codec supports longer payloads; this guard
    /// prevents SQL parameter truncation until a reviewed forward migration widens
    /// those procedure contracts.
    /// </summary>
    public static class LegacySqlHuQrParameterGuard
    {
        public const int MaxLength = 120;

        public static string RequireSupportedLength(string qrPayload, string procedureName)
        {
            if (qrPayload == null) throw new ArgumentNullException(nameof(qrPayload));
            if (qrPayload.Length > MaxLength)
            {
                throw new ArgumentException(
                    "QR thùng dài " + qrPayload.Length + " ký tự nhưng " + procedureName +
                    " chỉ nhận @HandlingUnitQrPayload nvarchar(" + MaxLength +
                    "). Dừng trước khi gọi SQL để tránh cắt QR; cần DBA triển khai patch mở rộng tham số đã được duyệt.",
                    nameof(qrPayload));
            }

            return qrPayload;
        }
    }
}
