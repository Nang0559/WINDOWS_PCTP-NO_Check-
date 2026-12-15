using PCTP.Modules.GiaoHangKhach.Configuration;
using System;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Điền lưới đọc QR bằng đúng nội dung hai tem đã bắn (QRFCC, QRKH) theo Delivery.Labels, như màn hình cũ.
    /// Tem không còn tách được (đổi cấu hình, scan cũ chưa lưu tem khách) thì giữ giá trị lấy từ session.
    /// Không phụ thuộc SQL/UI nên test độc lập được.
    /// </summary>
    public static class DeliveryScanGridEnricher
    {
        public static void Apply(DataTable grid, CustomerLabelSpec spec)
        {
            if (grid == null) return;
            foreach (DataRow row in grid.Rows)
            {
                if (grid.Columns.Contains("STATUS"))
                {
                    string status = Convert.ToString(row["STATUS"]).Trim().ToUpperInvariant();
                    if (status == "ALLOCATED" || status == "ACCEPTED" || status == "POSTED") row["STATUS"] = "OK";
                }
                Fill(spec, grid, row, "QRFCC", "LOTFCC", "MAHANGFCC", "SLTEMFCC");
                Fill(spec, grid, row, "QRKH", "LOTHVN", "MAHANGHVN", "SLTEMHVN");
            }
        }

        /// <summary>Ghi LOT / mã / số lượng đọc được trên một tem vào ba cột của lưới.</summary>
        public static void Fill(CustomerLabelSpec spec, string raw, DataRow row, string lotColumn, string partColumn, string qtyColumn)
        {
            ParsedLabel label;
            string error;
            if (spec == null || string.IsNullOrWhiteSpace(raw) || !spec.TryParse(raw.Trim(), out label, out error)) return;
            if (label.Has(LabelKey.LotNo)) row[lotColumn] = label.Get(LabelKey.LotNo);
            else if (label.FormatName == "HVN-TAGGED")
                row[lotColumn] = raw.Trim().Split(':')[0];   // LOT riêng của khách: chỉ hiển thị, không dùng để ghép cặp
            if (label.Has(LabelKey.PartNo)) row[partColumn] = label.Get(LabelKey.PartNo);
            int qty;
            if (label.Has(LabelKey.Qty) && label.TryGetInt(LabelKey.Qty, out qty)) row[qtyColumn] = qty;
        }

        private static void Fill(CustomerLabelSpec spec, DataTable grid, DataRow row, string rawColumn,
            string lotColumn, string partColumn, string qtyColumn)
        {
            if (!grid.Columns.Contains(rawColumn) || row.IsNull(rawColumn)) return;
            string allocatedLot = Convert.ToString(row[lotColumn]);
            Fill(spec, Convert.ToString(row[rawColumn]), row, lotColumn, partColumn, qtyColumn);
            // Cột LOT FCC ưu tiên tem đã bắn; tem không có LOT thì vẫn còn LOT đã phân bổ.
            if (string.IsNullOrWhiteSpace(Convert.ToString(row[lotColumn]))) row[lotColumn] = allocatedLot;
        }
    }
}
