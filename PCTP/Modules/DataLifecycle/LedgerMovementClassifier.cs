using System.Collections.Generic;
using PCTP.Modules.BaoCao.UI;

namespace PCTP.Modules.DataLifecycle
{
    /// <summary>
    /// Phân loại dòng sổ cái (MES.FVN_InventoryTransaction.MovementType) thành node timeline.
    /// Bảng giá trị khớp CHECK constraint CK_MES_InvTxn_Type của migration 002 (10 giá trị) và ràng buộc hướng
    /// (nhập: ToLocationNo; xuất: FromLocationNo; chuyển: cả hai). Giá trị lạ (nếu sau này constraint được mở rộng)
    /// rơi vào "Kho khác" kèm tên gốc để không bị ẩn.
    /// </summary>
    internal static class LedgerMovementClassifier
    {
        private sealed class Entry
        {
            public readonly TraceNodeKind Kind;
            public readonly string Title;
            public Entry(TraceNodeKind kind, string title) { Kind = kind; Title = title; }
        }

        private static readonly Dictionary<string, Entry> Map = new Dictionary<string, Entry>(System.StringComparer.OrdinalIgnoreCase)
        {
            { "RECEIPT",      new Entry(TraceNodeKind.StockIn,    "Nhập kho (nhận hàng)") },
            { "RETURN",       new Entry(TraceNodeKind.StockIn,    "Hoàn trả về kho") },
            { "ADJUST_IN",    new Entry(TraceNodeKind.StockIn,    "Điều chỉnh tăng tồn") },
            { "PROD_RECEIPT", new Entry(TraceNodeKind.Production, "Nhập thành phẩm từ sản xuất") },
            { "ISSUE",        new Entry(TraceNodeKind.StockOut,   "Xuất kho") },
            { "SCRAP",        new Entry(TraceNodeKind.StockOut,   "Hủy / phế phẩm") },
            { "ADJUST_OUT",   new Entry(TraceNodeKind.StockOut,   "Điều chỉnh giảm tồn") },
            { "MOVE",         new Entry(TraceNodeKind.StockOther, "Chuyển vị trí kho") },
            { "QUARANTINE",   new Entry(TraceNodeKind.StockOther, "Cách ly (chuyển sang BLOCKED)") },
            { "RELEASE",      new Entry(TraceNodeKind.StockOther, "Giải phóng cách ly") }
        };

        public static TraceNodeKind Kind(string movement)
        {
            Entry e;
            return Map.TryGetValue((movement ?? string.Empty).Trim(), out e) ? e.Kind : TraceNodeKind.StockOther;
        }

        public static string Title(string movement)
        {
            string key = (movement ?? string.Empty).Trim();
            Entry e;
            return Map.TryGetValue(key, out e) ? e.Title : "Kho khác: " + key;
        }
    }
}
