using System;
using System.Collections.Generic;
using System.Globalization;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Một phần của chuỗi ghép: LOT và số lượng lấy từ LOT đó.</summary>
    public sealed class MergeLotToken
    {
        public string Lot { get; set; }
        public int Qty { get; set; }
    }

    /// <summary>
    /// Quy tắc thuần (không SQL, không giao diện) cho TEM GHÉP LOT của Giao hàng. Chuỗi ghép có dạng "LOT-SL,LOT-SL,..." đúng như
    /// dbo.usp_FVN_Report_MergeLotLabel (migration 171) đọc. Kiểm TRƯỚC khi ghi chứng từ ghép / tách thùng thật, để một dòng lỗi
    /// không để lại chứng từ đã ghi mà không in được tem.
    /// </summary>
    public static class MergeLotChainRules
    {
        public const int MinLots = 2;
        public const int MaxTokenLength = 100;     // #Tok.Token nvarchar(100)
        public const int MaxChainLength = 600;     // FVN_GhepLotPrintLineType.LotChain / ItemLotCode nvarchar(600)
        public const int MaxQrLength = 256;        // QRCODE nvarchar(256): dài hơn sẽ bị cắt cụt và QR sai

        /// <summary>Tách "LOT-SL,LOT-SL"; SL là phần sau dấu '-' cuối cùng của mỗi mục (cùng cách proc in tem tách).</summary>
        public static IList<MergeLotToken> Parse(string chain)
        {
            var tokens = new List<MergeLotToken>();
            foreach (string raw in (chain ?? string.Empty).Split(','))
            {
                string token = raw.Trim();
                if (token.Length == 0) continue;
                int dash = token.LastIndexOf('-');
                int qty;
                if (dash <= 0 || dash == token.Length - 1
                    || !int.TryParse(token.Substring(dash + 1).Trim(), NumberStyles.None, CultureInfo.InvariantCulture, out qty) || qty <= 0)
                    throw new FormatException("LOT ghép phải có dạng LOT-SL với SL là số nguyên dương: '" + token + "'.");
                if (token.Length > MaxTokenLength)
                    throw new FormatException("Mục '" + token + "' dài " + token.Length + " ký tự, vượt giới hạn " + MaxTokenLength + ".");
                tokens.Add(new MergeLotToken { Lot = token.Substring(0, dash).Trim(), Qty = qty });
            }
            return tokens;
        }

        /// <summary>Kiểm một dòng ghép (mã hàng + chuỗi LOT) có in được tem hay không; ném lỗi tiếng Việt nếu không.</summary>
        public static IList<MergeLotToken> Validate(string partNo, string chain)
        {
            string part = (partNo ?? string.Empty).Trim();
            string text = (chain ?? string.Empty).Trim();
            if (part.Length == 0) throw new InvalidOperationException("Dòng ghép LOT thiếu mã hàng.");
            IList<MergeLotToken> tokens = Parse(text);
            if (tokens.Count < MinLots)
                throw new InvalidOperationException(part + ": phải ghép từ " + MinLots + " LOT trở lên (chuỗi '" + text + "').");

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (MergeLotToken t in tokens)
                if (!seen.Add(t.Lot))
                    throw new InvalidOperationException(part + ": LOT " + t.Lot + " xuất hiện nhiều lần trong một tem ghép.");

            if (text.Length > MaxChainLength)
                throw new InvalidOperationException(part + ": chuỗi LOT ghép dài " + text.Length + " ký tự, vượt giới hạn " + MaxChainLength + ". Giảm số LOT.");

            long total = 0;
            foreach (MergeLotToken t in tokens) total += t.Qty;
            // QR tem = LOT-chuỗi:MÃ:dd/MM/yy:TỔNG SL (đúng định dạng usp_FVN_Report_MergeLotLabel).
            int qrLength = text.Length + 1 + part.Length + 1 + 8 + 1 + total.ToString(CultureInfo.InvariantCulture).Length;
            if (qrLength > MaxQrLength)
                throw new InvalidOperationException(part + ": chuỗi QR của tem ghép dài " + qrLength + " ký tự, vượt giới hạn " + MaxQrLength + ". Giảm số LOT.");
            return tokens;
        }

        /// <summary>
        /// Hàng YMVN: mọi LOT của một tem ghép phải cùng Gear (luồng ghép tự động cũng cấp phát riêng theo từng Gear).
        /// <paramref name="gearOf"/> trả ký tự Gear của LOT (LotNoLayoutAmbient.GetGearCode). Trả mã Gear 0..9 chung.
        /// </summary>
        public static int CommonGear(string partNo, IEnumerable<MergeLotToken> tokens, Func<string, string> gearOf)
        {
            if (gearOf == null) throw new ArgumentNullException("gearOf");
            int? common = null;
            string firstLot = null;
            foreach (MergeLotToken t in tokens)
            {
                string part = (gearOf(t.Lot) ?? string.Empty).Trim();
                if (part.Length != 1 || !char.IsDigit(part[0]))
                    throw new InvalidOperationException("LOT YMVN " + t.Lot + " không có ký tự Gear hợp lệ.");
                int code = part[0] - '0';
                if (common == null) { common = code; firstLot = t.Lot; }
                else if (common.Value != code)
                    throw new InvalidOperationException((partNo ?? string.Empty).Trim() + " (YMVN): các LOT ghép phải cùng Gear. LOT "
                        + firstLot + " có Gear " + common.Value + ", LOT " + t.Lot + " có Gear " + code + ".");
            }
            if (common == null) throw new InvalidOperationException("Chuỗi LOT ghép rỗng.");
            return common.Value;
        }
    }
}
