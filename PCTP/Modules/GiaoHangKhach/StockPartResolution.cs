using System;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach
{
    /// <summary>
    /// Kết quả tra "mã khách hàng → mã nhà máy dùng để tìm tồn" (MES.fn_FVN_StockPartOfCustomerPart, migration 101).
    /// Ba lớp mã: nhà máy (Inventory Part: tồn, LOT, Slot, tem sản xuất) / bán (Sales Part: đơn vị, hệ số) / khách (đơn, tem khách, MAHANG).
    /// Giao hàng tìm tồn và trừ tồn theo <see cref="StockPartNo"/>; đơn, phiếu in và tem vẫn dùng mã khách. Lớp thuần, không truy cập DB.
    /// </summary>
    public sealed class StockPartResolution
    {
        public const string Unique = "UNIQUE";
        public const string Ambiguous = "AMBIGUOUS";
        public const string InventoryPartMissing = "INVENTORY_PART_MISSING";
        public const string NotFound = "NOT_FOUND";
        public const string CustomerRequired = "CUSTOMER_REQUIRED";

        public string CustomerPartNo { get; private set; }
        public string ResolveStatus { get; private set; }
        /// <summary>CROSS_REF hoặc DIRECT_INVENTORY (mã khách chính là Inventory Part, không có cross reference). Null khi không tra ra.</summary>
        public string SourceKind { get; private set; }
        public string StockPartNo { get; private set; }
        public string CatalogNo { get; private set; }
        public int CandidateCount { get; private set; }
        /// <summary>REQUIRED / UNKNOWN / NONE.</summary>
        public string QtyConversion { get; private set; }

        /// <summary>Có thể dùng <see cref="StockPartNo"/> để tìm tồn: tra ra đúng một mã nhà máy và không cần quy đổi đơn vị.</summary>
        public bool IsUsable
        {
            get
            {
                return ResolveStatus == Unique
                    && !string.IsNullOrWhiteSpace(StockPartNo)
                    && string.Equals(SourceKind, "CROSS_REF", StringComparison.OrdinalIgnoreCase)
                    && !string.IsNullOrWhiteSpace(CatalogNo)
                    && string.Equals(QtyConversion, "NONE", StringComparison.OrdinalIgnoreCase);
            }
        }

        /// <summary>Lý do dừng bằng tiếng Việt (rỗng khi dùng được). Không đoán mã.</summary>
        public string Message
        {
            get
            {
                if (IsUsable) return string.Empty;
                string code = CustomerPartNo ?? string.Empty;
                switch (ResolveStatus)
                {
                    case CustomerRequired:
                        return "Chưa cấu hình CustomerNo cho Site. Không được tra mã khách qua Cross Reference của khách hàng khác.";
                    case Unique:
                        if (string.Equals(SourceKind, "DIRECT_INVENTORY", StringComparison.OrdinalIgnoreCase))
                            return "Mã khách " + code + " chưa có IFS Cross Reference / Sales Part. Không dùng trực tiếp Inventory Part làm mã khách; khai báo Sales Part và Cross Reference rồi đồng bộ.";
                        if (string.IsNullOrWhiteSpace(CatalogNo))
                            return "Mã khách " + code + " không resolve được một CatalogNo duy nhất. Kiểm tra Cross Reference / Sales Part; không chọn ngầm mã bán.";
                        if (string.Equals(QtyConversion, "REQUIRED", StringComparison.OrdinalIgnoreCase))
                            return "Mã khách " + code + " tra ra mã nhà máy " + StockPartNo + " nhưng đơn vị / hệ số quy đổi khác 1. " +
                                   "Cần xác nhận công thức quy đổi trước khi giao hoặc trừ tồn.";
                        if (string.Equals(QtyConversion, "UNKNOWN", StringComparison.OrdinalIgnoreCase))
                            return "Mã khách " + code + " tra ra mã nhà máy " + StockPartNo + " nhưng hệ số quy đổi IFS chưa đầy đủ. " +
                                   "Đồng bộ / xác nhận hệ số trước khi giao hoặc trừ tồn.";
                        return "Mã khách " + code + " chưa có mã nhà máy dùng được.";
                    case Ambiguous:
                        return "Mã khách " + code + " ứng với " + CandidateCount + " mã nhà máy khác nhau trong IFS/MES (Cross Reference / Sales Part / biến thể). " +
                               "Không đoán mã: xác nhận mapping IFS/MES và quét tem FCC để chốt PartNo.";
                    case InventoryPartMissing:
                        return "Mã khách " + code + " có Cross Reference nhưng Inventory Part của Sales Part chưa có trong dữ liệu đồng bộ IFS. " +
                               "Đồng bộ Inventory Part / Sales Part rồi thử lại.";
                    default:
                        return "Mã khách " + code + " chưa có Cross Reference trong IFS và cũng không phải mã Inventory Part của nhà máy. " +
                               "Khai báo Cross Reference trong IFS rồi đồng bộ lại.";
                }
            }
        }

        public static StockPartResolution FromRow(string customerPartNo, DataRow row)
        {
            if (row == null) return NotResolved(customerPartNo);
            Func<string, string> text = c =>
                row.Table.Columns.Contains(c) && !row.IsNull(c) ? Convert.ToString(row[c]).Trim() : null;
            int candidates = 0;
            if (row.Table.Columns.Contains("CandidateCount") && !row.IsNull("CandidateCount"))
                candidates = Convert.ToInt32(row["CandidateCount"]);
            return new StockPartResolution
            {
                CustomerPartNo = (customerPartNo ?? string.Empty).Trim(),
                ResolveStatus = text("ResolveStatus") ?? NotFound,
                SourceKind = text("SourceKind"),
                StockPartNo = text("StockPartNo"),
                CatalogNo = text("CatalogNo"),
                CandidateCount = candidates,
                QtyConversion = text("QtyConversion") ?? "NONE"
            };
        }

        public static StockPartResolution CustomerScopeRequired(string customerPartNo)
        {
            return new StockPartResolution
            {
                CustomerPartNo = (customerPartNo ?? string.Empty).Trim(),
                ResolveStatus = CustomerRequired,
                QtyConversion = "UNKNOWN"
            };
        }

        public static StockPartResolution NotResolved(string customerPartNo)
        {
            return new StockPartResolution
            {
                CustomerPartNo = (customerPartNo ?? string.Empty).Trim(),
                ResolveStatus = NotFound,
                QtyConversion = "NONE"
            };
        }
    }
}
