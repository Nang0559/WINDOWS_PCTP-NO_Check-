using System;
using System.Collections.Generic;

namespace PCTP.Shared.Labels
{
    /// <summary>Cổng cấp LabelId (UNIFIED_LABEL_STANDARD.md §3). Cài đặt thật gọi MES.usp_FVN_Label_Allocate (374).</summary>
    public interface ILabelIdAllocator
    {
        /// <summary>Cùng idempotencyKey + cùng Site/Category/Type phải trả đúng LabelId đã cấp; không bao giờ cấp ID thứ hai.</summary>
        string Allocate(string siteCode, string labelCategory, string labelType, string idempotencyKey, string actorCode);
    }

    /// <summary>Kết quả phát hành một tem: snapshot, chuỗi QR v3 và nội dung in, cùng một nguồn (acceptance #22).</summary>
    public sealed class FvnIssuedLabel
    {
        public FvnLabelSnapshot Snapshot { get; internal set; }
        public string QrText { get; internal set; }
        public FvnLabelPrintModel PrintModel { get; internal set; }
    }

    /// <summary>
    /// Điểm phát hành tem ORIGINAL DUY NHẤT phía C#: xin LabelId từ allocator dùng chung, dựng snapshot, mã hóa QR
    /// FVN v3 (compact cho tem PO COMPONENT/CARTON một LOT, JSON cho các loại khác) bằng <see cref="FvnLabelCodec"/>. SQL không dựng QR. REPRINT không đi qua đây
    /// (dùng <see cref="FvnLabelPrintTable.BuildFromQr"/> để giữ nguyên LabelId/payload).
    /// </summary>
    public static class FvnLabelIssuer
    {
        /// <summary>Tem carton tách/ghép/đóng gói (mọi loại) dài hơn mức này dùng tem tham chiếu để QR in ra còn gọn, dễ quét.</summary>
        public const int CompactQrMaxLength = 120;

        public static FvnIssuedLabel Issue(
            ILabelIdAllocator allocator, string site, string labelCategory, string labelType, string partNo,
            IEnumerable<FvnLabelContent> sourceLines, string idempotencyKey, string actorCode,
            string packageSpecCode = null, string packageSpecVersion = null, DateTime? issuedAtUtc = null,
            bool shortQr = false, bool preferCompact = false)
        {
            if (allocator == null) throw new ArgumentNullException("allocator");
            if (string.IsNullOrWhiteSpace(idempotencyKey)) throw new ArgumentException("Thiếu khóa idempotency.", "idempotencyKey");
            if (string.IsNullOrWhiteSpace(actorCode)) throw new ArgumentException("Thiếu actor.", "actorCode");

            var snapshot = new FvnLabelSnapshot
            {
                LabelCategory = labelCategory,
                LabelType = labelType,
                PartNo = partNo == null ? null : partNo.Trim(),
                Site = site == null ? null : site.Trim(),
                Contents = Normalize(sourceLines),
                IssuedAtUtc = issuedAtUtc,
                PackageSpecCode = packageSpecCode,
                PackageSpecVersion = packageSpecVersion,
                PreferCompactComponent = shortQr
            };

            // Kiểm contract TRƯỚC khi cấp ID để dữ liệu sai không đốt một LabelId (ID không tái sử dụng).
            snapshot.LabelId = "00000000-0000-0000-0000-000000000001";
            string error;
            if (!FvnLabelCodec.TryValidate(snapshot, out error)) throw new ArgumentException(error);

            // Tem carton tách/ghép/đóng gói (COMPONENT/WIP/FG): ưu tiên compact (<=120); không vừa (nhiều LOT, ký tự lạ, quá dài) thì dùng tham chiếu.
            // Tem PO và đầu ra sản xuất KHÔNG bật shortQr: SQL đối chiếu nội dung trong QR nên không nhận tem tham chiếu.
            // Không chặn việc tạo tem vì độ dài. Thử với LabelId dài nhất (36) trước khi cấp ID.
            if (shortQr && labelType == FvnLabelCodec.TypeCarton)
            {
                string probe = FvnLabelCodec.ReferencePrefixFor(labelCategory);
                try { probe = FvnLabelCodec.Encode(snapshot); }
                catch (ArgumentException) { /* JSON vượt 850: dùng tham chiếu */ }
                snapshot.UseReference = !FvnLabelCodec.IsCompact(probe)
                    || probe.Length > CompactQrMaxLength;
            }
            else if (labelType == FvnLabelCodec.TypeCarton)
            {
                // Thành phẩm/WIP một LOT: QR gọn FVN3CF|/FVN3CW|. Nhiều LOT giữ JSON (Encode tự bỏ qua compact).
                snapshot.PreferCompactComponent = preferCompact || labelCategory != FvnLabelCodec.CategoryComponent;
                // Đã qua TryValidate, nên Encode chỉ còn có thể lỗi vì QR vượt MaxQrLength.
                try { FvnLabelCodec.Encode(snapshot); }
                catch (ArgumentException) { snapshot.UseReference = true; }
            }

            string labelId = allocator.Allocate(snapshot.Site, labelCategory, labelType, idempotencyKey.Trim(), actorCode.Trim());
            if (!FvnLabelCodec.IsValidLabelId(labelId))
                throw new InvalidOperationException("Allocator trả LabelId sai định dạng: '" + labelId + "'.");
            snapshot.LabelId = labelId;

            FvnLabelPrintModel model = FvnLabelPrintModel.FromSnapshot(snapshot); // Encode + validate
            if (!model.MatchesQr(out error)) throw new InvalidOperationException(error);
            return new FvnIssuedLabel { Snapshot = snapshot, QrText = model.QrText, PrintModel = model };
        }

        /// <summary>Cộng gộp các dòng cùng LOT + Uom thành một dòng (§4.3); cùng LOT nhưng khác Uom bị từ chối vì QR cấm lặp lotNo.</summary>
        public static IList<FvnLabelContent> Normalize(IEnumerable<FvnLabelContent> lines)
        {
            if (lines == null) throw new ArgumentException("Thiếu nội dung LOT.", "lines");
            var result = new List<FvnLabelContent>();
            var index = new Dictionary<string, int>(StringComparer.Ordinal);
            foreach (FvnLabelContent c in lines)
            {
                if (c == null) throw new ArgumentException("Dòng LOT null.", "lines");
                string lot = c.LotNo == null ? null : c.LotNo.Trim();
                string uom = c.Uom == null ? null : c.Uom.Trim();
                if (string.IsNullOrEmpty(lot)) throw new ArgumentException("Dòng LOT thiếu lotNo.", "lines");
                int at;
                if (index.TryGetValue(lot, out at))
                {
                    if (!string.Equals(result[at].Uom, uom, StringComparison.Ordinal))
                        throw new ArgumentException("LOT '" + lot + "' xuất hiện với hai Uom khác nhau; không thể gộp.", "lines");
                    result[at].Quantity += c.Quantity;
                }
                else
                {
                    index[lot] = result.Count;
                    result.Add(new FvnLabelContent(lot, c.Quantity, uom));
                }
            }
            return result;
        }
    }
}
