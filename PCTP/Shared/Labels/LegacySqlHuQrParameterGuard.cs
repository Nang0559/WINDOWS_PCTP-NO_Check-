using System;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Chặn QR dài hơn độ rộng tham số SQL trước khi bind, thay vì để ADO.NET/T-SQL cắt cụt.
    /// Yêu cầu CSDL đã chạy migration 377 và 406 (406 kiểm tra các tham số này đã là nvarchar(850)).
    /// </summary>
    public static class LegacySqlHuQrParameterGuard
    {
        public const int MaxLength = FvnLabelCodec.MaxQrLength;

        public static string RequireSupportedLength(string qrPayload, string procedureName)
        {
            if (qrPayload == null) throw new ArgumentNullException(nameof(qrPayload));
            if (qrPayload.Length > MaxLength)
            {
                throw new ArgumentException(
                    "QR thùng dài " + qrPayload.Length + " ký tự nhưng " + procedureName +
                    " chỉ nhận @HandlingUnitQrPayload nvarchar(" + MaxLength +
                    "). Dừng trước khi gọi SQL để tránh cắt QR.",
                    nameof(qrPayload));
            }

            return qrPayload;
        }
    }
}
