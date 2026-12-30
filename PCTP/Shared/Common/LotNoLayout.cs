using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;

namespace PCTP.Common
{
    public sealed class LotNoLayoutSegment
    {
        public int SequenceNo { get; set; }
        public string SegmentCode { get; set; }
        public int Length { get; set; }
        public string ValueSource { get; set; }
        public string SourceParameter { get; set; }
        public string FormatCode { get; set; }
        public bool IsRequired { get; set; }
    }

    public sealed class LotNoLayout
    {
        public long LayoutId { get; set; }
        public string SiteCode { get; set; }
        public string LotType { get; set; }
        public int VersionNo { get; set; }
        public string LayoutMode { get; set; }
        public DateTime EffectiveFrom { get; set; }
        public int MaxLotLength { get; set; }
        /// <summary>DRAFT / PUBLISHED / RETIRED. Null (layout dựng trong code/test) được coi là PUBLISHED.</summary>
        public string Status { get; set; }
        /// <summary>Thời điểm RETIRE (UTC) nếu có; dùng để biết layout đã từng có hiệu lực hay chưa.</summary>
        public DateTime? RetiredAtUtc { get; set; }
        public IList<LotNoLayoutSegment> Segments { get; set; } = new List<LotNoLayoutSegment>();

        public bool IsRetired
        {
            get { return string.Equals(Status, "RETIRED", StringComparison.OrdinalIgnoreCase); }
        }

        /// <summary>
        /// false khi layout bị RETIRE trước ngày EffectiveFrom: nó chưa bao giờ sinh/nhận LOT nào, nên tra theo ngày
        /// không được chọn nó (SQL resolver chỉ nhìn PUBLISHED nên cũng không bao giờ chọn nó). Gate retire ở SQL cấm
        /// retire layout đang hiệu lực, vì vậy mọi layout RETIRED còn lại đều từng có hiệu lực.
        /// </summary>
        public bool WasEverEffective
        {
            get
            {
                if (!IsRetired || !RetiredAtUtc.HasValue) return true;
                return RetiredAtUtc.Value.Date >= EffectiveFrom.Date;
            }
        }

        public bool IsExternal
        {
            get { return string.Equals(LayoutMode, "EXTERNAL", StringComparison.OrdinalIgnoreCase); }
        }

        public void Validate()
        {
            if (LayoutId <= 0) throw new InvalidOperationException("LayoutId phải lớn hơn 0.");
            if (string.IsNullOrWhiteSpace(SiteCode)) throw new InvalidOperationException("Layout thiếu SiteCode.");
            if (!new[] { "RAW", "WIP", "FG", "PACK" }.Contains((LotType ?? "").Trim().ToUpperInvariant()))
                throw new InvalidOperationException("LotType phải là RAW, WIP, FG hoặc PACK.");
            if (MaxLotLength < 1 || MaxLotLength > 120)
                throw new InvalidOperationException("MaxLotLength phải nằm trong khoảng 1..120.");
            if (Segments == null || Segments.Count == 0)
                throw new InvalidOperationException("Layout phải có ít nhất một segment.");

            var ordered = Segments.OrderBy(x => x.SequenceNo).ToList();
            if (ordered.Any(x => x == null || x.SequenceNo <= 0 || x.Length < 0 || x.Length > 120
                || string.IsNullOrWhiteSpace(x.SegmentCode) || string.IsNullOrWhiteSpace(x.ValueSource)))
                throw new InvalidOperationException("Segment có thứ tự, mã, độ dài hoặc nguồn không hợp lệ.");
            if (ordered.Select(x => x.SequenceNo).Distinct().Count() != ordered.Count)
                throw new InvalidOperationException("SequenceNo bị trùng.");
            if (ordered.Select(x => x.SegmentCode.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).Count() != ordered.Count)
                throw new InvalidOperationException("SegmentCode bị trùng.");
            if (IsExternal)
            {
                if (ordered.Count != 1 || !string.Equals(ordered[0].SegmentCode, "EXTERNAL", StringComparison.OrdinalIgnoreCase))
                    throw new InvalidOperationException("Layout EXTERNAL chỉ được có một segment EXTERNAL.");
                return;
            }

            if (!string.Equals(ordered[0].SegmentCode, "DATE", StringComparison.OrdinalIgnoreCase) || ordered[0].Length != 6)
                throw new InvalidOperationException("Layout GENERATED phải bắt đầu bằng DATE dài 6 ký tự.");
            if (ordered.Count(x => string.Equals(x.SegmentCode, "GEAR", StringComparison.OrdinalIgnoreCase)) != 1)
                throw new InvalidOperationException("Layout GENERATED phải có đúng một segment GEAR.");
            if (ordered.Any(x => x.Length <= 0))
                throw new InvalidOperationException("Segment GENERATED phải có độ dài cố định lớn hơn 0.");
            if (ordered.Sum(x => x.Length) > MaxLotLength)
                throw new InvalidOperationException("Tổng độ dài segment vượt MaxLotLength.");
        }
    }

    public sealed class LotNoParts
    {
        private readonly Dictionary<string, string> _values;

        internal LotNoParts(long layoutId, string lotNo, IDictionary<string, string> values)
        {
            LayoutId = layoutId;
            LotNo = lotNo;
            _values = new Dictionary<string, string>(values, StringComparer.OrdinalIgnoreCase);
        }

        public long LayoutId { get; private set; }
        public string LotNo { get; private set; }
        public string DateCode { get { return Get("DATE"); } }
        public string ItemCode { get { return Get("ITEM"); } }
        public string ShiftCode { get { return Get("SHIFT"); } }
        public string GearCode { get { return Get("GEAR"); } }
        public string LineCode { get { return Get("LINE"); } }
        public string DepartmentCode { get { var dept = Get("DEPT"); return dept.Length > 0 ? dept : Get("MACHINE"); } } // V1: segment MACHINE chứa DepartmentCode
        public string MachineCode { get { return Get("MACHINE"); } }
        public string PlantCode { get { return Get("PLANT"); } }
        public string ExternalLotNo { get { return Get("EXTERNAL"); } }

        public string Get(string segmentCode)
        {
            string value;
            return segmentCode != null && _values.TryGetValue(segmentCode, out value) ? value : string.Empty;
        }

        public IDictionary<string, string> Segments
        {
            get { return new Dictionary<string, string>(_values, StringComparer.OrdinalIgnoreCase); }
        }
    }

    public static class LotNoLayoutReader
    {
        public static bool TryRead(LotNoLayout layout, string lotNo, out LotNoParts parts, out string error)
        {
            parts = null;
            error = null;
            if (layout == null) { error = "Chưa có định nghĩa layout LOT."; return false; }
            if (string.IsNullOrWhiteSpace(lotNo)) { error = "LotNo rỗng."; return false; }

            try { layout.Validate(); }
            catch (Exception ex) { error = ex.Message; return false; }

            string value = lotNo.Trim();
            if (value.Length > layout.MaxLotLength)
            {
                error = "LotNo vượt giới hạn độ dài của layout.";
                return false;
            }

            var values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (layout.IsExternal)
            {
                values["EXTERNAL"] = value;
                parts = new LotNoParts(layout.LayoutId, value, values);
                return true;
            }

            int position = 0;
            foreach (LotNoLayoutSegment segment in layout.Segments.OrderBy(x => x.SequenceNo))
            {
                if (position + segment.Length > value.Length)
                {
                    if (segment.IsRequired)
                    {
                        error = "LotNo ngắn hơn layout tại segment " + segment.SegmentCode + ".";
                        return false;
                    }
                    values[segment.SegmentCode] = string.Empty;
                    position += segment.Length;
                    continue;
                }

                string segmentValue = value.Substring(position, segment.Length);
                values[segment.SegmentCode] = segmentValue;
                position += segment.Length;
            }

            if (position != value.Length)
            {
                error = "Độ dài LotNo không khớp tổng độ dài layout.";
                return false;
            }

            parts = new LotNoParts(layout.LayoutId, value, values);
            return true;
        }

        public static LotNoParts Read(LotNoLayout layout, string lotNo)
        {
            LotNoParts parts;
            string error;
            if (!TryRead(layout, lotNo, out parts, out error))
                throw new FormatException(error);
            return parts;
        }

        public static bool TryStripLabelSuffix(string fullLabelNo, LotNoLayout layout, out string lotNo,
            out string counter, out string quantity)
        {
            lotNo = counter = quantity = string.Empty;
            if (string.IsNullOrWhiteSpace(fullLabelNo) || layout == null) return false;
            string value = fullLabelNo.Trim();
            if (value.Length < 9) return false;

            // LabelNo = LOT + counter(4) + quantity(4); suffix is independent of LOT layout length.
            string candidateLot = value.Substring(0, value.Length - 8);
            LotNoParts ignored;
            string error;
            if (!TryRead(layout, candidateLot, out ignored, out error)) return false;

            string candidateCounter = value.Substring(value.Length - 8, 4);
            string candidateQty = value.Substring(value.Length - 4, 4);
            if (!candidateCounter.All(char.IsDigit) || !candidateQty.All(char.IsDigit)) return false;
            lotNo = candidateLot;
            counter = candidateCounter;
            quantity = candidateQty;
            return true;
        }
    }
}