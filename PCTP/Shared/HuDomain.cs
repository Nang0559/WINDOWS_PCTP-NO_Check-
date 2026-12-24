using System;
using PCTP.Shared.Labels;

namespace PCTP.Shared
{
    /// <summary>Hai miền nghiệp vụ dùng CHUNG một bộ UI/logic tách-ghép-vòng đời HU; chỉ khác quyền và định dạng QR.</summary>
    public enum HuDomain { FinishedGood = 1, Component = 2 }

    public enum HuOperation { Split = 1, Merge = 2, Lifecycle = 3 }

    /// <summary>
    /// Hồ sơ cấu hình duy nhất cho từng miền: mã chức năng RBAC, loại QR được nhận, tiêu đề menu.
    /// Mọi form tách / ghép / vòng đời HU phải hỏi lớp này thay vì tự so tiền tố hay tự gõ mã quyền.
    /// Thuần logic (không phụ thuộc WinForms/SQL) nên kiểm thử được.
    /// </summary>
    public sealed class HuDomainProfile
    {
        public HuDomain Domain { get; private set; }
        public string Title { get; private set; }
        public string RootFunction { get; private set; }
        public string SplitFunction { get; private set; }
        public string MergeFunction { get; private set; }
        public QrKind AcceptedKind { get; private set; }
        /// <summary>labelCategory của QR FVN v3 mà miền này nhận (FG / COMPONENT).</summary>
        public string LabelCategory { get; private set; }
        public string MenuSuffix { get; private set; }
        /// <summary>Loại LOT trong MES.FVN_MaterialLot của miền này (FG / RAW): dùng để lọc sổ vòng đời và đối chiếu QR.</summary>
        public string LotType { get; private set; }

        private HuDomainProfile() { }

        /// <summary>
        /// TẠM THỜI (xóa ở đợt cutover SQL P4-P6): true = vẫn nhận alias QR cũ cùng loại vì SQL writer chưa chuyển sang v3.
        /// Chuẩn FVN không có tương thích QR cũ; đặt false (hoặc xóa cờ) ngay khi writer/reader SQL chỉ còn v3.
        /// Không bao giờ nhận QR khác loại, bất kể giá trị này.
        /// </summary>
        public static bool AllowLegacyAlias = true;

        private static readonly HuDomainProfile Fg = new HuDomainProfile
        {
            Domain = HuDomain.FinishedGood, Title = "thành phẩm", MenuSuffix = "thành phẩm",
            RootFunction = "HU.FG", SplitFunction = "HU.FG.SPLIT", MergeFunction = "HU.FG.MERGE",
            LotType = "FG", AcceptedKind = QrKind.FinishedGood, LabelCategory = FvnLabelCodec.CategoryFg
        };
        private static readonly HuDomainProfile Comp = new HuDomainProfile
        {
            Domain = HuDomain.Component, Title = "linh kiện", MenuSuffix = "linh kiện",
            RootFunction = "HU.COMPONENT", SplitFunction = "HU.COMPONENT.SPLIT", MergeFunction = "HU.COMPONENT.MERGE",
            LotType = "RAW", AcceptedKind = QrKind.Component, LabelCategory = FvnLabelCodec.CategoryComponent
        };

        public static HuDomainProfile For(HuDomain domain)
        {
            switch (domain)
            {
                case HuDomain.FinishedGood: return Fg;
                case HuDomain.Component: return Comp;
                default: throw new ArgumentOutOfRangeException("domain");
            }
        }

        public static HuDomainProfile Other(HuDomain domain)
        {
            return For(domain == HuDomain.FinishedGood ? HuDomain.Component : HuDomain.FinishedGood);
        }

        /// <summary>Mã chức năng quyết định quyền cho một thao tác. Xem vòng đời dùng quyền gốc của miền.</summary>
        public string FunctionFor(HuOperation op)
        {
            switch (op)
            {
                case HuOperation.Split: return SplitFunction;
                case HuOperation.Merge: return MergeFunction;
                default: return RootFunction;
            }
        }

        /// <summary>Hành động RBAC cần có: xem vòng đời = VIEW, tách / ghép = CREATE (đã kèm VIEW ở mục menu).</summary>
        public string ActionFor(HuOperation op) { return op == HuOperation.Lifecycle ? "VIEW" : "CREATE"; }

        public string MenuText(HuOperation op)
        {
            switch (op)
            {
                case HuOperation.Split: return "Tách HU " + MenuSuffix;
                case HuOperation.Merge: return "Ghép HU " + MenuSuffix;
                default: return "Vòng đời HU " + MenuSuffix;
            }
        }

        public string GroupText { get { return "Quản lý HU " + MenuSuffix; } }

        /// <summary>Gợi ý định dạng QR hiển thị cho người dùng.</summary>
        public string QrHint
        {
            get { return QrKindRegistry.FormatHintV3(LabelCategory); }
        }

        /// <summary>
        /// Cổng QR duy nhất cho form của miền này. Chỉ nhận đúng loại; QR miền kia bị từ chối kèm chỉ dẫn mở đúng menu.
        /// </summary>
        public bool AcceptsQr(string raw, out string error)
        {
            error = null;
            string text = (raw ?? string.Empty).Trim();
            if (text.Length == 0) { error = "Chưa có QR."; return false; }
            bool legacy;
            QrKind kind = QrKindRegistry.Classify(text, out legacy);
            // Alias cũ (tạm thời) DÙNG CHUNG: thùng thành phẩm hoặc thùng linh kiện đóng tay. Tiền tố không đủ phân biệt,
            // LotType trong DB mới quyết định (form tra theo miền + HandlingUnitOperationService.RequireQrMatchesLotType).
            if (kind == QrKind.FinishedGood && legacy)
            {
                if (!AllowLegacyAlias)
                {
                    error = "Tem cũ không còn được nhận. Chỉ nhận " + QrHint + ". In lại tem mới trước khi thao tác.";
                    return false;
                }
                return true;
            }
            if (kind == AcceptedKind)
            {
                if (legacy && !AllowLegacyAlias)
                {
                    error = "Tem cũ không còn được nhận. Chỉ nhận " + QrHint + ". In lại tem mới trước khi thao tác.";
                    return false;
                }
                return true;
            }
            HuDomainProfile other = Other(Domain);
            if (kind == other.AcceptedKind)
                error = "Đây là QR HU " + other.Title + " (labelCategory " + other.LabelCategory + "). Màn hình này chỉ nhận QR HU " + Title + " (labelCategory " + LabelCategory + "). "
                      + "Hãy dùng menu \"" + other.GroupText + "\".";
            else if (kind == QrKind.ComponentMergedLabel)
                error = "Đây là tem ghép LOT linh kiện (định dạng cũ), không phải tem thùng HU. Chỉ nhận " + QrHint + ".";
            else if (kind == QrKind.SemiFinished)
                error = "Đây là tem bán thành phẩm (WIP), không thuộc vòng đời HU " + Title + ". Chỉ nhận " + QrHint + ".";
            else if (kind == QrKind.PalletOrProcess)
                error = "Đây là QR palet/công đoạn, không phải tem thùng HU. Chỉ nhận " + QrHint + ".";
            else
                error = "QR không hợp lệ. Màn hình này chỉ nhận QR HU " + Title + ": " + QrHint + ".";
            return false;
        }

        /// <summary>
        /// Chốt cuối ở service: QR phải khớp loại LOT của HU. FG chỉ QR v3 labelCategory FG; RAW chỉ QR v3 labelCategory COMPONENT
        /// (cộng alias cũ tạm thời, xem AllowLegacyAlias). QR chuẩn của miền kia luôn bị từ chối.
        /// </summary>
        public static void RequireQrMatchesLotType(string qr, string lotType)
        {
            // UNIFIED_LABEL_STANDARD §4: chỉ QR FVN v3; loại tem lấy từ labelCategory đã giải mã, không đoán theo tiền tố.
            FvnLabelSnapshot snapshot; string error;
            bool decoded = FvnLabelCodec.TryDecode(qr, out snapshot, out error);
            bool fg = string.Equals(lotType, "FG", StringComparison.OrdinalIgnoreCase);
            bool raw = string.Equals(lotType, "RAW", StringComparison.OrdinalIgnoreCase);
            bool ok = decoded && ((fg && snapshot.LabelCategory == FvnLabelCodec.CategoryFg)
                               || (raw && snapshot.LabelCategory == FvnLabelCodec.CategoryComponent));
            string referenceId, referenceCategory;
            if (FvnLabelCodec.TryParseReference(qr, out referenceId, out referenceCategory))
                ok = (fg && referenceCategory == FvnLabelCodec.CategoryFg) || (raw && referenceCategory == FvnLabelCodec.CategoryComponent);
            if (ok) return;
            HuDomainProfile need = fg ? Fg : Comp;
            throw new InvalidOperationException("QR " + (qr ?? string.Empty).Trim() + " không khớp loại LOT " + lotType + ": thùng " + need.Title
                + " chỉ dùng " + need.QrHint + ". Kiểm tra đúng menu \"" + need.GroupText + "\".");
        }

        /// <summary>Ném InvalidOperationException với thông điệp tiếng Việt nếu QR không thuộc miền; dùng ngay đầu hàm quét.</summary>
        public void RequireQr(string raw)
        {
            string error;
            if (!AcceptsQr(raw, out error)) throw new InvalidOperationException(error);
        }
    }
}
