using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>
    /// Chuẩn bị dữ liệu in cho phiếu Pallet và tem thùng của phân chia sản lượng
    /// (nguồn: MES.vw_FVN_ProductionOutputPackagePrint, mỗi dòng là một thùng).
    /// </summary>
    public static class ProductionOutputPrintData
    {
        private static readonly CultureInfo Inv = CultureInfo.InvariantCulture;

        /// <summary>Một dòng cho mỗi Pallet, đúng tên cột của mẫu phiếu quản lý nhập hàng thành phẩm.</summary>
        public static DataTable PreparePalletVouchers(DataTable packageRows)
        {
            if (packageRows == null) throw new ArgumentNullException(nameof(packageRows));
            var table = new DataTable();
            foreach (string c in new[] { "PalletId", "ShiftText", "SeqText", "ProductDescription", "ProductPartNo", "LabelNo",
                "QtyText", "CustomerText", "DestinationText", "VoucherNo", "QrPayload" })
                table.Columns.Add(c, typeof(string));

            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (DataRow r in packageRows.Rows)
            {
                if (!seen.Add(Text(r, "PalletId"))) continue;
                string description = Text(r, "PartDescription");
                string orderNo = Text(r, "OrderNo");
                if (orderNo.Length > 0) description += " | WO " + orderNo;
                table.Rows.Add(Text(r, "PalletId"), Text(r, "ShiftCode"), Text(r, "PalletNo"), description,
                    Text(r, "PartNo"), LotText(r), Quantity(r, "PalletQty"), CustomerText(r),
                    Text(r, "DestinationLocation"), Text(r, "VoucherNo"), Text(r, "PalletQrPayload"));
            }
            return table;
        }

        /// <summary>Một dòng cho mỗi thùng. QR vẫn là QR của Handling Unit; khách hàng chỉ là chữ in.</summary>
        public static DataTable PrepareCartons(DataTable packageRows)
        {
            if (packageRows == null) throw new ArgumentNullException(nameof(packageRows));
            var table = new DataTable();
            foreach (string c in new[] { "PartNo", "PartDescription", "QtyText", "LotText", "InternalLotNo", "OrderNo",
                "ContainerCode", "CustomerText", "SalesPartText", "DestinationText", "SequenceText", "QrPayload" })
                table.Columns.Add(c, typeof(string));

            foreach (DataRow r in packageRows.Rows)
            {
                string catalog = Text(r, "CatalogNo");
                string customerPart = Text(r, "CustomerPartNo");
                table.Rows.Add(Text(r, "PartNo"), Text(r, "PartDescription"), Quantity(r, "CartonQty"), LotText(r),
                    Text(r, "InternalLotNo"), Text(r, "OrderNo"), Text(r, "ContainerCode"), CustomerText(r),
                    catalog.Length == 0 ? string.Empty : catalog + " / " + customerPart,
                    Text(r, "DestinationLocation"),
                    CartonSequenceText(r),
                    Text(r, "CartonQrPayload"));
            }
            return table;
        }

        /// <summary>
        /// Mô tả số thùng đúng theo cách MES.usp_FVN_ProductionOutput_PackageBuild chia:
        /// chia pallet trước, rồi chia thùng trong từng pallet (thùng lẻ nằm cuối mỗi pallet).
        /// </summary>
        public static string DescribePacking(decimal quantity, int qtyPerCarton, int qtyPerPallet)
        {
            if (quantity <= 0 || qtyPerCarton <= 0 || qtyPerPallet <= 0) return string.Empty;

            decimal fullPallets = decimal.Floor(quantity / qtyPerPallet);
            decimal lastPallet = quantity - fullPallets * qtyPerPallet;
            var cartons = new SortedDictionary<decimal, decimal>();
            AddCartons(cartons, qtyPerPallet, qtyPerCarton, fullPallets);
            AddCartons(cartons, lastPallet, qtyPerCarton, lastPallet > 0 ? 1 : 0);

            var parts = new List<string>();
            foreach (var item in cartons)
                parts.Insert(0, item.Value.ToString("N0", Inv) + " thùng x " + item.Key.ToString("N0", Inv));
            decimal pallets = fullPallets + (lastPallet > 0 ? 1 : 0);
            return string.Join(" + ", parts) + " (" + pallets.ToString("N0", Inv) + " pallet)";
        }

        /// <summary>Carton-only distribution has no pallet count or pallet grouping.</summary>
        public static string DescribeCartons(decimal quantity, int qtyPerCarton)
        {
            if (quantity <= 0 || qtyPerCarton <= 0) return string.Empty;
            decimal full = decimal.Floor(quantity / qtyPerCarton);
            decimal remainder = quantity - full * qtyPerCarton;
            var parts = new List<string>();
            if (full > 0) parts.Add(full.ToString("N0", Inv) + " thùng x " + qtyPerCarton.ToString("N0", Inv));
            if (remainder > 0) parts.Add("1 thùng x " + remainder.ToString("N0", Inv));
            return string.Join(" + ", parts);
        }

        private static void AddCartons(IDictionary<decimal, decimal> cartons, decimal palletQty, int perCarton, decimal pallets)
        {
            if (pallets <= 0 || palletQty <= 0) return;
            decimal full = decimal.Floor(palletQty / perCarton);
            decimal rest = palletQty - full * perCarton;
            if (full > 0) Add(cartons, perCarton, full * pallets);
            if (rest > 0) Add(cartons, rest, pallets);
        }

        private static void Add(IDictionary<decimal, decimal> cartons, decimal size, decimal count)
        {
            decimal existing;
            cartons.TryGetValue(size, out existing);
            cartons[size] = existing + count;
        }

        private static string CustomerText(DataRow r)
        {
            string no = Text(r, "CustomerNo");
            if (no.Length == 0) return "Kho chung";
            string name = Text(r, "CustomerName");
            return name.Length == 0 ? no : no + " - " + name;
        }

        private static string LotText(DataRow r)
        {
            string code = Text(r, "ProductionLotCode");
            return code.Length == 0 ? Text(r, "InternalLotNo") : code;
        }

        private static string CartonSequenceText(DataRow r)
        {
            string voucher = Text(r, "VoucherNo");
            string pallet = Text(r, "PalletNo");
            string carton = Text(r, "CartonNo");
            return voucher + (pallet.Length == 0 ? string.Empty : " - Pallet " + pallet) + " - Thùng " + carton;
        }

        private static string Quantity(DataRow r, string column)
        {
            string raw = Text(r, column);
            return raw.Length == 0 ? string.Empty : Convert.ToDecimal(r[column], Inv).ToString("#,##0.###", Inv);
        }

        private static string Text(DataRow r, string column)
        {
            if (!r.Table.Columns.Contains(column)) return string.Empty;
            object v = r[column];
            return v == null || v == DBNull.Value ? string.Empty : Convert.ToString(v, Inv).Trim();
        }
    }
}
