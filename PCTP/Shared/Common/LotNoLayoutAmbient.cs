using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Threading;

namespace PCTP.Common
{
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
