using System;
using PCTP.Shared.Labels;

namespace PCTP.Shared
{
    /// <summary>Loại định danh mà một chuỗi QR đại diện.</summary>
    public enum QrKind
    {
        Unknown = 0,
        /// <summary>Tem linh kiện / LOT: <c>FVN|LOT|STT</c> (mới) hoặc <c>FVN1|LOT|STT</c> (cũ, vẫn đọc được).</summary>
        Component = 1,
        /// <summary>Tem thành phẩm / Handling Unit: <c>FVNFG|...</c> (mới) hoặc <c>FVN-HU:&lt;GUID&gt;</c> (cũ).</summary>
        FinishedGood = 2,
        /// <summary>Tem bán thành phẩm: <c>FVNWIP|...</c> (tên tiền tố đã chốt: FVNWIP, không phải FVNWWIP).</summary>
        SemiFinished = 3,
        /// <summary>QR palet / tem công đoạn: <c>FVN2|...</c>. Đã dùng, KHÔNG được cấp lại cho loại khác.</summary>
        PalletOrProcess = 4,
        /// <summary>Tem ghép LOT linh kiện dạng FVNG|id (định danh riêng, không phải LOT|STT).</summary>
        ComponentMergedLabel = 5
    }

    /// <summary>
    /// Bảng đăng ký tiền tố QR DUY NHẤT phía C#. Mọi nơi cần biết "QR này là loại gì" phải gọi class này,
    /// không tự <c>StartsWith("FVN1|")</c> / <c>LIKE 'FVN-HU:%'</c>. Phiên bản SQL tương ứng: <c>dbo.ufn_FVN_QrKind</c> (migration 348).
    /// Tiền tố cũ là alias: tem đã in ngoài thực tế vẫn phải đọc được cho tới khi hết tồn tem cũ.
    /// Lớp này CHỈ phân loại; không đổi tiền tố đang được sinh ra.
    /// </summary>
    public static class QrKindRegistry
    {
        private sealed class Entry
        {
            public readonly string Prefix; public readonly QrKind Kind; public readonly bool IsLegacy;
            public Entry(string prefix, QrKind kind, bool legacy) { Prefix = prefix; Kind = kind; IsLegacy = legacy; }
        }

        // Thứ tự không quan trọng vì mọi tiền tố đều kết thúc bằng '|' hoặc ':' nên không tiền tố nào là tiền tố con của tiền tố khác.
        private static readonly Entry[] Entries =
        {
            new Entry("FVN|",    QrKind.Component,       false),
            new Entry("FVN1|",   QrKind.Component,       true),
            new Entry("FVNFG|",  QrKind.FinishedGood,    false),
            new Entry("FVN-HU:", QrKind.FinishedGood,    true),
            new Entry("FVNWIP|", QrKind.SemiFinished,    false),
            new Entry("FVN2|",   QrKind.PalletOrProcess, false),
            new Entry("FVNG|",   QrKind.ComponentMergedLabel, true),
        };

        /// <summary>Phân loại QR theo tiền tố (không phân biệt hoa thường, bỏ khoảng trắng đầu/cuối).</summary>
        public static QrKind Classify(string raw)
        {
            bool legacy;
            return Classify(raw, out legacy);
        }

        public static QrKind Classify(string raw, out bool isLegacyPrefix)
        {
            isLegacyPrefix = false;
            string text = (raw ?? string.Empty).Trim();
            if (text.Length == 0) return QrKind.Unknown;
            string referenceId, referenceCategory;
            if (FvnLabelCodec.TryParseReference(text, out referenceId, out referenceCategory))
                return referenceCategory == FvnLabelCodec.CategoryFg ? QrKind.FinishedGood
                    : referenceCategory == FvnLabelCodec.CategoryWip ? QrKind.SemiFinished : QrKind.Component;
            // UNIFIED_LABEL_STANDARD §4: "FVN|" chỉ là envelope QR v3 (FVN|Base64URL(JSON)). Phân loại theo labelCategory đã giải mã;
            // envelope sai/không đọc được là Unknown, TUYỆT ĐỐI không rơi về khuôn lot|stt.
            if (FvnLabelCodec.IsEnvelope(text)) return ClassifyFvnV3(text);
            foreach (var e in Entries)
            {
                if (text.Length > e.Prefix.Length && text.StartsWith(e.Prefix, StringComparison.OrdinalIgnoreCase))
                { isLegacyPrefix = e.IsLegacy; return e.Kind; }
            }
            return QrKind.Unknown;
        }

        /// <summary>QR v3 hợp lệ → loại theo labelCategory (COMPONENT/FG/WIP); mọi trường hợp khác → Unknown.</summary>
        private static QrKind ClassifyFvnV3(string text)
        {
            FvnLabelSnapshot snapshot; string error;
            if (!FvnLabelCodec.TryDecode(text, out snapshot, out error)) return QrKind.Unknown;
            switch (snapshot.LabelCategory)
            {
                case FvnLabelCodec.CategoryComponent: return QrKind.Component;
                case FvnLabelCodec.CategoryFg: return QrKind.FinishedGood;
                case FvnLabelCodec.CategoryWip: return QrKind.SemiFinished;
                default: return QrKind.Unknown;
            }
        }

        /// <summary>Giải mã snapshot QR v3 (đọc offline). false nếu không phải envelope FVN v3 hợp lệ; không fallback grammar cũ.</summary>
        public static bool TryDecodeFvn(string raw, out FvnLabelSnapshot snapshot, out string error)
        {
            return FvnLabelCodec.TryDecode(raw, out snapshot, out error);
        }

        public static bool Is(string raw, QrKind kind) { return Classify(raw) == kind; }

        /// <summary>
        /// Công tắc phát hành: false (mặc định) = tem mới vẫn in tiền tố cũ (FVN1| / FVN-HU:); true = in tiền tố chuẩn (FVN| / FVNFG| / FVNWIP|).
        /// Chỉ bật sau khi mọi chỗ ĐỌC đã dùng registry và đã deploy. Nạp từ dbo.FVN_QrPrefix.IsEmitted khi khởi động.
        /// </summary>
        public static bool EmitCanonicalPrefixes { get; set; }

        private static readonly System.Collections.Generic.Dictionary<QrKind, bool> EmitByKind =
            new System.Collections.Generic.Dictionary<QrKind, bool>();

        /// <summary>
        /// Nạp công tắc phát hành theo từng loại từ dbo.FVN_QrPrefix (hàng KHÔNG phải alias cũ có IsEmitted=1 => loại đó in tiền tố chuẩn).
        /// Gọi lúc khởi động; loại không có trong bảng giữ nguyên hành vi cũ (in tiền tố cũ).
        /// </summary>
        public static void ApplyEmitState(System.Collections.Generic.IEnumerable<System.Collections.Generic.KeyValuePair<string, bool>> canonicalPrefixEmitted)
        {
            lock (EmitByKind)
            {
                EmitByKind.Clear();
                if (canonicalPrefixEmitted == null) return;
                foreach (var kv in canonicalPrefixEmitted)
                    foreach (var e in Entries)
                        if (!e.IsLegacy && string.Equals(e.Prefix, kv.Key, StringComparison.OrdinalIgnoreCase)) EmitByKind[e.Kind] = kv.Value;
            }
        }

        private static bool EmitsCanonical(QrKind kind)
        {
            lock (EmitByKind)
            {
                bool v;
                return EmitByKind.TryGetValue(kind, out v) ? v : EmitCanonicalPrefixes;
            }
        }

        /// <summary>Tiền tố dùng để IN tem mới của một loại, theo công tắc <see cref="EmitCanonicalPrefixes"/>.</summary>
        public static string EmitPrefix(QrKind kind)
        {
            if (EmitsCanonical(kind)) return CanonicalPrefix(kind);
            foreach (var e in Entries)
                if (e.Kind == kind && e.IsLegacy && e.Prefix.EndsWith("|", StringComparison.Ordinal))
                    return e.Prefix;
            throw new InvalidOperationException("Chưa bật phát hành tiền tố chuẩn cho loại QR " + kind + "; không có alias cũ tương thích để phát hành an toàn.");
        }

        /// <summary>Dựng QR tem: <c>&lt;tiền tố&gt;|&lt;mã lô&gt;|&lt;STT&gt;</c>, cùng khuôn cho mọi loại tem. Mã lô ghép (GH-...) đặt đúng vị trí mã lô.</summary>
        public static string FormatTem(QrKind kind, string lotCode, int temNo)
        {
            // FVN2| đã dùng cho QR palet / tem công đoạn: tuyệt đối không sinh tem lot|stt với tiền tố này.
            if (kind == QrKind.PalletOrProcess || kind == QrKind.ComponentMergedLabel || kind == QrKind.Unknown) throw new ArgumentOutOfRangeException("kind", "Loại QR này không được sinh theo khuôn lot|stt.");
            if (string.IsNullOrWhiteSpace(lotCode) || lotCode.IndexOf('|') >= 0 || temNo <= 0) throw new ArgumentException("Mã lô / số tem không hợp lệ.");
            string prefix = EmitPrefix(kind);
            if (string.Equals(prefix, FvnLabelCodec.Prefix, StringComparison.Ordinal))
                throw new InvalidOperationException("Tiền tố \"FVN|\" dành cho QR v3: phát hành tem phải đi qua FvnLabelIssuer, không dựng chuỗi lot|stt.");
            return prefix + lotCode.Trim() + "|" + temNo.ToString(System.Globalization.CultureInfo.InvariantCulture);
        }

        /// <summary>Tách <c>prefix|LOT|STT</c> (mọi tiền tố dạng '|' trừ FVN2|). STT = 0 khi QR cũ không mang số tem (FVN1|LOT).</summary>
        public static bool TryParseTem(string raw, out QrKind kind, out string lotCode, out int temNo)
        {
            kind = QrKind.Unknown; lotCode = string.Empty; temNo = 0;
            string text = (raw ?? string.Empty).Trim();
            // QR v3 không mang LOT|STT: không được đọc "FVN|<Base64URL>" như một mã lô.
            if (text.StartsWith(FvnLabelCodec.Prefix, StringComparison.OrdinalIgnoreCase)) return false;
            kind = Classify(text);
            if (kind == QrKind.Unknown || kind == QrKind.PalletOrProcess || kind == QrKind.ComponentMergedLabel) return false;
            int bar = text.IndexOf('|');
            if (bar < 0) return false; // FVN-HU:<GUID> không theo khuôn lot|stt
            string[] parts = text.Substring(bar + 1).Split('|');
            if (parts.Length > 2 || parts[0].Trim().Length == 0) return false;
            lotCode = parts[0].Trim();
            if (parts.Length == 2)
            {
                string t = parts[1].Trim();
                if (t.Length == 0 || t.Length > 9) return false;
                foreach (char c in t) if (c < '0' || c > '9') return false;
                if (!int.TryParse(t, out temNo) || temNo <= 0) return false;
            }
            return true;
        }

        /// <summary>Kiểm tra QR HU cũ FVN-HU:&lt;GUID&gt; hoặc QR LOT/STT chuẩn.</summary>
        public static bool TryParseHandlingUnitQr(string raw, out string lotCode, out int temNo, out Guid legacyHuUid)
        {
            lotCode = string.Empty; temNo = 0; legacyHuUid = Guid.Empty;
            string text = (raw ?? string.Empty).Trim();
            if (Classify(text) != QrKind.FinishedGood) return false;
            // QR FVN v3 (JSON, FVN3CF|, FVN3RF|) không mang LOT|STT; Classify đã kiểm hợp lệ, SQL đối chiếu HU.
            if (FvnLabelCodec.IsEnvelope(text)) return true;
            string legacyPrefix = null;
            foreach (var entry in Entries)
                if (entry.Kind == QrKind.FinishedGood && entry.IsLegacy) { legacyPrefix = entry.Prefix; break; }
            if (legacyPrefix != null && text.StartsWith(legacyPrefix, StringComparison.OrdinalIgnoreCase))
            {
                return text.Length == legacyPrefix.Length + 36
                    && Guid.TryParseExact(text.Substring(legacyPrefix.Length), "D", out legacyHuUid)
                    && legacyHuUid != Guid.Empty;
            }
            QrKind kind;
            return TryParseTem(text, out kind, out lotCode, out temNo) && kind == QrKind.FinishedGood && temNo > 0;
        }

        /// <summary>Định dạng FVN2|PalletNo.</summary>
        public static bool TryParsePalletNo(string raw, out string palletNo)
        {
            palletNo = string.Empty;
            string text = (raw ?? string.Empty).Trim();
            if (Classify(text) != QrKind.PalletOrProcess) return false;
            string prefix = CanonicalPrefix(QrKind.PalletOrProcess);
            palletNo = text.Substring(prefix.Length).Trim();
            return palletNo.Length > 0 && palletNo.IndexOf('|') < 0;
        }

        /// <summary>Định dạng tem công đoạn FVN2|LabelCode|LOT|OperationNo.</summary>
        public static bool TryParseProcessLabel(string raw, out string labelCode, out string lotCode, out string operationNo)
        {
            labelCode = lotCode = operationNo = string.Empty;
            string text = (raw ?? string.Empty).Trim();
            if (Classify(text) != QrKind.PalletOrProcess) return false;
            string[] parts = text.Split('|');
            if (parts.Length != 4 || parts[1].Length == 0 || parts[2].Length == 0 || parts[3].Length == 0
                || !parts[1].StartsWith("L", StringComparison.OrdinalIgnoreCase)) return false;
            labelCode = parts[1]; lotCode = parts[2]; operationNo = parts[3];
            return true;
        }

        /// <summary>Kiểm tra tem ghép linh kiện FVNG|&lt;id&gt;.</summary>
        public static bool IsMergedComponentLabel(string raw)
        {
            string text = (raw ?? string.Empty).Trim();
            if (Classify(text) != QrKind.ComponentMergedLabel) return false;
            string prefix = AcceptedPrefixes(QrKind.ComponentMergedLabel)[0];
            long id;
            return long.TryParse(text.Substring(prefix.Length), System.Globalization.NumberStyles.None,
                System.Globalization.CultureInfo.InvariantCulture, out id) && id > 0;
        }

        /// <summary>Gợi ý định dạng sinh từ registry để UI không tự ghi tiền tố.</summary>
        public static string FormatHint(QrKind kind)
        {
            if (kind == QrKind.PalletOrProcess) return CanonicalPrefix(kind) + "PalletNo hoặc " + CanonicalPrefix(kind) + "LabelCode|LOT|OperationNo";
            if (kind == QrKind.ComponentMergedLabel) return AcceptedPrefixes(kind)[0] + "ID";
            // UNIFIED_LABEL_STANDARD §4: tem linh kiện / WIP / thành phẩm chỉ có một định dạng QR FVN v3; không quảng bá alias cũ.
            if (kind == QrKind.FinishedGood) return FormatHintV3(FvnLabelCodec.CategoryFg);
            if (kind == QrKind.Component) return FormatHintV3(FvnLabelCodec.CategoryComponent);
            if (kind == QrKind.SemiFinished) return FormatHintV3(FvnLabelCodec.CategoryWip);
            return CanonicalPrefix(kind) + "LOT|STT";
        }

        /// <summary>Gợi ý định dạng QR FVN v3 cho người dùng; <paramref name="labelCategory"/> null = mọi loại.</summary>
        public static string FormatHintV3(string labelCategory)
        {
            string forms = FvnLabelCodec.Prefix + "<Base64URL JSON>";
            if (labelCategory == null || string.Equals(labelCategory, FvnLabelCodec.CategoryComponent, StringComparison.Ordinal))
                forms += " hoặc " + FvnLabelCodec.CompactComponentPrefix + "<LabelId|Site|Part|Lot|Qty|Uom> (COMPONENT/CARTON một LOT)";
            return "QR FVN v3 (" + forms + ", labelCategory " + (labelCategory ?? "COMPONENT/WIP/FG") + ")";
        }

        /// <summary>Mã lô ghép có tiền tố cố định <c>GH-</c>; LotNo thật không bao giờ bắt đầu bằng tiền tố này.</summary>
        public const string MergedLotPrefix = "GH-";
        public static bool IsMergedLotCode(string lotCode) { return lotCode != null && lotCode.StartsWith(MergedLotPrefix, StringComparison.Ordinal); }

        /// <summary>Tiền tố chuẩn (không phải alias) để SINH QR mới cho một loại.</summary>
        public static string CanonicalPrefix(QrKind kind)
        {
            foreach (var e in Entries) if (e.Kind == kind && !e.IsLegacy) return e.Prefix;
            throw new ArgumentOutOfRangeException("kind");
        }

        /// <summary>Mọi tiền tố đọc được của một loại (chuẩn + alias cũ), dùng khi cần lọc SQL.</summary>
        public static string[] AcceptedPrefixes(QrKind kind)
        {
            var list = new System.Collections.Generic.List<string>();
            foreach (var e in Entries) if (e.Kind == kind) list.Add(e.Prefix);
            return list.ToArray();
        }
    }
}
