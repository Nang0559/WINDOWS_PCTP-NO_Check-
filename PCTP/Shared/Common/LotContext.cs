using System;

namespace PCTP.Common
{
    /// <summary>
    /// Ngữ cảnh LOT (Site + LotType + các layout đã publish) đi cùng luồng quét / FIFO / ghép lot,
    /// thay cho việc mỗi nơi tự cắt chuỗi LOT theo offset cứng.
    ///
    /// Quy tắc chuyển tiếp:
    /// - Chuỗi mà catalog nhận ra (theo độ dài + cấu trúc layout) → đọc hoàn toàn theo layout.
    /// - Chuỗi catalog không nhận ra, hoặc context không có layout (DB chưa có migration 163) → hành vi V1 cũ
    ///   của <see cref="LotCodeHelper"/>, trừ Gear: nếu layout hiệu lực KHÔNG đặt Gear ở vị trí V1 thì trả rỗng,
    ///   không đoán offset.
    /// </summary>
    public sealed class LotContext
    {
        private const int V1GearIndex = 12; // chỉ dùng để nhận biết layout "hình V1"

        private readonly LotNoLayoutCatalog _catalog;

        public LotContext(string siteCode, string lotType, LotNoLayoutCatalog catalog)
        {
            SiteCode = (siteCode ?? string.Empty).Trim();
            LotType = string.IsNullOrWhiteSpace(lotType) ? "FG" : lotType.Trim().ToUpperInvariant();
            _catalog = catalog;
        }

        /// <summary>Context không có layout: mọi phương thức trả đúng kết quả của API V1 cũ.</summary>
        public static LotContext V1Compat(string siteCode = null, string lotType = "FG")
        {
            return new LotContext(siteCode, lotType, null);
        }

        public string SiteCode { get; private set; }
        public string LotType { get; private set; }
        public bool IsLayoutAware { get { return _catalog != null && _catalog.Count > 0; } }
        public LotNoLayoutCatalog Catalog { get { return _catalog; } }

        public LotScanResolution ResolveScan(string scan)
        {
            if (!IsLayoutAware) return LotScanResolution.Fail("Context không có layout LOT.", false);
            return _catalog.Resolve(scan);
        }

        /// <summary>
        /// LOT thuần (đã bỏ counter+quantity của tem) từ chuỗi quét. Thay cho
        /// <c>LotCodeHelper.StripCounterAndQty(x)</c> — hàm cũ coi mọi chuỗi dài hơn 20 là có hậu tố 8 ký tự
        /// nên cắt sai LOT V2 dài hơn 20 ký tự.
        /// </summary>
        public string ToLotKey(string scan)
        {
            if (string.IsNullOrWhiteSpace(scan)) return scan;
            LotScanResolution r = ResolveScan(scan);
            if (r.Success) return r.LotNo;
            string t = scan.Trim();
            return t.Length >= LotCodeHelper.LEN_HEAD_FIXED ? LotCodeHelper.StripCounterAndQty(t) : t;
        }

        /// <summary>true nếu chuỗi (LOT trần hoặc có hậu tố tem) được layout nhận ra là LOT đầy đủ.</summary>
        public bool IsFullLot(string scan)
        {
            if (string.IsNullOrWhiteSpace(scan)) return false;
            if (ResolveScan(scan).Success) return true;
            // Không nhận ra: giữ quy tắc phân nhánh V1 (từ 20 ký tự trở lên coi là LOT đầy đủ).
            return scan.Trim().Length >= LotCodeHelper.LEN_HEAD_FIXED;
        }

        /// <summary>Gear của LOT đầy đủ / chuỗi tem. Thay cho <c>LotCodeHelper.GetGearPart(x)</c>.</summary>
        public string GearOfFullLot(string scan)
        {
            if (string.IsNullOrWhiteSpace(scan)) return string.Empty;
            LotScanResolution r = ResolveScan(scan);
            if (r.Success) return r.GearCode ?? string.Empty;
            if (HasNonV1Layout(scan)) return string.Empty;
            return LotCodeHelper.GetGearPart(scan.Trim());
        }

        /// <summary>
        /// Gear của LOT đầy đủ hoặc khóa LOT ngắn (cả khóa 13 ký tự cũ). Thay cho
        /// <c>LotCodeHelper.GetGearFromKey(x)</c>.
        /// </summary>
        public string GearOfKey(string lotOrKey)
        {
            if (string.IsNullOrWhiteSpace(lotOrKey)) return string.Empty;
            if (IsLayoutAware)
            {
                string gear;
                if (_catalog.TryGetGearFromPrefix(lotOrKey, out gear)) return gear;
                if (HasNonV1Layout(lotOrKey)) return string.Empty;
            }
            return LotCodeHelper.GetGearFromKey(lotOrKey);
        }

        /// <summary>
        /// Khóa phả hệ DATE+ITEM+SHIFT+GEAR (V1 = 13 ký tự đầu). Thay cho <c>Substring(0, 13)</c>.
        /// Chuỗi quá ngắn hoặc không nhận diện được → quy tắc V1 cũ (≤13 ký tự giữ nguyên, dài hơn lấy 13 ký tự đầu).
        /// </summary>
        public string LotKeyOf(string lotOrScan)
        {
            if (string.IsNullOrEmpty(lotOrScan)) return lotOrScan;
            if (IsLayoutAware)
            {
                string key;
                if (_catalog.TryGetGenealogyKey(lotOrScan, out key)) return key;
                if (HasNonV1Layout(lotOrScan)) return lotOrScan.Trim();
            }
            return lotOrScan.Length <= LotCodeHelper.LEN_LEGACY_KEY
                ? lotOrScan
                : lotOrScan.Substring(0, LotCodeHelper.LEN_LEGACY_KEY);
        }

        // Layout hiệu lực tại ngày trong chuỗi có Gear/khóa ở vị trí khác V1 → không được dùng offset V1.
        private bool HasNonV1Layout(string text)
        {
            if (!IsLayoutAware) return false;
            string t = (text ?? string.Empty).Trim();
            DateTime date;
            if (t.Length < 6 || !LotNoLayoutCatalog.TryParseDateCode(t.Substring(0, 6), out date)) return false;
            LotNoLayout layout = _catalog.LayoutForDate(date);
            if (layout == null) return false;
            int position = 0;
            foreach (LotNoLayoutSegment s in System.Linq.Enumerable.OrderBy(layout.Segments, x => x.SequenceNo))
            {
                if (string.Equals(s.SegmentCode, "GEAR", StringComparison.OrdinalIgnoreCase))
                    return position != V1GearIndex;
                position += s.Length;
            }
            return true;
        }
    }
}