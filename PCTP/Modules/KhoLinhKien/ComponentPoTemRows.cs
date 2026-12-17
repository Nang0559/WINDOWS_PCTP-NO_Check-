using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;
using System.Text.RegularExpressions;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>Phần thuần dựng dữ liệu các tab tem của hồ sơ PO, từ sổ HU của usp_FVN_ComponentPO_HuLifecycle.</summary>
    public static class ComponentPoTemRows
    {
        private static string Text(DataRow row, string column) =>
            row.Table.Columns.Contains(column) && !row.IsNull(column) ? Convert.ToString(row[column]) : string.Empty;

        private static bool IsActive(string status) =>
            !new[] { "OPEN", "VOID", "SHIPPED", "RETIRED" }.Contains(status, StringComparer.OrdinalIgnoreCase);

        /// <summary>Số tem ở cuối mã thùng (TEM-lot-23 → 23).</summary>
        public static long TemNumber(string containerCode)
        {
            Match match = Regex.Match(containerCode ?? string.Empty, @"(\d{1,18})$");
            return match.Success ? long.Parse(match.Groups[1].Value) : long.MaxValue;
        }

        public static DataTable Sort(DataTable source, string partColumn, string lotColumn, string codeColumn)
        {
            if (source == null || !source.Columns.Contains(codeColumn)) return source;
            DataTable result = source.Clone();
            foreach (DataRow row in source.Rows.Cast<DataRow>()
                .OrderBy(r => Text(r, partColumn), StringComparer.OrdinalIgnoreCase)
                .ThenBy(r => Text(r, lotColumn), StringComparer.OrdinalIgnoreCase)
                .ThenBy(r => TemNumber(Text(r, codeColumn))))
                result.ImportRow(row);
            return result;
        }

        public static DataTable LotSummary(DataTable huBook)
        {
            var result = new DataTable();
            result.Columns.Add("PartNo");
            result.Columns.Add("InternalLotNo");
            foreach (string name in new[] { "Issued", "Printed", "Active", "Retired", "Voided" }) result.Columns.Add(name, typeof(int));
            if (huBook == null) return result;
            foreach (var group in huBook.Rows.Cast<DataRow>()
                .GroupBy(r => new { Part = Text(r, "PartNo"), Lot = Text(r, "InternalLotNo") })
                .OrderBy(g => g.Key.Part).ThenBy(g => g.Key.Lot))
            {
                int Count(Func<DataRow, bool> test) => group.Count(test);
                result.Rows.Add(group.Key.Part, group.Key.Lot, group.Count(),
                    Count(r => Text(r, "LastPrintStatus") == "PRINTED"),
                    Count(r => IsActive(Text(r, "HandlingUnitStatus"))),
                    Count(r => Text(r, "HandlingUnitStatus") == "RETIRED"),
                    Count(r => Text(r, "HandlingUnitStatus") == "VOID"));
            }
            return result;
        }

        /// <summary>Tem còn thao tác tách/ghép được: đã nhận thực tế hoặc sinh ra sau tách/ghép, và chưa ngừng dùng.</summary>
        public static DataTable Workable(DataTable huBook, ISet<string> receivedQrs, IDictionary<string, string> heldBy)
        {
            var result = new DataTable();
            foreach (string name in new[] { "ContainerCode", "PartNo", "InternalLotNo" }) result.Columns.Add(name);
            result.Columns.Add("ReceiptQty", typeof(decimal));
            foreach (string name in new[] { "ReceivedHuQr", "LifecycleState", "HuRole", "ParentQr", "HeldBy", "TargetSlotDisplay" })
                result.Columns.Add(name);
            if (huBook == null) return result;
            foreach (DataRow row in huBook.Rows)
            {
                string qr = Text(row, "QrPayload"), role = Text(row, "HuRole");
                bool fromOperation = role == "HU ĐẦU RA TÁCH" || role == "HU ĐẦU RA GHÉP";
                if (!IsActive(Text(row, "HandlingUnitStatus")) || (!receivedQrs.Contains(qr) && !fromOperation)) continue;
                decimal quantity = row.IsNull("PackedQty") ? 0m : Convert.ToDecimal(row["PackedQty"]);
                heldBy.TryGetValue(qr, out string held);
                result.Rows.Add(Text(row, "ContainerCode"), Text(row, "PartNo"), Text(row, "InternalLotNo"), quantity, qr,
                    Text(row, "LifecycleState"), role, Text(row, "ParentQr"), held, Text(row, "LocationDisplay"));
            }
            return Sort(result, "PartNo", "InternalLotNo", "ContainerCode");
        }
    }
}
