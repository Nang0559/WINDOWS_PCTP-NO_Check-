using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Threading;

namespace PCTP.Common
{
    /// <summary>
    /// Tra cứu LOT có layout EXTERNAL (RAW/PACK do nhà cung cấp/linh kiện cấp) theo LotLayoutId đã lưu trên
    /// MaterialLot. LOT EXTERNAL là chuỗi mờ: không áp quy tắc 20/28 ký tự và không tách hậu tố "-N" thành số lượng.
    /// </summary>
    public interface IExternalLotLookup
    {
        bool IsExternalLot(string siteCode, string lotNo);
    }

    /// <summary>
    /// Catalog layout LOT theo Site cho cả tiến trình. Các hàm không có tham số layout của
    /// <see cref="LotCodeHelper"/> (GetSearchKey, GetFullKey, StripCounterAndQty, và qua đó
    /// LotNoHelper.GetStockTpKey) tra catalog này để nhận ra LOT dài hơn/khác 20 ký tự (ví dụ V2 có PLANT)
    /// thay vì cắt cứng 20 ký tự. Chưa cấu hình, không xác định được Site, DB chưa có migration 163, chuỗi không
    /// khớp layout nào hoặc khớp mơ hồ → trả đúng kết quả V1 cũ (không đoán).
    ///
    /// Đây là cầu nối cho tới khi từng nơi gọi truyền được LayoutId của LOT (MaterialLot.LotLayoutId);
    /// nơi nào đã có layout thì vẫn nên dùng các overload có <see cref="LotNoLayout"/>.
    /// Catalog được nạp lười (một lần cho mỗi Site) nên không phụ thuộc thứ tự khởi động/đăng nhập.
    /// </summary>
    public static class LotNoLayoutAmbient
    {
        private const string AnySite = "*";
        private static readonly TimeSpan RetryAfterFailure = TimeSpan.FromMinutes(5);

        private sealed class Entry
        {
            public LotNoLayoutCatalog Catalog;
            public DateTime FailedAtUtc;
        }

        private sealed class Holder
        {
            public LotNoLayoutCatalog Catalog;
        }

        private sealed class Scope : IDisposable
        {
            private readonly Holder _previous;
            private bool _disposed;
            public Scope(Holder previous) { _previous = previous; }
            public void Dispose()
            {
                if (_disposed) return;
                _disposed = true;
                _scoped.Value = _previous;
            }
        }

        private static readonly ConcurrentDictionary<string, Entry> _bySite =
            new ConcurrentDictionary<string, Entry>(StringComparer.OrdinalIgnoreCase);
        private static readonly AsyncLocal<Holder> _scoped = new AsyncLocal<Holder>();
        private static readonly object LoadGate = new object();
        private static volatile ILotLayoutSource _source;
        private static volatile Func<string> _siteResolver;
        private static volatile IExternalLotLookup _externalLookup;
        private static readonly ConcurrentDictionary<string, KeyValuePair<bool, DateTime>> _externalCache =
            new ConcurrentDictionary<string, KeyValuePair<bool, DateTime>>(StringComparer.Ordinal);
        private static readonly TimeSpan ExternalCacheTtl = TimeSpan.FromMinutes(10);
        private const int ExternalCacheMax = 20000;

        /// <summary>
        /// Cấu hình nạp lười: <paramref name="siteResolver"/> trả Site hiện hành mà KHÔNG được hiện hộp thoại
        /// (null nếu chưa xác định); catalog của Site đó được nạp từ <paramref name="source"/> ở lần dùng đầu tiên.
        /// </summary>
        public static void Configure(ILotLayoutSource source, Func<string> siteResolver)
        {
            _source = source;
            _siteResolver = siteResolver;
            _bySite.Clear();
        }

        /// <summary>True when runtime catalog loading was configured; a failed load must not silently trigger V1 scan fallback.</summary>
        public static bool IsSourceConfigured
        {
            get { return _source != null; }
        }

        /// <summary>Cấu hình tra cứu LOT EXTERNAL (nguồn thật là MES.FVN_MaterialLot + LotLayoutId).</summary>
        public static void ConfigureExternalLookup(IExternalLotLookup lookup)
        {
            _externalLookup = lookup;
            _externalCache.Clear();
        }

        /// <summary>
        /// true nếu <paramref name="lot"/> đúng là một LOT đã lưu với layout EXTERNAL. Chỉ tra khi chuỗi không có dạng
        /// LOT sinh V1 (chứa ký tự ngoài chữ-số hoặc độ dài khác 20/28) để không truy vấn cho mọi LOT FG/WIP; kết quả
        /// được nhớ 10 phút. Không cấu hình, lỗi tra cứu hoặc không có dữ liệu → false (giữ hành vi cũ).
        /// </summary>
        public static bool IsKnownExternalLot(string lot)
        {
            IExternalLotLookup lookup = _externalLookup;
            if (lookup == null || string.IsNullOrWhiteSpace(lot)) return false;
            string t = lot.Trim();
            if (t.Length > 120) return false;
            bool v1Shaped = (t.Length == 20 || t.Length == 28) && t.IndexOf('-') < 0;
            if (v1Shaped) return false;

            string site = null;
            Func<string> resolver = _siteResolver;
            if (resolver != null)
            {
                try { site = resolver(); } catch (Exception) { site = null; }
            }
            string key = (site ?? string.Empty) + "|" + t;
            KeyValuePair<bool, DateTime> cached;
            if (_externalCache.TryGetValue(key, out cached) && DateTime.UtcNow - cached.Value < ExternalCacheTtl)
                return cached.Key;

            bool result;
            try { result = lookup.IsExternalLot(site, t); }
            catch (Exception ex)
            {
                System.Diagnostics.Trace.TraceWarning("Không tra được LOT EXTERNAL: " + ex.Message);
                return false;
            }
            if (_externalCache.Count >= ExternalCacheMax) _externalCache.Clear();
            _externalCache[key] = new KeyValuePair<bool, DateTime>(result, DateTime.UtcNow);
            return result;
        }

        /// <summary>Xóa catalog đã nạp (gọi sau khi publish/retire layout); lần dùng kế tiếp sẽ nạp lại.</summary>
        public static void Refresh()
        {
            _bySite.Clear();
        }

        /// <summary>Cài catalog dùng cho mọi Site (test hoặc nạp thủ công).</summary>
        public static void Install(LotNoLayoutCatalog catalog)
        {
            Install(AnySite, catalog);
        }

        public static void Install(string siteCode, LotNoLayoutCatalog catalog)
        {
            string key = string.IsNullOrWhiteSpace(siteCode) ? AnySite : siteCode.Trim();
            if (catalog == null) { Entry removed; _bySite.TryRemove(key, out removed); return; }
            _bySite[key] = new Entry { Catalog = catalog };
        }

        public static void Clear()
        {
            _source = null;
            _siteResolver = null;
            _externalLookup = null;
            _externalCache.Clear();
            _bySite.Clear();
        }

        /// <summary>
        /// Cài catalog chỉ cho luồng/async-flow hiện tại (test chạy song song không ảnh hưởng nhau).
        /// Truyền null để buộc hành vi V1 trong phạm vi using.
        /// </summary>
        public static IDisposable Push(LotNoLayoutCatalog catalog)
        {
            Holder previous = _scoped.Value;
            _scoped.Value = new Holder { Catalog = catalog };
            return new Scope(previous);
        }

        /// <summary>Catalog đang hiệu lực: scope của luồng (test) → catalog của Site hiện hành → catalog "mọi Site".</summary>
        public static LotNoLayoutCatalog Current
        {
            get
            {
                Holder holder = _scoped.Value;
                if (holder != null) return holder.Catalog;

                string site = null;
                Func<string> resolver = _siteResolver;
                if (resolver != null)
                {
                    try { site = resolver(); }
                    catch (Exception) { site = null; }
                }

                if (!string.IsNullOrWhiteSpace(site))
                {
                    LotNoLayoutCatalog bySite = LoadForSite(site.Trim());
                    if (bySite != null) return bySite;
                }

                Entry any;
                return _bySite.TryGetValue(AnySite, out any) ? any.Catalog : null;
            }
        }

        private static LotNoLayoutCatalog LoadForSite(string site)
        {
            Entry entry;
            if (_bySite.TryGetValue(site, out entry))
            {
                if (entry.Catalog != null) return entry.Catalog;
                if (DateTime.UtcNow - entry.FailedAtUtc < RetryAfterFailure) return null;
            }

            ILotLayoutSource source = _source;
            if (source == null) return null;

            lock (LoadGate)
            {
                if (_bySite.TryGetValue(site, out entry))
                {
                    if (entry.Catalog != null) return entry.Catalog;
                    if (DateTime.UtcNow - entry.FailedAtUtc < RetryAfterFailure) return null;
                }
                try
                {
                    var all = new List<LotNoLayout>();
                    foreach (string type in new[] { "RAW", "WIP", "FG", "PACK" })
                    {
                        IList<LotNoLayout> loaded = source.Load(site, type);
                        if (loaded != null) all.AddRange(loaded);
                    }
                    var catalog = new LotNoLayoutCatalog(all);
                    _bySite[site] = new Entry { Catalog = catalog };
                    return catalog;
                }
                catch (Exception ex)
                {
                    System.Diagnostics.Trace.TraceWarning("Không nạp được layout LOT của Site " + site + ", dùng quy tắc V1: " + ex.Message);
                    _bySite[site] = new Entry { FailedAtUtc = DateTime.UtcNow };
                    return null;
                }
            }
        }

        /// <summary>
        /// DATE+ITEM+SHIFT+GEAR key theo layout đang publish; chỉ fallback 13 ký tự khi chưa có catalog.
        /// Không dùng offset V1 khi catalog đã có nhưng không thể giải mã chuỗi.
        /// </summary>
        public static string GetGenealogyKey(string lotOrScan)
        {
            if (string.IsNullOrWhiteSpace(lotOrScan)) return lotOrScan;
            LotNoLayoutCatalog catalog = Current;
            if (catalog != null && catalog.Count > 0)
            {
                LotScanResolution resolved = catalog.Resolve(lotOrScan);
                if (resolved.Success)
                {
                    string key;
                    if (catalog.TryGetGenealogyKey(resolved.LotNo, out key)) return key;
                    throw new FormatException("Layout LOT không đủ segment DATE/ITEM/SHIFT/GEAR để tạo khóa phả hệ.");
                }
                string dynamicKey;
                if (catalog.TryGetGenealogyKey(lotOrScan, out dynamicKey)) return dynamicKey;
                throw new FormatException("Không thể tạo khóa phả hệ theo Layout LOT hiện hành.");
            }
            string value = lotOrScan.Trim();
            return value.Length <= 13 ? value : value.Substring(0, 13);
        }

        /// <summary>Gear theo segment GEAR; fallback ký tự V1 chỉ khi chưa có catalog layout.</summary>
        public static string GetGearCode(string lotOrKey)
        {
            if (string.IsNullOrWhiteSpace(lotOrKey)) return string.Empty;
            LotNoLayoutCatalog catalog = Current;
            if (catalog != null && catalog.Count > 0)
            {
                string gear;
                if (catalog.TryGetGearFromPrefix(lotOrKey, out gear)) return gear;
                throw new FormatException("Không thể đọc Gear theo Layout LOT hiện hành.");
            }
            return LotCodeHelper.GetGearFromKey(lotOrKey.Trim());
        }

        /// <summary>true nếu catalog hiện tại nhận ra chuỗi (LOT trần hoặc tem) một cách tất định.</summary>
        public static bool TryResolve(string scan, out LotScanResolution resolution)
        {
            resolution = null;
            if (string.IsNullOrWhiteSpace(scan)) return false;
            LotNoLayoutCatalog catalog = Current;
            if (catalog == null || catalog.Count == 0) return false;
            LotScanResolution r = catalog.Resolve(scan);
            if (!r.Success) return false;
            resolution = r;
            return true;
        }
    }
}
