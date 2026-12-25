using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using Newtonsoft.Json;
using Newtonsoft.Json.Linq;

namespace PCTP.Shared.Labels
{
    /// <summary>Một dòng nội dung HU: một LOT + Quantity + Uom (UNIFIED_LABEL_STANDARD.md §2.2, §4.1).</summary>
    public sealed class FvnLabelContent
    {
        public FvnLabelContent() { }
        public FvnLabelContent(string lotNo, decimal quantity, string uom) { LotNo = lotNo; Quantity = quantity; Uom = uom; }
        public string LotNo { get; set; }
        public decimal Quantity { get; set; }
        public string Uom { get; set; }
    }

    /// <summary>Snapshot bất biến trong QR FVN (UNIFIED_LABEL_STANDARD.md §4.1): PartNo/Site cấp HU, LOT/Qty/Uom theo từng dòng <see cref="Contents"/>.</summary>
    public sealed class FvnLabelSnapshot
    {
        public string LabelId { get; set; }
        /// <summary>COMPONENT / WIP / FG.</summary>
        public string LabelCategory { get; set; }
        /// <summary>CARTON / PALLET.</summary>
        public string LabelType { get; set; }
        public string PartNo { get; set; }
        public string Site { get; set; }
        /// <summary>Một hoặc nhiều dòng LOT. HU một LOT vẫn có đúng một phần tử; không có lotNo đơn lẻ ở cấp HU.</summary>
        public IList<FvnLabelContent> Contents { get; set; } = new List<FvnLabelContent>();
        /// <summary>Tùy chọn. UTC.</summary>
        public DateTime? IssuedAtUtc { get; set; }
        /// <summary>Tùy chọn, phải đi cặp với PackageSpecVersion.</summary>
        public string PackageSpecCode { get; set; }
        public string PackageSpecVersion { get; set; }
        /// <summary>
        /// Không đưa vào QR. Đặt true cho HU linh kiện một LOT sinh ra từ tách/ghép (không có PackageSpec) để dùng dạng rút gọn FVN3C|
        /// (&lt;=120 ký tự): giữ dạng compact cho tem một LOT; payload dài hơn dùng FVN3R|LabelId. Các caller SQL hỗ trợ tối đa <see cref="MaxQrLength"/>.
        /// </summary>
        public bool PreferCompactComponent { get; set; }
        /// <summary>Không đưa vào QR. Đặt true khi nội dung không nằm vừa FVN3C|: QR in ra (và lưu làm QrPayload) chỉ là FVN3R|LabelId,
        /// còn Part/LOT/số lượng nằm trong FVN_HandlingUnit/Content. Chỉ cho tem linh kiện CARTON.</summary>
        public bool UseReference { get; set; }

        /// <summary>Tổng Quantity khi mọi dòng cùng Uom; null khi nhiều Uom (không được cộng thành tổng giả, §4.3).</summary>
        public decimal? TotalQuantity
        {
            get
            {
                if (Contents == null || Contents.Count == 0) return null;
                string uom = Contents[0] == null ? null : Contents[0].Uom;
                decimal sum = 0m;
                foreach (var c in Contents)
                {
                    if (c == null || !string.Equals(c.Uom, uom, StringComparison.Ordinal)) return null;
                    sum += c.Quantity;
                }
                return sum;
            }
        }
    }

    /// <summary>
    /// Bộ mã hóa/giải mã DUY NHẤT cho JSON FVN v3 cũ và compact <c>FVN3C|</c> của tem COMPONENT/CARTON một LOT.
    /// Parser chặt: không fallback sang grammar cũ (FVN|LOT|STT, FVN1|, FVNFG|, FVN-HU: ...), không đoán, không parse gần đúng.
    /// Chưa hỗ trợ trường "signature": chính sách ký chưa được chốt (§14), nên trường lạ — kể cả signature — bị từ chối.
    /// </summary>
    public static class FvnLabelCodec
    {
        public const string Prefix = "FVN|";
        /// <summary>Compact v3 form for one-LOT COMPONENT/CARTON PO labels. Fields are LabelId|Site|PartNo|LotNo|Qty|Uom.</summary>
        public const string CompactComponentPrefix = "FVN3C|";
        public const string Schema = "FVN";
        /// <summary>Tem tham chiếu linh kiện: FVN3R|LabelId. Không giải mã offline được; tra nội dung trong DB.</summary>
        public const string ReferencePrefix = "FVN3R|";
        /// <summary>Tem tham chiếu thành phẩm / bán thành phẩm, dùng khi JSON vượt <see cref="MaxQrLength"/>.</summary>
        public const string FgReferencePrefix = "FVN3RF|";
        public const string WipReferencePrefix = "FVN3RW|";

        public static bool TryParseReference(string raw, out string labelId)
        {
            string category;
            return TryParseReference(raw, out labelId, out category);
        }

        public static bool TryParseReference(string raw, out string labelId, out string labelCategory)
        {
            string text = (raw ?? string.Empty).Trim();
            foreach (string category in new[] { CategoryComponent, CategoryFg, CategoryWip })
            {
                string prefix = ReferencePrefixFor(category);
                if (!text.StartsWith(prefix, StringComparison.Ordinal)) continue;
                labelId = text.Substring(prefix.Length);
                labelCategory = category;
                if (IsValidLabelId(labelId)) return true;
                break;
            }
            labelId = null;
            labelCategory = null;
            return false;
        }

        /// <summary>Compact một LOT của thành phẩm / bán thành phẩm: cùng 7 trường như FVN3C|, nội dung vẫn nằm trong QR.</summary>
        public const string CompactFgPrefix = "FVN3CF|";
        public const string CompactWipPrefix = "FVN3CW|";

        public static string CompactPrefixFor(string labelCategory)
        {
            return labelCategory == CategoryFg ? CompactFgPrefix
                : labelCategory == CategoryWip ? CompactWipPrefix : CompactComponentPrefix;
        }

        private static string CompactCategory(string text)
        {
            foreach (string category in new[] { CategoryComponent, CategoryFg, CategoryWip })
                if (text.StartsWith(CompactPrefixFor(category), StringComparison.Ordinal)) return category;
            return null;
        }

        public static bool IsCompact(string raw) { return CompactCategory((raw ?? string.Empty).Trim()) != null; }

        /// <summary>Chuỗi có hình thức tem FVN (JSON, compact hoặc tham chiếu); chưa nói là hợp lệ.</summary>
        public static bool IsEnvelope(string raw)
        {
            string text = (raw ?? string.Empty).Trim();
            return text.StartsWith(Prefix, StringComparison.OrdinalIgnoreCase) || IsCompact(text) || IsReference(text);
        }

        public static string ReferencePrefixFor(string labelCategory)
        {
            return labelCategory == CategoryFg ? FgReferencePrefix
                : labelCategory == CategoryWip ? WipReferencePrefix : ReferencePrefix;
        }

        public static bool IsReference(string raw) { string id; return TryParseReference(raw, out id); }
        public const int Version = 3;
        /// <summary>Độ dài tối đa chuỗi QR = 850 ký tự (nvarchar(850) = 1700 byte, giới hạn khoá index nonclustered/UNIQUE của SQL Server). Payload v3 tối đa lý thuyết ~759 ký tự, điển hình ~270; cột/tham số 120 cũ KHÔNG đủ. Đổi giá trị này phải đổi cả @QrWidth trong migration 375 (FvnQrV3ColumnWidth).</summary>
        public const int MaxQrLength = 850;

        public const string CategoryComponent = "COMPONENT";
        public const string CategoryWip = "WIP";
        public const string CategoryFg = "FG";
        public const string TypeCarton = "CARTON";
        public const string TypePallet = "PALLET";

        public const int MaxPartNoLength = 60;
        public const int MaxLotNoLength = 120;
        public const int MaxUomLength = 16;
        public const int MaxSiteLength = 16;
        public const int MaxPackageSpecLength = 40;
        public const decimal MaxQuantity = 9999999999m;
        public const int MaxQuantityScale = 4;
        /// <summary>Giới hạn mềm số dòng LOT trong một QR; giới hạn thực là <see cref="MaxQrLength"/> (Encode/Decode đều kiểm tra).</summary>
        public const int MaxContents = 30;

        private static readonly HashSet<string> RequiredFields = new HashSet<string>(StringComparer.Ordinal)
        { "schema", "version", "labelId", "labelCategory", "labelType", "partNo", "site", "contents" };

        private static readonly HashSet<string> ContentFields = new HashSet<string>(StringComparer.Ordinal)
        { "lotNo", "quantity", "uom" };

        private static readonly HashSet<string> OptionalFields = new HashSet<string>(StringComparer.Ordinal)
        { "issuedAt", "packageSpecCode", "packageSpecVersion" };

        // ---------------------------------------------------------------- Encode

        public static string Encode(FvnLabelSnapshot s)
        {
            string error;
            if (!TryValidate(s, out error)) throw new ArgumentException(error, "s");

            if (s.UseReference)
            {
                if (s.LabelType != TypeCarton)
                    throw new ArgumentException("QR tham chiếu chỉ dùng cho tem CARTON.", "s");
                return ReferencePrefixFor(s.LabelCategory) + s.LabelId;
            }

            if (CanEncodeCompactComponent(s))
            {
                var content = s.Contents[0];
                return CompactPrefixFor(s.LabelCategory) + string.Join("|", s.LabelId, s.Site, s.PartNo, content.LotNo,
                    FormatQuantity(content.Quantity), content.Uom);
            }

            var sb = new StringBuilder(256);
            using (var sw = new StringWriter(sb, CultureInfo.InvariantCulture))
            using (var w = new JsonTextWriter(sw) { Formatting = Formatting.None })
            {
                w.WriteStartObject();
                w.WritePropertyName("schema"); w.WriteValue(Schema);
                w.WritePropertyName("version"); w.WriteValue(Version);
                w.WritePropertyName("labelId"); w.WriteValue(s.LabelId);
                w.WritePropertyName("labelCategory"); w.WriteValue(s.LabelCategory);
                w.WritePropertyName("labelType"); w.WriteValue(s.LabelType);
                w.WritePropertyName("partNo"); w.WriteValue(s.PartNo);
                w.WritePropertyName("site"); w.WriteValue(s.Site);
                w.WritePropertyName("contents");
                w.WriteStartArray();
                foreach (var c in s.Contents)
                {
                    w.WriteStartObject();
                    w.WritePropertyName("lotNo"); w.WriteValue(c.LotNo);
                    w.WritePropertyName("quantity"); w.WriteRawValue(FormatQuantity(c.Quantity));
                    w.WritePropertyName("uom"); w.WriteValue(c.Uom);
                    w.WriteEndObject();
                }
                w.WriteEndArray();
                if (s.IssuedAtUtc.HasValue)
                {
                    w.WritePropertyName("issuedAt");
                    w.WriteValue(s.IssuedAtUtc.Value.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture));
                }
                if (s.PackageSpecCode != null)
                {
                    w.WritePropertyName("packageSpecCode"); w.WriteValue(s.PackageSpecCode);
                    w.WritePropertyName("packageSpecVersion"); w.WriteValue(s.PackageSpecVersion);
                }
                w.WriteEndObject();
            }
            string qr = Prefix + Base64UrlEncode(new UTF8Encoding(false).GetBytes(sb.ToString()));
            if (qr.Length > MaxQrLength) throw new ArgumentException("QR FVN vượt quá " + MaxQrLength + " ký tự.", "s");
            return qr;
        }

        /// <summary>Số theo JSON: dấu '.' bất biến, bỏ số 0 thừa ở phần thập phân (100 → 100, 12.50 → 12.5).</summary>
        public static string FormatQuantity(decimal q)
        {
            decimal n = q / 1.000000000000000000000000000000000m;
            return n.ToString(CultureInfo.InvariantCulture);
        }

        // ---------------------------------------------------------------- Decode

        public static bool TryDecode(string raw, out FvnLabelSnapshot snapshot, out string error)
        {
            snapshot = null; error = null;
            string text = (raw ?? string.Empty).Trim();
            if (text.Length == 0) { error = "QR trống."; return false; }
            if (text.Length > MaxQrLength) { error = "QR vượt quá " + MaxQrLength + " ký tự."; return false; }
            if (text.StartsWith(ReferencePrefix, StringComparison.Ordinal) || text.StartsWith(FgReferencePrefix, StringComparison.Ordinal)
                || text.StartsWith(WipReferencePrefix, StringComparison.Ordinal))
            { error = "QR tham chiếu FVN3R chỉ mang LabelId; phải tra nội dung trong cơ sở dữ liệu."; return false; }
            if (CompactCategory(text) != null)
                return TryDecodeCompactComponent(text, out snapshot, out error);
            if (!text.StartsWith(Prefix, StringComparison.Ordinal))
            { error = "Không phải QR FVN v3: thiếu tiền tố \"" + Prefix + "\" (tem/QR cũ không còn được hỗ trợ)."; return false; }

            string body = text.Substring(Prefix.Length);
            byte[] bytes;
            if (!TryBase64UrlDecode(body, out bytes)) { error = "QR FVN không phải Base64URL hợp lệ (không padding)."; return false; }

            string json;
            try { json = new UTF8Encoding(false, true).GetString(bytes); }
            catch (ArgumentException) { error = "Payload QR FVN không phải UTF-8 hợp lệ."; return false; }

            JObject obj;
            try
            {
                using (var jr = new JsonTextReader(new StringReader(json))
                { DateParseHandling = DateParseHandling.None, FloatParseHandling = FloatParseHandling.Decimal })
                {
                    var token = JToken.ReadFrom(jr, new JsonLoadSettings { DuplicatePropertyNameHandling = DuplicatePropertyNameHandling.Error });
                    if (jr.Read()) { error = "Payload QR FVN có dữ liệu thừa sau JSON."; return false; }
                    obj = token as JObject;
                }
            }
            catch (JsonException) { error = "Payload QR FVN không phải JSON hợp lệ (hoặc trùng tên trường)."; return false; }
            if (obj == null) { error = "Payload QR FVN phải là JSON object."; return false; }

            foreach (var p in obj.Properties())
            {
                if (p.Name == "lotNo" || p.Name == "quantity" || p.Name == "uom")
                { error = "Payload QR FVN không được có " + p.Name + " ở cấp HU; LOT/quantity/uom phải nằm trong contents[]."; return false; }
                if (!RequiredFields.Contains(p.Name) && !OptionalFields.Contains(p.Name))
                { error = "Payload QR FVN có trường không thuộc contract v3: " + p.Name + "."; return false; }
            }
            foreach (string f in RequiredFields)
                if (obj[f] == null) { error = "Payload QR FVN thiếu trường bắt buộc: " + f + "."; return false; }

            string schema;
            if (!TryString(obj, "schema", 3, out schema, out error)) return false;
            if (!string.Equals(schema, Schema, StringComparison.Ordinal)) { error = "schema phải là \"FVN\"."; return false; }

            JToken ver = obj["version"];
            if (ver.Type != JTokenType.Integer || !object.Equals(ver.Value<long>(), (long)Version))
            { error = "version phải là số nguyên " + Version + "; consumer không hỗ trợ version khác."; return false; }

            var s = new FvnLabelSnapshot();
            string labelId;
            if (!TryString(obj, "labelId", 36, out labelId, out error)) return false;
            s.LabelId = labelId;
            return Finish(obj, s, out snapshot, out error);
        }

        private static bool CanEncodeCompactComponent(FvnLabelSnapshot s)
        {
            if (s.LabelType != TypeCarton || s.Contents.Count != 1 || s.IssuedAtUtc.HasValue) return false;
            // Linh kiện: có PackageSpec hoặc bật cờ. Thành phẩm/WIP: chỉ khi bật cờ (Issuer bật lúc phát hành).
            if (!s.PreferCompactComponent && (s.LabelCategory != CategoryComponent || s.PackageSpecCode == null)) return false;
            return HasCompactComponentFields(s);
        }

        private static bool HasCompactComponentFields(FvnLabelSnapshot s)
        {
            return IsCompactToken(s.LabelId, 36) && IsCompactToken(s.Site, MaxSiteLength) &&
                   IsCompactToken(s.PartNo, MaxPartNoLength, " /") && IsCompactToken(s.Contents[0].LotNo, MaxLotNoLength, " /") &&
                   IsCompactToken(FormatQuantity(s.Contents[0].Quantity), 20) &&
                   IsCompactToken(s.Contents[0].Uom, MaxUomLength);
        }

        private static bool TryDecodeCompactComponent(string text, out FvnLabelSnapshot snapshot, out string error)
        {
            snapshot = null; error = null;
            string[] fields = text.Split('|');
            string category = CompactCategory(text);
            if (fields.Length != 7 || category == null || fields[0] + "|" != CompactPrefixFor(category))
            { error = "QR FVN3C phải có LabelId, Site, PartNo, LotNo, Qty và Uom."; return false; }
            decimal quantity;
            if (!decimal.TryParse(fields[5], NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out quantity))
            { error = "Qty trong QR FVN3C không hợp lệ."; return false; }
            if (!string.Equals(fields[5], FormatQuantity(quantity), StringComparison.Ordinal))
            { error = "Qty trong QR FVN3C không ở dạng chuẩn."; return false; }
            var s = new FvnLabelSnapshot
            {
                LabelId = fields[1], LabelCategory = category, PreferCompactComponent = category != CategoryComponent, LabelType = TypeCarton,
                Site = fields[2], PartNo = fields[3],
                Contents = new List<FvnLabelContent> { new FvnLabelContent(fields[4], quantity, fields[6]) }
            };
            if (!TryValidate(s, out error)) return false;
            if (!HasCompactComponentFields(s))
            { error = "QR FVN3C chứa trường rỗng, ký tự không hỗ trợ hoặc không đúng tem COMPONENT/CARTON một LOT."; return false; }
            snapshot = s;
            return true;
        }

        private static bool IsCompactToken(string value, int maxLength, string extra = "")
        {
            if (string.IsNullOrEmpty(value) || value.Length > maxLength || value != value.Trim()) return false;
            foreach (char c in value)
                if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || extra.IndexOf(c) >= 0))
                    return false;
            return true;
        }

        private static bool Finish(JObject obj, FvnLabelSnapshot s, out FvnLabelSnapshot snapshot, out string error)
        {
            snapshot = null;
            string v;
            if (!TryString(obj, "labelCategory", 16, out v, out error)) return false; s.LabelCategory = v;
            if (!TryString(obj, "labelType", 16, out v, out error)) return false; s.LabelType = v;
            if (!TryString(obj, "partNo", MaxPartNoLength, out v, out error)) return false; s.PartNo = v;
            if (!TryString(obj, "site", MaxSiteLength, out v, out error)) return false; s.Site = v;

            JArray arr = obj["contents"] as JArray;
            if (arr == null) { error = "contents phải là mảng JSON."; return false; }
            if (arr.Count == 0) { error = "contents không được rỗng."; return false; }
            if (arr.Count > MaxContents) { error = "contents tối đa " + MaxContents + " dòng LOT."; return false; }
            foreach (JToken item in arr)
            {
                JObject co = item as JObject;
                if (co == null) { error = "Mỗi phần tử contents phải là JSON object."; return false; }
                foreach (var cp in co.Properties())
                    if (!ContentFields.Contains(cp.Name)) { error = "contents[] có trường không thuộc contract v3: " + cp.Name + "."; return false; }
                foreach (string f in ContentFields)
                    if (co[f] == null) { error = "contents[] thiếu trường bắt buộc: " + f + "."; return false; }

                var c = new FvnLabelContent();
                if (!TryString(co, "lotNo", MaxLotNoLength, out v, out error)) return false; c.LotNo = v;
                if (!TryString(co, "uom", MaxUomLength, out v, out error)) return false; c.Uom = v;
                JToken q = co["quantity"];
                if (q.Type != JTokenType.Integer && q.Type != JTokenType.Float)
                { error = "quantity phải là JSON number."; return false; }
                try { c.Quantity = q.Value<decimal>(); }
                catch (Exception) { error = "quantity không hợp lệ."; return false; }
                s.Contents.Add(c);
            }

            JToken issued = obj["issuedAt"];
            if (issued != null)
            {
                DateTime dt;
                if (issued.Type != JTokenType.String || !TryParseUtc(issued.Value<string>(), out dt))
                { error = "issuedAt phải là ISO-8601 UTC dạng yyyy-MM-ddTHH:mm:ssZ."; return false; }
                s.IssuedAtUtc = dt;
            }
            bool hasCode = obj["packageSpecCode"] != null, hasVer = obj["packageSpecVersion"] != null;
            if (hasCode != hasVer) { error = "packageSpecCode và packageSpecVersion phải đi cùng nhau."; return false; }
            if (hasCode)
            {
                if (!TryString(obj, "packageSpecCode", MaxPackageSpecLength, out v, out error)) return false; s.PackageSpecCode = v;
                if (!TryString(obj, "packageSpecVersion", MaxPackageSpecLength, out v, out error)) return false; s.PackageSpecVersion = v;
            }

            if (!TryValidate(s, out error)) return false;
            snapshot = s;
            return true;
        }

        // ---------------------------------------------------------------- Validate

        /// <summary>Kiểm tra ngữ nghĩa snapshot (dùng chung cho Encode và Decode).</summary>
        public static bool TryValidate(FvnLabelSnapshot s, out string error)
        {
            error = null;
            if (s == null) { error = "Thiếu snapshot."; return false; }
            if (!IsValidLabelId(s.LabelId)) { error = "labelId phải là ULID (26 ký tự, in hoa) hoặc UUID (chữ thường, có gạch)."; return false; }
            if (s.LabelCategory != CategoryComponent && s.LabelCategory != CategoryWip && s.LabelCategory != CategoryFg)
            { error = "labelCategory phải là COMPONENT, WIP hoặc FG."; return false; }
            if (s.LabelType != TypeCarton && s.LabelType != TypePallet) { error = "labelType phải là CARTON hoặc PALLET."; return false; }
            if (!IsCleanText(s.PartNo, MaxPartNoLength)) { error = "partNo không hợp lệ."; return false; }
            if (!IsCleanText(s.Site, MaxSiteLength)) { error = "site không hợp lệ."; return false; }
            if (s.Contents == null || s.Contents.Count == 0) { error = "contents không được rỗng."; return false; }
            if (s.Contents.Count > MaxContents) { error = "contents tối đa " + MaxContents + " dòng LOT."; return false; }
            var seenLots = new HashSet<string>(StringComparer.Ordinal);
            foreach (var c in s.Contents)
            {
                if (c == null) { error = "contents có phần tử null."; return false; }
                if (!IsCleanText(c.LotNo, MaxLotNoLength)) { error = "lotNo không hợp lệ."; return false; }
                if (!IsCleanText(c.Uom, MaxUomLength)) { error = "uom không hợp lệ."; return false; }
                if (c.Quantity <= 0m || c.Quantity > MaxQuantity) { error = "quantity phải > 0 và ≤ " + MaxQuantity.ToString(CultureInfo.InvariantCulture) + "."; return false; }
                // decimal(19,6) từ SQL mang scale 6 (10.000000): bỏ số 0 cuối trước khi kiểm.
                if (Scale(c.Quantity / 1.000000000000000000000000000000000m) > MaxQuantityScale) { error = "quantity tối đa " + MaxQuantityScale + " chữ số thập phân."; return false; }
                // §4.3: một LOT không lặp trong cùng HU (chặt hơn khoá (HU, LOT, Uom) của HANDLING_UNIT_LIFECYCLE §2).
                if (!seenLots.Add(c.LotNo)) { error = "lotNo '" + c.LotNo + "' lặp trong contents; phải cộng gộp thành một dòng trước khi phát hành."; return false; }
            }
            if ((s.PackageSpecCode == null) != (s.PackageSpecVersion == null)) { error = "PackageSpecCode và PackageSpecVersion phải đi cùng nhau."; return false; }
            if (s.PackageSpecCode != null && (!IsCleanText(s.PackageSpecCode, MaxPackageSpecLength) || !IsCleanText(s.PackageSpecVersion, MaxPackageSpecLength)))
            { error = "PackageSpec Code/Version không hợp lệ."; return false; }
            return true;
        }

        /// <summary>
        /// Định dạng LabelId. Tài liệu chuẩn còn để ngỏ "ULID hoặc UUID, chốt casing" (§3): tạm chấp nhận hai dạng
        /// chuẩn hoá duy nhất (ULID in hoa Crockford, UUID chữ thường). Đổi quyết định ở ĐÚNG một chỗ này.
        /// </summary>
        public static bool IsValidLabelId(string id)
        {
            if (id == null) return false;
            if (id.Length == 26)
            {
                if (id[0] > '7') return false; // ULID: 48-bit timestamp nên ký tự đầu ≤ 7
                const string crockford = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
                foreach (char c in id) if (crockford.IndexOf(c) < 0) return false;
                return true;
            }
            if (id.Length == 36)
            {
                Guid g;
                return Guid.TryParseExact(id, "D", out g) && g != Guid.Empty && id == g.ToString("D");
            }
            return false;
        }

        private static bool IsCleanText(string s, int max)
        {
            if (string.IsNullOrEmpty(s) || s.Length > max || s != s.Trim()) return false;
            foreach (char c in s) if (char.IsControl(c)) return false;
            return true;
        }

        private static int Scale(decimal d) { return (decimal.GetBits(d)[3] >> 16) & 0xFF; }

        private static bool TryString(JObject obj, string name, int max, out string value, out string error)
        {
            value = null; error = null;
            JToken t = obj[name];
            if (t == null || t.Type != JTokenType.String) { error = name + " phải là chuỗi."; return false; }
            value = t.Value<string>();
            if (value.Length == 0 || value.Length > max) { error = name + " trống hoặc dài quá " + max + " ký tự."; return false; }
            return true;
        }

        private static bool TryParseUtc(string s, out DateTime dt)
        {
            dt = default(DateTime);
            if (string.IsNullOrEmpty(s) || s.Length != 20 || s[19] != 'Z') return false;
            return DateTime.TryParseExact(s, "yyyy-MM-dd'T'HH:mm:ss'Z'", CultureInfo.InvariantCulture,
                DateTimeStyles.AssumeUniversal | DateTimeStyles.AdjustToUniversal, out dt);
        }

        // ---------------------------------------------------------------- Base64URL (RFC 4648 §5, không padding)

        public static string Base64UrlEncode(byte[] data)
        {
            return Convert.ToBase64String(data).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        }

        public static bool TryBase64UrlDecode(string s, out byte[] data)
        {
            data = null;
            if (string.IsNullOrEmpty(s) || s.Length % 4 == 1) return false;
            foreach (char c in s)
            {
                bool ok = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' || c == '_';
                if (!ok) return false; // gồm '=', '+', '/', khoảng trắng
            }
            string b64 = s.Replace('-', '+').Replace('_', '/');
            switch (b64.Length % 4) { case 2: b64 += "=="; break; case 3: b64 += "="; break; }
            try { data = Convert.FromBase64String(b64); }
            catch (FormatException) { return false; }
            // Canonical: chặn bit thừa ở ký tự cuối làm một payload có nhiều chuỗi QR khác nhau.
            return Base64UrlEncode(data) == s;
        }
    }
}
