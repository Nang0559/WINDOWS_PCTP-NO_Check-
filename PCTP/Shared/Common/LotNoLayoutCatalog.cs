using System;
using System.Collections.Generic;
using System.Linq;

namespace PCTP.Common
{
    public enum LotScanKind
    {
        /// <summary>Không khớp layout nào trong catalog.</summary>
        Unresolved = 0,
        /// <summary>Chuỗi quét chính là LOT (độ dài đúng bằng tổng segment của layout).</summary>
        BareLot = 1,
        /// <summary>Chuỗi quét là LOT + counter(4) + quantity(4) của tem/pallet.</summary>
        WithLabelSuffix = 2
    }

    /// <summary>Kết quả tách một chuỗi quét thành LOT + hậu tố tem, dựa trên layout đã publish.</summary>
    public sealed class LotScanResolution
    {
        public bool Success { get; private set; }
        public LotScanKind Kind { get; private set; }
        public LotNoLayout Layout { get; private set; }
        public LotNoParts Parts { get; private set; }
        public string LotNo { get; private set; }
        public string Counter { get; private set; }
        public string Quantity { get; private set; }
        /// <summary>true = nhiều layout cùng khớp và không có cách chọn tất định (cần tra LayoutId đã lưu trên LOT).</summary>
        public bool Ambiguous { get; private set; }
        public string Error { get; private set; }
        public string GearCode { get { return Parts == null ? string.Empty : Parts.GearCode; } }

        internal static LotScanResolution Ok(LotNoLayout layout, LotNoParts parts, LotScanKind kind,
            string counter, string quantity)
        {
            return new LotScanResolution
            {
                Success = true,
                Kind = kind,
                Layout = layout,
                Parts = parts,
                LotNo = parts.LotNo,
                Counter = counter ?? string.Empty,
                Quantity = quantity ?? string.Empty
            };
        }

        internal static LotScanResolution Fail(string error, bool ambiguous)
        {
            return new LotScanResolution
            {
                Success = false,
                Kind = LotScanKind.Unresolved,
                Ambiguous = ambiguous,
                Error = error,
                LotNo = string.Empty,
                Counter = string.Empty,
                Quantity = string.Empty
            };
        }
    }

    /// <summary>Nguồn nạp các layout (PUBLISHED + RETIRED) của một Site + LotType. SQL ở production, giả lập ở test.</summary>
    public interface ILotLayoutSource
    {
        IList<LotNoLayout> Load(string siteCode, string lotType);
    }

    /// <summary>
    /// Tập layout GENERATED của một Site + LotType. Chọn layout theo NGÀY SẢN XUẤT lấy từ segment DATE
    /// (luôn đứng đầu, 6 ký tự — bất biến của layout GENERATED), giống quy tắc Site + LotType + EffectiveFrom
    /// của MES.ufn_FVN_LotNoLayout_Resolve. Mọi vị trí/độ dài đều đọc từ segment, không có offset cứng.
    /// </summary>
    public sealed class LotNoLayoutCatalog
    {
        private const int LabelSuffixLength = 8; // counter(4) + quantity(4), độc lập với độ dài LOT
        private const int DateLength = 6;

        private sealed class Placement
        {
            public string Code;
            public int Start;
            public int Length;
        }

        private readonly List<LotNoLayout> _layouts;

        public LotNoLayoutCatalog(IEnumerable<LotNoLayout> layouts)
        {
            _layouts = new List<LotNoLayout>();
            if (layouts == null) return;
            foreach (LotNoLayout layout in layouts)
            {
                if (layout == null || layout.IsExternal) continue; // LOT ngoài là chuỗi mờ, không tách được
                if (string.Equals(layout.Status, "DRAFT", StringComparison.OrdinalIgnoreCase)) continue; // DRAFT không rời MES
                if (!layout.WasEverEffective) continue; // RETIRED trước hiệu lực: chưa từng sinh LOT, SQL resolver cũng bỏ qua
                try { layout.Validate(); }
                catch (InvalidOperationException) { continue; }
                _layouts.Add(layout);
            }
            _layouts = _layouts.OrderByDescending(x => x.EffectiveFrom.Date)
                               .ThenByDescending(x => x.VersionNo).ToList();
        }

        public int Count { get { return _layouts.Count; } }

        public IList<LotNoLayout> Layouts { get { return _layouts.AsReadOnly(); } }

        /// <summary>YYMMDD → ngày (năm 2000+YY). Không dùng pivot 2 chữ số của .NET để LOT năm 2030+ không bị hiểu là 19xx.</summary>
        public static bool TryParseDateCode(string text, out DateTime date)
        {
            date = default(DateTime);
            if (text == null || text.Length != DateLength) return false;
            foreach (char c in text) if (c < '0' || c > '9') return false;
            int yy = (text[0] - '0') * 10 + (text[1] - '0');
            int mm = (text[2] - '0') * 10 + (text[3] - '0');
            int dd = (text[4] - '0') * 10 + (text[5] - '0');
            if (mm < 1 || mm > 12 || dd < 1) return false;
            if (dd > DateTime.DaysInMonth(2000 + yy, mm)) return false;
            date = new DateTime(2000 + yy, mm, dd);
            return true;
        }

        /// <summary>Layout có hiệu lực tại ngày sản xuất; null nếu không có (không fallback sang layout mới nhất).</summary>
        public LotNoLayout LayoutForDate(DateTime productionDate)
        {
            return _layouts.FirstOrDefault(x => x.EffectiveFrom.Date <= productionDate.Date);
        }

        public static int TotalLength(LotNoLayout layout)
        {
            return layout.Segments.Sum(x => x.Length);
        }

        /// <summary>
        /// True when a short scan is an exact prefix ending at a complete configured segment boundary
        /// and already includes GEAR. It deliberately does not accept a partial segment or a suffix after
        /// the complete LOT; SQL later compares this key against each candidate MaterialLot's LayoutId.
        /// </summary>
        public bool IsCompleteSegmentPrefix(string prefix)
        {
            string text = (prefix ?? string.Empty).Trim();
            if (text.Length <= 0 || text.Length < DateLength) return false;

            DateTime productionDate;
            if (!TryParseDateCode(text.Substring(0, DateLength), out productionDate)) return false;

            foreach (LotNoLayout layout in _layouts)
            {
                if (layout.EffectiveFrom.Date > productionDate.Date) continue;

                int total = TotalLength(layout);
                if (text.Length >= total) continue;

                List<Placement> placements = Place(layout);
                Placement gear = placements.FirstOrDefault(
                    x => string.Equals(x.Code, "GEAR", StringComparison.OrdinalIgnoreCase));
                if (gear == null || text.Length < gear.Start + gear.Length) continue;

                int position = 0;
                foreach (Placement placement in placements)
                {
                    position += placement.Length;
                    if (position == text.Length) return true;
                    if (position > text.Length) break;
                }
            }
            return false;
        }

        private static List<Placement> Place(LotNoLayout layout)
        {
            var result = new List<Placement>();
            int position = 0;
            foreach (LotNoLayoutSegment s in layout.Segments.OrderBy(x => x.SequenceNo))
            {
                result.Add(new Placement { Code = s.SegmentCode, Start = position, Length = s.Length });
                position += s.Length;
            }
            return result;
        }

        private LotNoLayout LayoutOfPrefix(string text)
        {
            DateTime date;
            if (text == null || text.Length < DateLength) return null;
            if (!TryParseDateCode(text.Substring(0, DateLength), out date)) return null;
            return LayoutForDate(date);
        }

        /// <summary>
        /// Đọc Gear từ chuỗi LOT hoặc khóa LOT ngắn (chỉ cần đủ dài tới hết segment GEAR) theo layout hiệu lực
        /// tại ngày trong DATE. V1 cho kết quả giống ký tự thứ 13; đổi vị trí Gear chỉ cần đổi layout.
        /// </summary>
        public bool TryGetGearFromPrefix(string lotOrKey, out string gear)
        {
            gear = string.Empty;
            string text = (lotOrKey ?? string.Empty).Trim();
            LotNoLayout layout = LayoutOfPrefix(text);
            if (layout == null) return false;
            Placement p = Place(layout).FirstOrDefault(
                x => string.Equals(x.Code, "GEAR", StringComparison.OrdinalIgnoreCase));
            if (p == null || text.Length < p.Start + p.Length) return false;
            gear = text.Substring(p.Start, p.Length);
            return true;
        }

        /// <summary>DATE + ITEM + SHIFT + GEAR theo tên segment (V1 = khóa 13 ký tự cũ). Rỗng nếu không xác định được.</summary>
        public bool TryGetGenealogyKey(string lotOrKey, out string key)
        {
            key = string.Empty;
            string text = (lotOrKey ?? string.Empty).Trim();
            LotNoLayout layout = LayoutOfPrefix(text);
            if (layout == null) return false;
            List<Placement> placed = Place(layout);
            string[] names = { "DATE", "ITEM", "SHIFT", "GEAR" };
            var sb = new System.Text.StringBuilder();
            foreach (string name in names)
            {
                Placement p = placed.FirstOrDefault(x => string.Equals(x.Code, name, StringComparison.OrdinalIgnoreCase));
                if (p == null || text.Length < p.Start + p.Length) return false;
                sb.Append(text.Substring(p.Start, p.Length));
            }
            key = sb.ToString();
            return true;
        }

        /// <summary>
        /// Tách chuỗi quét thành LOT (+ counter/quantity nếu là tem). Quy tắc tất định:
        /// 1) mọi layout GENERATED mà độ dài chuỗi == tổng segment (LOT trần) hoặc == tổng + 8 và 8 ký tự cuối là số (tem);
        /// 2) một layout khớp duy nhất → dùng; nhiều layout khớp → chọn layout hiệu lực tại ngày trong DATE;
        /// 3) vẫn không chọn được → Ambiguous, KHÔNG đoán.
        /// </summary>
        public LotScanResolution Resolve(string scan)
        {
            string text = (scan ?? string.Empty).Trim();
            if (text.Length == 0) return LotScanResolution.Fail("Chuỗi quét rỗng.", false);
            if (_layouts.Count == 0) return LotScanResolution.Fail("Chưa có layout LOT để đối chiếu.", false);

            var matches = new List<LotScanResolution>();
            foreach (LotNoLayout layout in _layouts)
            {
                int total = TotalLength(layout);
                string candidate = null, counter = null, quantity = null;
                LotScanKind kind = LotScanKind.Unresolved;

                if (text.Length == total)
                {
                    candidate = text;
                    kind = LotScanKind.BareLot;
                }
                else if (text.Length == total + LabelSuffixLength && IsDigits(text, total, LabelSuffixLength))
                {
                    candidate = text.Substring(0, total);
                    counter = text.Substring(total, 4);
                    quantity = text.Substring(total + 4, 4);
                    kind = LotScanKind.WithLabelSuffix;
                }
                if (candidate == null) continue;

                LotNoParts parts;
                string error;
                if (!LotNoLayoutReader.TryRead(layout, candidate, out parts, out error)) continue;
                matches.Add(LotScanResolution.Ok(layout, parts, kind, counter, quantity));
            }

            if (matches.Count == 0)
                return LotScanResolution.Fail("Chuỗi không khớp độ dài/cấu trúc của layout LOT nào.", false);
            if (matches.Count == 1) return matches[0];

            LotNoLayout byDate = LayoutOfPrefix(text);
            if (byDate != null)
            {
                LotScanResolution chosen = matches.FirstOrDefault(x => x.Layout.LayoutId == byDate.LayoutId);
                if (chosen != null) return chosen;
            }
            return LotScanResolution.Fail(
                "Nhiều layout LOT cùng khớp chuỗi này; cần dùng LayoutId đã lưu trên LOT.", true);
        }

        private static bool IsDigits(string text, int start, int length)
        {
            for (int i = start; i < start + length; i++)
                if (text[i] < '0' || text[i] > '9') return false;
            return true;
        }
    }
}