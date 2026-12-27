using System;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;

namespace PCTP.Modules.GiaoHangKhach.Configuration
{
    /// <summary>
    /// Định nghĩa cấu trúc tem (FCC và tem khách) theo dữ liệu, lưu trong DeliveryConfigJson → Delivery.Labels.
    /// Khách đổi cấu trúc tem thì sửa JSON trong màn hình Customer Delivery Profile, không phải sửa code.
    /// Chỉ định nghĩa CÁCH TÁCH tem thành các trường chuẩn (LotNo, PartNo, Qty, OrderNo...);
    /// các quy tắc nghiệp vụ (FIFO, mapping 3 lớp mã, số lượng...) vẫn nằm ở DocQRScanEngine.
    /// Lớp này không phụ thuộc SQL/UI để test độc lập.
    /// </summary>
    public sealed class CustomerLabelSpec
    {
        public List<CustomerLabelFormat> Formats { get; set; } = new List<CustomerLabelFormat>();
        /// <summary>Optional regression samples checked whenever the profile is validated/saved.</summary>
        public List<CustomerLabelSample> Samples { get; set; } = new List<CustomerLabelSample>();

        /// <summary>Mẫu giá trị để kiểm vòng in → quét → đối chiếu cho Format có Template; chạy khi Validate()/lưu profile.</summary>
        public List<CustomerLabelPrintSample> PrintSamples { get; set; } = new List<CustomerLabelPrintSample>();

        public bool HasFormats { get { return Formats != null && Formats.Count > 0; } }

        /// <summary>Dựng chuỗi tem từ Template của Format <paramref name="formatName"/> và bộ giá trị chuẩn (Date = yyyy-MM-dd, Qty = số nguyên).</summary>
        public bool TryRender(string formatName, IDictionary<string, string> values, out string raw, out string error)
        {
            raw = null;
            CustomerLabelFormat format = Formats == null ? null : Formats.FirstOrDefault(x => x != null
                && string.Equals((x.Name ?? string.Empty).Trim(), (formatName ?? string.Empty).Trim(), StringComparison.OrdinalIgnoreCase));
            if (format == null) { error = "Không có Format '" + formatName + "'."; return false; }
            return format.TryRender(values, out raw, out error);
        }

        /// <summary>
        /// In → quét → đối chiếu: dựng chuỗi tem từ Template, quét lại bằng chính danh sách Formats (đúng thứ tự thật),
        /// rồi so từng trường với giá trị đầu vào. Lỗi nếu một Format đứng trước "cướp" tem, hoặc giá trị không khôi phục được.
        /// </summary>
        public bool VerifyRoundTrip(string formatName, IDictionary<string, string> values, DateTime asOf, out string raw, out string error)
        {
            if (!TryRender(formatName, values, out raw, out error)) return false;
            ParsedLabel parsed;
            string parseError;
            if (!TryParse(raw, asOf, out parsed, out parseError))
            {
                error = "Tem vừa dựng không quét lại được: " + parseError;
                return false;
            }
            if (!string.Equals(parsed.FormatName, (formatName ?? string.Empty).Trim(), StringComparison.OrdinalIgnoreCase))
            {
                error = "Tem dựng từ '" + formatName + "' lại được quét bằng Format '" + parsed.FormatName + "'.";
                return false;
            }
            CustomerLabelFormat format = Formats.First(x => x != null
                && string.Equals((x.Name ?? string.Empty).Trim(), parsed.FormatName, StringComparison.OrdinalIgnoreCase));
            foreach (CustomerLabelField fld in format.Fields.Where(x => x != null && !string.IsNullOrWhiteSpace(x.Key)))
            {
                string expected;
                if (!values.TryGetValue(fld.Key.Trim(), out expected)) continue;
                string actual = parsed.Get(fld.Key.Trim());
                if (!string.Equals(actual, expected ?? string.Empty, StringComparison.OrdinalIgnoreCase))
                {
                    error = fld.Key + " in '" + expected + "' nhưng quét lại ra '" + actual + "' (tem: " + raw + ").";
                    return false;
                }
            }
            error = null;
            return true;
        }

        /// <summary>Thử lần lượt từng định dạng theo thứ tự khai báo; định dạng đầu tiên khớp thắng.</summary>
        public bool TryParse(string raw, out ParsedLabel label, out string error)
        {
            return TryParse(raw, DateTime.Today, out label, out error);
        }

        /// <summary>Như TryParse nhưng chọn định dạng đang hiệu lực tại <paramref name="asOf"/> (EffectiveFrom/EffectiveTo, gồm cả hai đầu).</summary>
        public bool TryParse(string raw, DateTime asOf, out ParsedLabel label, out string error)
        {
            label = null;
            error = null;
            if (string.IsNullOrWhiteSpace(raw))
            {
                error = "Mã QR rỗng!";
                return false;
            }
            if (!HasFormats)
            {
                error = "Khách hàng chưa khai báo định dạng tem (Delivery.Labels).";
                return false;
            }

            var reasons = new List<string>();
            foreach (CustomerLabelFormat format in Formats)
            {
                if (format == null) continue;
                if (!format.IsEffectiveOn(asOf))
                {
                    reasons.Add("[" + format.Name + "] ngoài thời gian hiệu lực (" + asOf.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture) + ")");
                    continue;
                }
                string reason;
                ParsedLabel parsed = format.TryParse(raw, out reason);
                if (parsed != null)
                {
                    label = parsed;
                    return true;
                }
                if (!string.IsNullOrEmpty(reason)) reasons.Add("[" + format.Name + "] " + reason);
            }

            error = "Tem không khớp định dạng nào đã cấu hình cho khách hàng này."
                    + (reasons.Count > 0 ? "\n" + string.Join("\n", reasons.Take(4)) : string.Empty);
            return false;
        }

        /// <summary>Kiểm tra cấu hình khi lưu profile; trả về danh sách lỗi (rỗng = hợp lệ).</summary>
        public IList<string> Validate()
        {
            var errors = new List<string>();
            if (!HasFormats)
            {
                if (Samples != null && Samples.Count > 0)
                    errors.Add("Labels.Samples yêu cầu ít nhất một Format.");
                return errors;
            }

            var names = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < Formats.Count; i++)
            {
                CustomerLabelFormat f = Formats[i];
                string where = "Labels.Formats[" + i + "]";
                if (f == null) { errors.Add(where + " rỗng."); continue; }
                if (string.IsNullOrWhiteSpace(f.Name)) errors.Add(where + ": thiếu Name.");
                else if (!names.Add(f.Name.Trim())) errors.Add(where + ": Name '" + f.Name + "' bị trùng.");
                errors.AddRange(f.Validate(where));
            }

            if (Samples != null)
            {
                for (int i = 0; i < Samples.Count; i++)
                {
                    CustomerLabelSample sample = Samples[i];
                    string where = "Labels.Samples[" + i + "]";
                    if (sample == null || string.IsNullOrWhiteSpace(sample.Raw))
                    {
                        errors.Add(where + ": thiếu Raw.");
                        continue;
                    }
                    ParsedLabel parsed;
                    string parseError;
                    if (!TryParse(sample.Raw, sample.AsOf ?? DateTime.Today, out parsed, out parseError))
                    {
                        errors.Add(where + ": sample không parse được: " + parseError);
                        continue;
                    }
                    if (!string.IsNullOrWhiteSpace(sample.ExpectedFormat)
                        && !string.Equals(sample.ExpectedFormat, parsed.FormatName, StringComparison.OrdinalIgnoreCase))
                        errors.Add(where + ": ExpectedFormat không khớp, nhận " + parsed.FormatName + ".");
                    if (!string.IsNullOrWhiteSpace(sample.ExpectedRole)
                        && !string.Equals(sample.ExpectedRole, parsed.Role, StringComparison.OrdinalIgnoreCase))
                        errors.Add(where + ": ExpectedRole không khớp, nhận " + parsed.Role + ".");
                    if (sample.ExpectedValues != null)
                        foreach (var expected in sample.ExpectedValues)
                            if (!string.Equals(parsed.Get(expected.Key), expected.Value ?? string.Empty, StringComparison.OrdinalIgnoreCase))
                                errors.Add(where + ": " + expected.Key + " mong '" + expected.Value + "', nhận '" + parsed.Get(expected.Key) + "'.");
                }
            }
            if (PrintSamples != null)
            {
                for (int i = 0; i < PrintSamples.Count; i++)
                {
                    CustomerLabelPrintSample ps = PrintSamples[i];
                    string where = "Labels.PrintSamples[" + i + "]";
                    if (ps == null || string.IsNullOrWhiteSpace(ps.Format) || ps.Values == null)
                    {
                        errors.Add(where + ": cần Format và Values.");
                        continue;
                    }
                    string printed, rtError;
                    if (!VerifyRoundTrip(ps.Format, ps.Values, ps.AsOf ?? DateTime.Today, out printed, out rtError))
                        errors.Add(where + ": " + rtError);
                }
            }
            return errors;
        }
    }

    public sealed class CustomerLabelPrintSample
    {
        public string Format { get; set; }
        /// <summary>Giá trị chuẩn: Date = yyyy-MM-dd, Qty = số nguyên không đệm 0.</summary>
        public Dictionary<string, string> Values { get; set; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public DateTime? AsOf { get; set; }
    }

    public sealed class CustomerLabelSample
    {
        public string Raw { get; set; }
        public string ExpectedFormat { get; set; }
        public string ExpectedRole { get; set; }
        /// <summary>Ngày dùng để chọn Format hiệu lực khi kiểm sample; rỗng = hôm nay. Dùng để giữ sample của tem cũ sau EffectiveTo.</summary>
        public DateTime? AsOf { get; set; }
        public Dictionary<string, string> ExpectedValues { get; set; } = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
    }

    public static class LabelRole
    {
        /// <summary>Tem nhà máy (FCC) dán trên thùng thành phẩm.</summary>
        public const string Fcc = "FCC";
        /// <summary>Tem do khách cấp/yêu cầu (HVN, YMVN...).</summary>
        public const string Customer = "CUSTOMER";
    }

    public static class LabelPairing
    {
        /// <summary>Legacy compatibility: infer from presence of OrderNo.</summary>
        public const string Auto = "AUTO";
        /// <summary>Customer label pairs by purchase order + customer part.</summary>
        public const string PoPart = "PO_PART";
        /// <summary>Customer label pairs by lot + customer part.</summary>
        public const string Lot = "LOT";
    }

    public static class LabelMode
    {
        /// <summary>Tách theo ký tự phân cách (ví dụ ':'), lấy trường theo Index.</summary>
        public const string Delimited = "DELIMITED";
        /// <summary>Regex có nhóm; Group là tên nhóm hoặc số thứ tự nhóm.</summary>
        public const string Regex = "REGEX";
        /// <summary>Kiểu mã nhận dạng dữ liệu (ISO 15434 / MH10): mỗi đoạn bắt đầu bằng 1 ký tự nhận dạng (P, K, Q...).</summary>
        public const string Identifier = "IDENTIFIER";
        /// <summary>Cắt theo vị trí cố định (Start, Length).</summary>
        public const string Fixed = "FIXED";
    }

    /// <summary>Tên trường chuẩn. Phần còn lại của luồng giao hàng chỉ làm việc với các tên này, không biết tem trông thế nào.</summary>
    public static class LabelKey
    {
        public const string LotNo = "LotNo";
        public const string PartNo = "PartNo";
        public const string Date = "Date";
        public const string Qty = "Qty";
        /// <summary>Số phiếu / số thứ tự tem trong LOT (tem tổng 6 trường).</summary>
        public const string Counter = "Counter";
        public const string TemCode = "TemCode";
        public const string OrderNo = "OrderNo";
        public const string Gear = "Gear";
    }

    public sealed class CustomerLabelFormat
    {
        private static readonly char[] DefaultSeparators = { '\u001D', '\u001E', '\u0004', '\u241D', '\u241E', '\u2404' };
        private static readonly TimeSpan RegexTimeout = TimeSpan.FromMilliseconds(250);

        private static readonly Regex TemplateToken = new Regex(@"\{(?<key>[A-Za-z]+)(?::(?<fmt>[^{}]*))?\}", RegexOptions.CultureInvariant);

        public string Name { get; set; }
        /// <summary>
        /// Tùy chọn: khuôn in tem, ví dụ "{LotNo}:{PartNo}:{Date:ddMMyyyy}:{Qty:0000}". Token = {Key} hoặc {Key:định dạng}.
        /// DATE: định dạng ngày xuất (mặc định Format của field); INT: chuỗi "0" lặp để đệm số 0; STRING: không có định dạng.
        /// Cũng nhận &lt;GS&gt; / &lt;RS&gt; / &lt;EOT&gt; cho ký tự điều khiển. Mọi trường Required phải có trong khuôn.
        /// </summary>
        public string Template { get; set; }
        /// <summary>FCC | CUSTOMER.</summary>
        public string Role { get; set; } = LabelRole.Customer;
        /// <summary>CUSTOMER pairing: AUTO (legacy), PO_PART, or LOT.</summary>
        public string Pairing { get; set; } = LabelPairing.Auto;
        /// <summary>DELIMITED | REGEX | IDENTIFIER | FIXED.</summary>
        public string Mode { get; set; } = LabelMode.Delimited;

        /// <summary>Tùy chọn: chuỗi tem (đã trim + upper) phải khớp regex này thì định dạng mới được thử.</summary>
        public string Match { get; set; }

        // DELIMITED
        public string Delimiter { get; set; } = ":";
        /// <summary>Số trường đúng bằng giá trị này (0 = không kiểm).</summary>
        public int FieldCount { get; set; }
        public int MinFieldCount { get; set; }

        // REGEX (chính) / IDENTIFIER (dự phòng khi máy quét làm rơi ký tự phân tách)
        public string Pattern { get; set; }

        // IDENTIFIER
        /// <summary>Các ký tự phân tách đoạn; rỗng = GS/RS/EOT chuẩn ISO 15434.</summary>
        public string Separators { get; set; }

        /// <summary>Gear source: NONE (mặc định, tem không có Gear: tem khách, FCC thường), FIELD (trường Gear tường minh) hoặc LOT_CHAR (ký tự trong LotNo). Chỉ khai FIELD/LOT_CHAR cho định dạng của khách cần Gear (YMVN CoGear).</summary>
        public string GearSource { get; set; } = "NONE";
        /// <summary>Zero-based character position when GearSource=LOT_CHAR. Legacy YMVN was index 12.</summary>
        public int GearPosition { get; set; } = 12;

        /// <summary>Tùy chọn: ngày đầu tiên định dạng được dùng (gồm ngày này). Rỗng = không giới hạn.</summary>
        public DateTime? EffectiveFrom { get; set; }
        /// <summary>Tùy chọn: ngày cuối cùng định dạng được dùng (gồm ngày này). Rỗng = không giới hạn.</summary>
        public DateTime? EffectiveTo { get; set; }

        public bool IsEffectiveOn(DateTime date)
        {
            DateTime d = date.Date;
            if (EffectiveFrom.HasValue && d < EffectiveFrom.Value.Date) return false;
            if (EffectiveTo.HasValue && d > EffectiveTo.Value.Date) return false;
            return true;
        }

        public List<CustomerLabelField> Fields { get; set; } = new List<CustomerLabelField>();

        private string RoleNorm { get { return (Role ?? string.Empty).Trim().ToUpperInvariant(); } }
        private string ModeNorm { get { return (Mode ?? string.Empty).Trim().ToUpperInvariant(); } }

        public IList<string> Validate(string where)
        {
            var errors = new List<string>();
            if (RoleNorm != LabelRole.Fcc && RoleNorm != LabelRole.Customer)
                errors.Add(where + ": Role phải là FCC hoặc CUSTOMER.");
            string pairing = (Pairing ?? LabelPairing.Auto).Trim().ToUpperInvariant();
            if (RoleNorm == LabelRole.Customer && pairing != LabelPairing.Auto
                && pairing != LabelPairing.PoPart && pairing != LabelPairing.Lot)
                errors.Add(where + ": Pairing phải là AUTO, PO_PART hoặc LOT.");

            if (EffectiveFrom.HasValue && EffectiveTo.HasValue && EffectiveFrom.Value.Date > EffectiveTo.Value.Date)
                errors.Add(where + ": EffectiveFrom phải <= EffectiveTo.");

            errors.AddRange(ValidateTemplate(where));

            string mode = ModeNorm;
            if (mode != LabelMode.Delimited && mode != LabelMode.Regex && mode != LabelMode.Identifier && mode != LabelMode.Fixed)
                errors.Add(where + ": Mode phải là DELIMITED, REGEX, IDENTIFIER hoặc FIXED.");

            if (!string.IsNullOrWhiteSpace(Match)) CheckRegex(Match, where + ".Match", errors);
            if (!string.IsNullOrWhiteSpace(Pattern)) CheckRegex(Pattern, where + ".Pattern", errors);
            if (mode == LabelMode.Regex && string.IsNullOrWhiteSpace(Pattern))
                errors.Add(where + ": Mode REGEX cần Pattern.");
            if (mode == LabelMode.Delimited && string.IsNullOrEmpty(Delimiter))
                errors.Add(where + ": Mode DELIMITED cần Delimiter.");
            if (string.Equals(GearSource, "LOT_CHAR", StringComparison.OrdinalIgnoreCase))
            {
                if (GearPosition < 0) errors.Add(where + ": GearPosition phải >= 0.");
            }
            else if (string.Equals(GearSource, "FIELD", StringComparison.OrdinalIgnoreCase))
            {
                CustomerLabelField gearField = Fields == null ? null : Fields.FirstOrDefault(x => x != null
                    && string.Equals(x.Key, LabelKey.Gear, StringComparison.OrdinalIgnoreCase));
                if (gearField == null)
                    errors.Add(where + ": GearSource=FIELD cần trường Gear.");
                else if (!gearField.Required)
                    errors.Add(where + ": GearSource=FIELD cần trường Gear có Required=true.");
            }
            else if (!string.IsNullOrWhiteSpace(GearSource)
                && !string.Equals(GearSource.Trim(), "NONE", StringComparison.OrdinalIgnoreCase))
                errors.Add(where + ": GearSource phải là NONE, FIELD hoặc LOT_CHAR.");

            if (Fields == null || Fields.Count == 0)
            {
                errors.Add(where + ": chưa có Fields.");
                return errors;
            }

            var keys = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            for (int i = 0; i < Fields.Count; i++)
            {
                CustomerLabelField fld = Fields[i];
                string fw = where + ".Fields[" + i + "]";
                if (fld == null || string.IsNullOrWhiteSpace(fld.Key)) { errors.Add(fw + ": thiếu Key."); continue; }
                if (!keys.Add(fld.Key.Trim())) errors.Add(fw + ": Key '" + fld.Key + "' bị trùng.");
                if (!IsSupportedFieldKey(fld.Key.Trim()))
                    errors.Add(fw + ": Key '" + fld.Key + "' không được engine hỗ trợ. Chỉ dùng LotNo, PartNo, Date, Qty, Counter, TemCode, OrderNo, Gear.");
                if (mode == LabelMode.Delimited && fld.Index < 0) errors.Add(fw + ": DELIMITED cần Index >= 0.");
                if (mode == LabelMode.Identifier && string.IsNullOrEmpty(fld.Identifier)) errors.Add(fw + ": IDENTIFIER cần Identifier.");
                if (mode == LabelMode.Regex && string.IsNullOrWhiteSpace(fld.Group)) errors.Add(fw + ": REGEX cần Group.");
                if (mode == LabelMode.Fixed && (fld.Start < 0 || fld.Length <= 0)) errors.Add(fw + ": FIXED cần Start >= 0 và Length > 0.");
                if (!string.IsNullOrWhiteSpace(fld.Format) && !IsDateType(fld.Type))
                    errors.Add(fw + ": Format chỉ dùng cho Type DATE.");
                if (IsDateType(fld.Type) && string.IsNullOrWhiteSpace(fld.Format))
                    errors.Add(fw + ": Type DATE cần Format nhận vào rõ ràng.");
                else if (IsDateType(fld.Type))
                {
                    // ToString gần như không bao giờ ném lỗi, nên phải thử khứ hồi: in một ngày mẫu rồi parse lại bằng chính Format.
                    // Format thiếu ngày/tháng/năm hoặc chứa chữ lạ sẽ không khôi phục được ngày mẫu.
                    DateTime probe = new DateTime(2026, 10, 29), reparsed;
                    bool formatOk;
                    try
                    {
                        string printed = probe.ToString(fld.Format.Trim(), CultureInfo.InvariantCulture);
                        formatOk = DateTime.TryParseExact(printed, fld.Format.Trim(), CultureInfo.InvariantCulture, DateTimeStyles.None, out reparsed)
                            && reparsed.Date == probe.Date;
                    }
                    catch (FormatException) { formatOk = false; }
                    if (!formatOk) errors.Add(fw + ": Format DATE không hợp lệ (phải có đủ ngày, tháng, năm và parse lại được).");
                }
            }

            foreach (string required in RequiredKeys(RoleNorm))
            {
                if (!keys.Contains(required)) errors.Add(where + ": Role " + RoleNorm + " cần trường " + required + ".");
                CustomerLabelField requiredField = Fields.FirstOrDefault(x => x != null
                    && string.Equals(x.Key, required, StringComparison.OrdinalIgnoreCase));
                if (requiredField != null && !requiredField.Required)
                    errors.Add(where + ": trường " + required + " phải có Required=true.");
            }
            if (RoleNorm == LabelRole.Customer && pairing == LabelPairing.PoPart)
            {
                CustomerLabelField orderField = Fields.FirstOrDefault(x => x != null
                    && string.Equals(x.Key, LabelKey.OrderNo, StringComparison.OrdinalIgnoreCase));
                if (orderField == null) errors.Add(where + ": Pairing=PO_PART cần trường OrderNo.");
                else if (!orderField.Required) errors.Add(where + ": Pairing=PO_PART yêu cầu OrderNo Required=true.");
            }
            if (RoleNorm == LabelRole.Customer && pairing == LabelPairing.Lot)
            {
                CustomerLabelField lotField = Fields.FirstOrDefault(x => x != null
                    && string.Equals(x.Key, LabelKey.LotNo, StringComparison.OrdinalIgnoreCase));
                // Customer labels may carry their own unrelated LOT. Pairing=LOT pairs against the FCC LOT;
                // a customer LOT is compared only when its layout declares one.
                if (lotField != null && !lotField.Required)
                    errors.Add(where + ": LotNo must be Required=true when declared for Pairing=LOT.");
            }
            if (keys.Contains(LabelKey.Counter) != keys.Contains(LabelKey.TemCode))
                errors.Add(where + ": tem tổng cần khai báo đồng thời Counter và TemCode.");
            if (keys.Contains(LabelKey.Counter) && keys.Contains(LabelKey.TemCode))
            {
                if (!Fields.First(x => x != null && string.Equals(x.Key, LabelKey.Counter, StringComparison.OrdinalIgnoreCase)).Required
                    || !Fields.First(x => x != null && string.Equals(x.Key, LabelKey.TemCode, StringComparison.OrdinalIgnoreCase)).Required)
                    errors.Add(where + ": Counter và TemCode phải có Required=true.");
            }
            if (mode == LabelMode.Fixed)
            {
                var fixedFields = Fields.Where(x => x != null && x.Start >= 0 && x.Length > 0).OrderBy(x => x.Start).ToList();
                int furthestEnd = -1;
                string furthestKey = string.Empty;
                foreach (CustomerLabelField fixedField in fixedFields)
                {
                    if (fixedField.Start < furthestEnd)
                        errors.Add(where + ": FIXED field " + fixedField.Key
                            + " bị chồng lấn với field " + furthestKey + ".");
                    int end = fixedField.Start + fixedField.Length;
                    if (end > furthestEnd)
                    {
                        furthestEnd = end;
                        furthestKey = fixedField.Key;
                    }
                }
            }
            if (mode == LabelMode.Regex)
            {
                try
                {
                    Regex rx = NewRegex(Pattern);
                    foreach (CustomerLabelField fld in Fields.Where(x => x != null && !string.IsNullOrWhiteSpace(x.Group)))
                    {
                        int groupNumber;
                        if (int.TryParse(fld.Group, NumberStyles.None, CultureInfo.InvariantCulture, out groupNumber))
                        {
                            if (!rx.GetGroupNumbers().Contains(groupNumber))
                                errors.Add(where + ": Group '" + fld.Group + "' không tồn tại.");
                        }
                        else if (!rx.GetGroupNames().Contains(fld.Group.Trim()))
                            errors.Add(where + ": Group '" + fld.Group + "' không tồn tại.");
                    }
                }
                catch (ArgumentException) { /* CheckRegex already reports malformed pattern. */ }
            }

            return errors;
        }

        /// <summary>Trường tối thiểu để các luồng quét hiện có (ScanFCC*, ScanHVN, ScanTemYamaha) chạy được.</summary>
        internal static IEnumerable<string> RequiredKeys(string role)
        {
            if (role == LabelRole.Fcc) return new[] { LabelKey.LotNo, LabelKey.PartNo, LabelKey.Qty };
            if (role == LabelRole.Customer) return new[] { LabelKey.PartNo, LabelKey.Qty };
            return new string[0];
        }

        private CustomerLabelField FieldFor(string key)
        {
            return Fields == null ? null : Fields.FirstOrDefault(x => x != null && !string.IsNullOrWhiteSpace(x.Key)
                && string.Equals(x.Key.Trim(), key, StringComparison.OrdinalIgnoreCase));
        }

        internal IList<string> ValidateTemplate(string where)
        {
            var errors = new List<string>();
            if (string.IsNullOrWhiteSpace(Template)) return errors;
            var used = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            foreach (System.Text.RegularExpressions.Match m in TemplateToken.Matches(Template))  // "Match" là tên thuộc tính string của lớp này
            {
                string key = m.Groups["key"].Value;
                CustomerLabelField fld = FieldFor(key);
                if (fld == null) { errors.Add(where + ".Template: token {" + key + "} không có trong Fields."); continue; }
                used.Add(fld.Key.Trim());
                bool hasFmt = m.Groups["fmt"].Success && m.Groups["fmt"].Value.Length > 0;
                if (IsDateType(fld.Type))
                {
                    string fmt = hasFmt ? m.Groups["fmt"].Value : fld.Format;
                    if (string.IsNullOrWhiteSpace(fmt)) errors.Add(where + ".Template: {" + key + "} kiểu DATE cần định dạng.");
                }
                else if (IsIntType(fld.Type))
                {
                    if (hasFmt && !Regex.IsMatch(m.Groups["fmt"].Value, "^0+$"))
                        errors.Add(where + ".Template: {" + key + ":" + m.Groups["fmt"].Value + "} chỉ nhận dạng 0, 00, 000...");
                }
                else if (hasFmt)
                    errors.Add(where + ".Template: {" + key + "} kiểu STRING không có định dạng.");
            }
            string stripped = TemplateToken.Replace(Template, string.Empty);
            if (stripped.IndexOf('{') >= 0 || stripped.IndexOf('}') >= 0)
                errors.Add(where + ".Template: có '{' hoặc '}' không thuộc token hợp lệ.");
            if (Fields != null)
                foreach (CustomerLabelField fld in Fields.Where(x => x != null && x.Required && !string.IsNullOrWhiteSpace(x.Key)))
                    if (!used.Contains(fld.Key.Trim()))
                        errors.Add(where + ".Template: thiếu trường bắt buộc {" + fld.Key + "}, tem in ra sẽ không quét lại được.");
            return errors;
        }

        /// <summary>Dựng chuỗi tem từ Template. Chỉ Template hợp lệ (ValidateTemplate rỗng) mới được dùng để in.</summary>
        public bool TryRender(IDictionary<string, string> values, out string raw, out string error)
        {
            raw = null;
            error = null;
            if (string.IsNullOrWhiteSpace(Template)) { error = "Format '" + Name + "' chưa khai báo Template."; return false; }
            IList<string> problems = ValidateTemplate("Format " + Name);
            if (problems.Count > 0) { error = problems[0]; return false; }
            var lookup = new Dictionary<string, string>(values ?? new Dictionary<string, string>(), StringComparer.OrdinalIgnoreCase);
            string failure = null;
            string rendered = TemplateToken.Replace(Template, m =>
            {
                if (failure != null) return string.Empty;
                string key = m.Groups["key"].Value;
                CustomerLabelField fld = FieldFor(key);
                string v;
                lookup.TryGetValue(key, out v);
                v = v ?? string.Empty;
                if (v.Length == 0)
                {
                    if (fld.Required) failure = "thiếu giá trị " + key;
                    return string.Empty;
                }
                bool hasFmt = m.Groups["fmt"].Success && m.Groups["fmt"].Value.Length > 0;
                if (IsDateType(fld.Type))
                {
                    DateTime d;
                    if (!DateTime.TryParseExact(v, "yyyy-MM-dd", CultureInfo.InvariantCulture, DateTimeStyles.None, out d))
                    { failure = key + " phải có dạng yyyy-MM-dd, nhận '" + v + "'"; return string.Empty; }
                    return d.ToString(hasFmt ? m.Groups["fmt"].Value : fld.Format.Trim(), CultureInfo.InvariantCulture);
                }
                if (IsIntType(fld.Type))
                {
                    int n;
                    if (!int.TryParse(v, NumberStyles.None, CultureInfo.InvariantCulture, out n))
                    { failure = key + " phải là số nguyên, nhận '" + v + "'"; return string.Empty; }
                    return n.ToString(hasFmt ? m.Groups["fmt"].Value : "0", CultureInfo.InvariantCulture);
                }
                return v;
            });
            if (failure != null) { error = failure; return false; }
            rendered = Regex.Replace(rendered, "<GS>", ((char)29).ToString(), RegexOptions.IgnoreCase);
            rendered = Regex.Replace(rendered, "<RS>", ((char)30).ToString(), RegexOptions.IgnoreCase);
            rendered = Regex.Replace(rendered, "<EOT>", ((char)4).ToString(), RegexOptions.IgnoreCase);
            raw = rendered;
            return true;
        }

        public ParsedLabel TryParse(string raw, out string reason)
        {
            reason = null;
            string expanded = raw ?? string.Empty;
            expanded = Regex.Replace(expanded, "<GS>", ((char)29).ToString(), RegexOptions.IgnoreCase);
            expanded = Regex.Replace(expanded, "<RS>", ((char)30).ToString(), RegexOptions.IgnoreCase);
            expanded = Regex.Replace(expanded, "<EOT>", ((char)4).ToString(), RegexOptions.IgnoreCase);
            string s = expanded.Trim().ToUpperInvariant();
            if (s.Length == 0) { reason = "rỗng"; return null; }

            try
            {
                if (!string.IsNullOrWhiteSpace(Match) && !NewRegex(Match).IsMatch(s))
                {
                    reason = "không khớp Match";
                    return null;
                }

                Dictionary<string, string> raws;
                switch (ModeNorm)
                {
                    case LabelMode.Delimited: raws = ExtractDelimited(s, out reason); break;
                    case LabelMode.Regex: raws = ExtractRegex(s, Pattern, out reason); break;
                    case LabelMode.Identifier: raws = ExtractIdentifier(s, out reason); break;
                    case LabelMode.Fixed: raws = ExtractFixed(s, out reason); break;
                    default: reason = "Mode không hỗ trợ: " + Mode; return null;
                }
                if (raws == null) return null;

                var values = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
                foreach (CustomerLabelField fld in Fields)
                {
                    string value;
                    raws.TryGetValue(fld.Key.Trim(), out value);
                    string error;
                    string shaped = fld.Shape(value, out error);
                    if (error != null) { reason = fld.Key + ": " + error; return null; }
                    if (shaped.Length == 0 && fld.Required)
                    {
                        reason = "thiếu trường " + fld.Key;
                        return null;
                    }
                    if (shaped.Length > 0) values[fld.Key.Trim()] = shaped;
                }

                foreach (string required in RequiredKeys(RoleNorm))
                    if (!values.ContainsKey(required)) { reason = "thiếu trường " + required; return null; }

                if (string.Equals(GearSource, "LOT_CHAR", StringComparison.OrdinalIgnoreCase))
                {
                    string lot;
                    if (!values.TryGetValue(LabelKey.LotNo, out lot) || string.IsNullOrEmpty(lot))
                    {
                        reason = "GearSource=LOT_CHAR nhưng tem không có LotNo.";
                        return null;
                    }
                    if (GearPosition < 0 || lot.Length <= GearPosition)
                    {
                        reason = "LotNo dài " + lot.Length + " ký tự, không có Gear tại vị trí " + GearPosition
                            + " (GearPosition tính từ 0).";
                        return null;
                    }
                    // Always derive from the configured source. Do not allow an
                    // optional parsed Gear field to silently override LOT_CHAR.
                    values[LabelKey.Gear] = lot.Substring(GearPosition, 1);
                }

                return new ParsedLabel(Name, RoleNorm, values, Pairing);
            }
            catch (RegexMatchTimeoutException)
            {
                reason = "regex quá thời gian xử lý";
                return null;
            }
        }

        private Dictionary<string, string> ExtractDelimited(string s, out string reason)
        {
            reason = null;
            string[] parts = s.Split(new[] { Delimiter }, StringSplitOptions.None);
            if (FieldCount > 0 && parts.Length != FieldCount) { reason = "cần " + FieldCount + " trường, có " + parts.Length; return null; }
            if (MinFieldCount > 0 && parts.Length < MinFieldCount) { reason = "cần ít nhất " + MinFieldCount + " trường, có " + parts.Length; return null; }

            var raws = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (CustomerLabelField fld in Fields)
                if (fld.Index >= 0 && fld.Index < parts.Length) raws[fld.Key.Trim()] = parts[fld.Index];
            return raws;
        }

        private Dictionary<string, string> ExtractRegex(string s, string pattern, out string reason)
        {
            reason = null;
            System.Text.RegularExpressions.Match m = NewRegex(pattern).Match(s);
            if (!m.Success) { reason = "không khớp Pattern"; return null; }

            var raws = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (CustomerLabelField fld in Fields)
            {
                if (string.IsNullOrWhiteSpace(fld.Group)) continue;
                Group g;
                int number;
                g = int.TryParse(fld.Group, NumberStyles.None, CultureInfo.InvariantCulture, out number)
                    ? m.Groups[number]
                    : m.Groups[fld.Group.Trim()];
                if (g != null && g.Success) raws[fld.Key.Trim()] = g.Value;
            }
            return raws;
        }

        private Dictionary<string, string> ExtractIdentifier(string s, out string reason)
        {
            reason = null;
            char[] seps = string.IsNullOrEmpty(Separators) ? DefaultSeparators : Separators.ToCharArray();
            string[] segments = s.Split(seps, StringSplitOptions.RemoveEmptyEntries);

            var raws = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (segments.Length > 1)
            {
                foreach (string segment in segments)
                {
                    string seg = segment.Trim();
                    foreach (CustomerLabelField fld in Fields)
                    {
                        if (string.IsNullOrEmpty(fld.Identifier) || raws.ContainsKey(fld.Key.Trim())) continue;
                        string id = fld.Identifier.ToUpperInvariant();
                        if (seg.Length > id.Length && seg.StartsWith(id, StringComparison.Ordinal))
                        {
                            raws[fld.Key.Trim()] = seg.Substring(id.Length);
                            break;
                        }
                    }
                }
            }

            // Máy quét thường làm rơi GS/RS: dùng Pattern dự phòng để lấy theo vị trí.
            if (!HasAllRequired(raws) && !string.IsNullOrWhiteSpace(Pattern))
            {
                string fallbackReason;
                Dictionary<string, string> fallback = ExtractRegexForFallback(s, out fallbackReason);
                if (fallback != null) raws = fallback;
            }

            if (!HasAllRequired(raws)) { reason = "thiếu mã nhận dạng bắt buộc"; return null; }
            return raws;
        }

        private Dictionary<string, string> ExtractRegexForFallback(string s, out string reason)
        {
            // Với IDENTIFIER, nhóm regex dùng chính Key của trường làm tên nhóm.
            reason = null;
            System.Text.RegularExpressions.Match m = NewRegex(Pattern).Match(s);
            if (!m.Success) { reason = "không khớp Pattern"; return null; }
            var raws = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (CustomerLabelField fld in Fields)
            {
                Group g = m.Groups[fld.Key.Trim()];
                if (g != null && g.Success) raws[fld.Key.Trim()] = g.Value;
            }
            return raws;
        }

        private bool HasAllRequired(Dictionary<string, string> raws)
        {
            foreach (CustomerLabelField fld in Fields)
            {
                string v;
                if (fld.Required && (!raws.TryGetValue(fld.Key.Trim(), out v) || string.IsNullOrWhiteSpace(v))) return false;
            }
            return true;
        }

        private Dictionary<string, string> ExtractFixed(string s, out string reason)
        {
            reason = null;
            var raws = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (CustomerLabelField fld in Fields)
            {
                if (fld.Start < 0 || fld.Length <= 0) continue;
                if (fld.Start + fld.Length > s.Length)
                {
                    if (fld.Required) { reason = "tem ngắn hơn vị trí của " + fld.Key; return null; }
                    continue;
                }
                raws[fld.Key.Trim()] = s.Substring(fld.Start, fld.Length);
            }
            return raws;
        }

        private static Regex NewRegex(string pattern)
        {
            return new Regex(pattern, RegexOptions.CultureInvariant | RegexOptions.IgnoreCase, RegexTimeout);
        }

        private static void CheckRegex(string pattern, string where, List<string> errors)
        {
            try { new Regex(pattern, RegexOptions.CultureInvariant, RegexTimeout); }
            catch (ArgumentException ex) { errors.Add(where + ": regex không hợp lệ (" + ex.Message + ")."); }
        }

        internal static bool IsIntType(string type)
        {
            return string.Equals((type ?? string.Empty).Trim(), "INT", StringComparison.OrdinalIgnoreCase);
        }

        private static bool IsSupportedFieldKey(string key)
        {
            return string.Equals(key, LabelKey.LotNo, StringComparison.OrdinalIgnoreCase)
                || string.Equals(key, LabelKey.PartNo, StringComparison.OrdinalIgnoreCase)
                || string.Equals(key, LabelKey.Date, StringComparison.OrdinalIgnoreCase)
                || string.Equals(key, LabelKey.Qty, StringComparison.OrdinalIgnoreCase)
                || string.Equals(key, LabelKey.Counter, StringComparison.OrdinalIgnoreCase)
                || string.Equals(key, LabelKey.TemCode, StringComparison.OrdinalIgnoreCase)
                || string.Equals(key, LabelKey.OrderNo, StringComparison.OrdinalIgnoreCase)
                || string.Equals(key, LabelKey.Gear, StringComparison.OrdinalIgnoreCase);
        }

        internal static bool IsDateType(string type)
        {
            return string.Equals((type ?? string.Empty).Trim(), "DATE", StringComparison.OrdinalIgnoreCase);
        }
    }

    public sealed class CustomerLabelField
    {
        /// <summary>Engine chỉ hỗ trợ các key chuẩn; key tự đặt bị từ chối khi Validate().</summary>
        public string Key { get; set; }

        // Cách lấy giá trị — dùng thuộc tính phù hợp Mode của định dạng.
        public int Index { get; set; } = -1;          // DELIMITED
        public string Group { get; set; }              // REGEX (tên hoặc số nhóm)
        public string Identifier { get; set; }         // IDENTIFIER
        public int Start { get; set; } = -1;           // FIXED
        public int Length { get; set; }                // FIXED

        // Chuẩn hóa giá trị
        public bool Required { get; set; } = true;
        public bool Trim { get; set; } = true;
        public bool RemoveSpaces { get; set; }
        /// <summary>Các ký tự bị xóa khỏi giá trị (ví dụ "-").</summary>
        public string RemoveChars { get; set; }
        /// <summary>STRING (mặc định) | INT | DATE.</summary>
        public string Type { get; set; } = "STRING";
        /// <summary>Định dạng ngày nhận vào khi Type = DATE (ví dụ ddMMyyyy); giá trị được đổi sang yyyy-MM-dd.</summary>
        public string Format { get; set; }

        internal string Shape(string value, out string error)
        {
            error = null;
            string v = value ?? string.Empty;
            if (Trim) v = v.Trim();
            if (RemoveSpaces) v = v.Replace(" ", string.Empty);
            if (!string.IsNullOrEmpty(RemoveChars))
            {
                var sb = new StringBuilder(v.Length);
                foreach (char c in v)
                    if (RemoveChars.IndexOf(c) < 0) sb.Append(c);
                v = sb.ToString();
            }
            if (v.Length == 0) return v;

            if (CustomerLabelFormat.IsIntType(Type))
            {
                int n;
                if (!int.TryParse(v, NumberStyles.None, CultureInfo.InvariantCulture, out n))
                {
                    error = "không phải số nguyên: '" + v + "'";
                    return string.Empty;
                }
                v = n.ToString(CultureInfo.InvariantCulture);
            }
            else if (CustomerLabelFormat.IsDateType(Type) && !string.IsNullOrWhiteSpace(Format))
            {
                DateTime d;
                try
                {
                    if (!DateTime.TryParseExact(v, Format.Trim(), CultureInfo.InvariantCulture, DateTimeStyles.None, out d))
                    {
                        error = "ngày không đúng định dạng " + Format + ": '" + v + "'";
                        return string.Empty;
                    }
                }
                catch (FormatException)
                {
                    error = "Format DATE không hợp lệ: " + Format;
                    return string.Empty;
                }
                v = d.ToString("yyyy-MM-dd", CultureInfo.InvariantCulture);
            }
            return v;
        }
    }

    /// <summary>Kết quả tách tem: các trường chuẩn + vai trò (FCC / CUSTOMER).</summary>
    public sealed class ParsedLabel
    {
        private readonly Dictionary<string, string> _values;

        public ParsedLabel(string formatName, string role, IDictionary<string, string> values, string pairing = null)
        {
            FormatName = formatName ?? string.Empty;
            Role = role ?? string.Empty;
            _values = new Dictionary<string, string>(values ?? new Dictionary<string, string>(), StringComparer.OrdinalIgnoreCase);
            string configuredPairing = string.IsNullOrWhiteSpace(pairing) ? LabelPairing.Auto : pairing.Trim().ToUpperInvariant();
            // Resolve legacy AUTO once at parse time. All consumers read the same
            // actual pairing value from ParsedLabel instead of re-inferring it.
            Pairing = configuredPairing == LabelPairing.Auto
                ? (Has(LabelKey.OrderNo) ? LabelPairing.PoPart : LabelPairing.Lot)
                : configuredPairing;
        }

        public string FormatName { get; private set; }
        public string Role { get; private set; }
        public string Pairing { get; private set; }

        /// <summary>
        /// Compatibility alias. Pairing is already resolved when ParsedLabel is created:
        /// PO_PART, LOT, or an unsupported value which callers must reject.
        /// </summary>
        public string EffectivePairing { get { return Pairing; } 
        }

        public IDictionary<string, string> Values { get { return _values; } }

        public bool IsRole(string role)
        {
            return string.Equals(Role, role, StringComparison.OrdinalIgnoreCase);
        }

        public bool Has(string key)
        {
            string v;
            return _values.TryGetValue(key, out v) && v.Length > 0;
        }

        public string Get(string key)
        {
            string v;
            return _values.TryGetValue(key, out v) ? v : string.Empty;
        }

        public bool TryGetInt(string key, out int value)
        {
            return int.TryParse(Get(key), NumberStyles.None, CultureInfo.InvariantCulture, out value);
        }

    }
}
