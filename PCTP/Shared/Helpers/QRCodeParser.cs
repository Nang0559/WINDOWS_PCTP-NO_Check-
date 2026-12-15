using PCTP.Shared.Models;
using PCTP.Common;
using System;
using System.Globalization;


namespace PCTP.Shared.Helpers
{
    
    public class QRCodeParser
    {
        public static QRCodeInfo ParseQRCode(string qrText)
        {
            if (string.IsNullOrWhiteSpace(qrText))
                throw new FormatException("QR Code rỗng.");

            var parts = qrText.Split(':');
            ValidateRequiredFields(parts);

            // ── Tem thùng: 4 parts ─────────────────────────────────
            if (parts.Length == 4)
            {
                return new QRCodeInfo
                {
                    LotNo = NormalizePrintedLotToken(parts[0].Trim()),
                    RawLotNoSL = parts[0].Trim(),
                    RawLotNo = NormalizePrintedLotToken(parts[0].Trim()),
                    ItemCode = parts[1].Trim(),
                    NgaySX = ValidateManufacturingDate(parts[2].Trim()),
                    Quantity = ParsePositiveQuantity(parts[3].Trim()),
                    IsTongPhieu = false,
                    WarehouseCode = parts[0].Trim(),
                    Unit = "",
                    RawQr = qrText
                };
            }

            // ── Tem tổng: 6 parts ──────────────────────────────────
            if (parts.Length == 6)
            {
                return new QRCodeInfo
                {
                    LotNo = NormalizePrintedLotToken(parts[0].Trim()),
                    RawLotNoSL = parts[0].Trim(),
                    RawLotNo = NormalizePrintedLotToken(parts[0].Trim()),
                    ItemCode = parts[1].Trim(),
                    NgaySX = ValidateManufacturingDate(parts[2].Trim()),
                    Quantity = ParsePositiveQuantity(parts[3].Trim()),
                    SoPhieuTong = parts[4].Trim(),
                    MaPhieu = parts[5].Trim(),
                    IsTongPhieu = true,
                    WarehouseCode = parts[0].Trim(),
                    Unit = parts[4].Trim(),
                    RawQr = qrText
                };
            }

            throw new FormatException(
                $"QR Code không hợp lệ: cần 4 hoặc 6 phần, nhận được {parts.Length} phần.\nNội dung: {qrText}");
        }
        private static void ValidateRequiredFields(string[] parts)
        {
            if (parts.Length != 4 && parts.Length != 6)
                throw new FormatException(
                    $"QR Code không hợp lệ: cần 4 hoặc 6 phần, nhận được {parts.Length} phần.");

            for (int i = 0; i < parts.Length; i++)
            {
                if (string.IsNullOrWhiteSpace(parts[i]))
                    throw new FormatException($"QR field {i + 1} không được để trống.");
            }
        }

        /// <summary>
        /// Giữ token in trên tem để audit; LotNo luôn là khóa LOT kho đã chuẩn hóa.
        /// Ưu tiên layout đã publish của Site hiện hành. Chỉ dùng quy tắc V1 khi chưa có catalog,
        /// không fallback sang cắt 20 ký tự nếu catalog đã tồn tại nhưng không nhận diện được token.
        /// </summary>
        private static string NormalizePrintedLotToken(string rawToken)
        {
            if (string.IsNullOrWhiteSpace(rawToken))
                throw new FormatException("LOT trên QR không được để trống.");

            string token = rawToken.Trim();
            if (LotNoLayoutAmbient.IsKnownExternalLot(token))
                return token;

            LotScanResolution resolved;
            if (LotNoLayoutAmbient.TryResolve(token, out resolved))
                return resolved.LotNo;

            LotNoLayoutCatalog catalog = LotNoLayoutAmbient.Current;
            if (catalog != null && catalog.Count > 0)
                throw new FormatException("LOT QR không khớp Layout đang hiệu lực của Site: " + token);

            // Tương thích các wire format V1 đã được kiểm thử:
            // - Tem sản xuất/tem nhận kho: LOT20 + counter(4) + quantity(4) = 28.
            // - Tem khách cũ: LOT20 + sequence(4) = 24; SL nằm ở field QR riêng.
            // Chỉ chấp nhận hai dạng legacy đã biết khi chưa có catalog. Khi catalog tồn tại,
            // nhánh fail-closed ở trên luôn có quyền ưu tiên và không cắt theo độ dài.
            if (token.Length == 28 && IsDigits(token))
                return token.Substring(0, 20);
            if (token.Length == 24 && IsDigits(token))
                return token.Substring(0, 20);
            if (token.Length == 20)
                return token;

            throw new FormatException(
                "Không thể chuẩn hóa LOT QR khi chưa có Layout. LOT V1 phải là 20 ký tự hoặc tem V1 28 ký tự.");
        }

        private static bool IsDigits(string value)
        {
            if (string.IsNullOrEmpty(value)) return false;
            for (int i = 0; i < value.Length; i++)
                if (value[i] < '0' || value[i] > '9') return false;
            return true;
        }

        private static int ParsePositiveQuantity(string value)
        {
            if (!int.TryParse(value, NumberStyles.None, CultureInfo.InvariantCulture, out int quantity) ||
                quantity <= 0)
                throw new FormatException("Số lượng QR phải là số nguyên dương.");
            return quantity;
        }

        private static string ValidateManufacturingDate(string value)
        {
            if (!DateTime.TryParseExact(
                    value,
                    new[] { "dd/MM/yyyy", "d/M/yyyy", "dd/M/yyyy", "d/MM/yyyy" },
                    CultureInfo.InvariantCulture,
                    DateTimeStyles.None,
                    out _))
                throw new FormatException("Ngày sản xuất QR không hợp lệ; định dạng yêu cầu dd/MM/yyyy.");
            return value;
        }

        /// <summary>
        /// QR riêng cho tem TÁCH LOT: "LOT+SLTEMFCC:ITEM:NGAYSX:SLTEMFCC" (4 phần).
        /// Quirk: SLTEMFCC bị in dính vào cuối LOT (không tách dấu ':'), nên phải
        /// xác nhận hậu tố số lượng từ field 4; không suy luận theo độ dài LOT.
        /// </summary>
        public static TachLotQrInfo ParseTachLotQr(string qrText)
        {
            if (string.IsNullOrWhiteSpace(qrText))
                throw new FormatException("QR Code rỗng.");

            var parts = qrText.Split(':');
            if (parts.Length != 4)
                throw new FormatException(
                    $"QR Code TÁCH LOT không đúng định dạng: cần 4 phần, nhận được {parts.Length} phần.\nNội dung: {qrText}");

            string rawLotToken = parts[0].Trim();
            string itemCode = parts[1].Trim();
            string ngaySx = parts[2].Trim();
            string slTemRaw = parts[3].Trim();

            // LOT+SL được in dính: xác định hậu tố theo chính SL của field 4.
            // Ưu tiên dạng 4 số đệm (vd 300 -> 0300); không còn nhánh giả định LOT dài 27 ký tự.
            if (!int.TryParse(slTemRaw, NumberStyles.None, CultureInfo.InvariantCulture, out int slTem) || slTem <= 0)
                throw new FormatException("Số lượng tem tách LOT phải là số nguyên dương.");

            string paddedQty = slTem.ToString("D4", CultureInfo.InvariantCulture);
            string lot;
            if (rawLotToken.Length > 4 &&
                string.Equals(rawLotToken.Substring(rawLotToken.Length - 4), paddedQty, StringComparison.Ordinal))
            {
                lot = rawLotToken.Substring(0, rawLotToken.Length - 4);
            }
            else if (rawLotToken.EndsWith(slTemRaw, StringComparison.Ordinal) &&
                     rawLotToken.Length > slTemRaw.Length)
            {
                lot = rawLotToken.Substring(0, rawLotToken.Length - slTemRaw.Length);
            }
            else
            {
                throw new FormatException("Không xác định được hậu tố số lượng trong LOT tách; từ chối cắt LOT theo độ dài đoán.");
            }

            return new TachLotQrInfo
            {
                LotNo = lot,
                ItemCode = itemCode,
                NgaySX = ngaySx,
                SlTemFccRaw = slTemRaw
            };
        }
    }

}
