using System;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Preserves the application contract for legacy MES operations at 120 characters.
    /// Some SQL procedure signatures may be wider after migration 377, but callers keep
    /// this cap until an explicit LabelId/reference-based operation contract is approved.
    /// Rejects longer HU v3 payloads before parameter binding instead of truncating them.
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
                    "). Dừng trước khi gọi SQL để tránh cắt QR; thao tác legacy hiện chỉ hỗ trợ tối đa 120 ký tự.",
                    nameof(qrPayload));
            }

            return qrPayload;
        }
    }
}
