using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Security.Cryptography;
using System.Text;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Khóa idempotency TẤT ĐỊNH cho chứng từ HU của luồng giao hàng: cùng phiên giao + dòng giao + thùng nguồn + phần tách
    /// thì cùng khóa gốc, nên bấm lặp / thử lại không tạo chứng từ thứ hai song song (thay Guid.NewGuid()).
    /// Hậu tố lần thử (-R1, -R2...) do HandlingUnitOperationService.ResolveAttemptKey cấp sau khi hủy bản nháp dở.
    /// </summary>
    public static class FgDeliveryKeys
    {
        /// <summary>Mỗi phần tách là một từ điển LOT -> số lượng (HU nhiều LOT tách theo từng LOT). Thứ tự LOT trong một phần không ảnh hưởng khóa.</summary>
        public static string Split(Guid sessionId, long lineId, string sourceQr, IEnumerable<IDictionary<long, decimal>> parts)
        {
            string text = string.Join(";", (parts ?? Enumerable.Empty<IDictionary<long, decimal>>())
                .Select(part => string.Join(",", part.OrderBy(x => x.Key)
                    .Select(x => x.Key.ToString(CultureInfo.InvariantCulture) + "=" + x.Value.ToString("0.######", CultureInfo.InvariantCulture)))));
            return "FGDLV-SPLIT-" + Hash(sessionId.ToString("N"), lineId.ToString(CultureInfo.InvariantCulture), (sourceQr ?? string.Empty).Trim(), text);
        }

        /// <summary>Thứ tự thùng nguồn không ảnh hưởng khóa.</summary>
        public static string Merge(Guid sessionId, long lineId, IEnumerable<string> sourceQrs)
        {
            string sources = string.Join(";", (sourceQrs ?? Enumerable.Empty<string>()).Select(q => (q ?? string.Empty).Trim())
                .OrderBy(q => q, StringComparer.Ordinal));
            return "FGDLV-MERGE-" + Hash(sessionId.ToString("N"), lineId.ToString(CultureInfo.InvariantCulture), sources);
        }

        /// <summary>Khóa của lần thử thứ <paramref name="attempt"/> (0 = lần đầu). Giữ dưới 180 ký tự của cột IdempotencyKey.</summary>
        public static string WithAttempt(string baseKey, int attempt)
        {
            if (string.IsNullOrWhiteSpace(baseKey)) throw new ArgumentException("Thiếu khóa gốc.", nameof(baseKey));
            if (attempt < 0) throw new ArgumentOutOfRangeException(nameof(attempt));
            return attempt == 0 ? baseKey : baseKey + "-R" + attempt.ToString(CultureInfo.InvariantCulture);
        }

        private static string Hash(params string[] parts)
        {
            using (var sha = SHA256.Create())
            {
                byte[] bytes = sha.ComputeHash(Encoding.UTF8.GetBytes(string.Join("|", parts)));
                var sb = new StringBuilder(32);
                for (int i = 0; i < 16; i++) sb.Append(bytes[i].ToString("x2", CultureInfo.InvariantCulture));
                return sb.ToString();
            }
        }
    }
}
