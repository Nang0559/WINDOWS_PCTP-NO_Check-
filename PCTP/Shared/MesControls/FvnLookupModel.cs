using System;
using System.Collections.Generic;
using System.Data;

namespace PCTP.Shared.MesControls
{
    /// <summary>
    /// Dựng bảng nguồn cho các ô chọn dữ liệu gốc (Chuyền, Bộ phận, Ca, Máy, Part) từ bảng của <see cref="FvnMasterDataDirectory"/>:
    /// lọc dòng, bỏ mã trùng, thêm dòng "tất cả" (mã rỗng) khi form cho phép để trống, và thêm một dòng "mã cũ" khi bản ghi
    /// đã lưu mang mã không còn trong danh mục (để vẫn hiển thị đúng thay vì mất giá trị, nhưng bị đánh dấu rõ).
    /// </summary>
    internal static class FvnLookupModel
    {
        public const string OrphanSuffix = " (ngoài danh mục)";

        /// <summary>Tìm giá trị lưu trong bảng cho một mã (cắt khoảng trắng, không phân biệt hoa thường); null nếu không có.</summary>
        public static string Find(DataTable table, string codeColumn, string code)
        {
            code = (code ?? string.Empty).Trim();
            if (table == null || !table.Columns.Contains(codeColumn)) return null;
            foreach (DataRow row in table.Rows)
            {
                string value = Convert.ToString(row[codeColumn]) ?? string.Empty;
                if (string.Equals(value.Trim(), code, StringComparison.OrdinalIgnoreCase)) return value;
            }
            return null;
        }

        /// <summary>Số dòng thật (không tính dòng "tất cả").</summary>
        public static int CountReal(DataTable table, string codeColumn)
        {
            int n = 0;
            if (table == null || !table.Columns.Contains(codeColumn)) return 0;
            foreach (DataRow row in table.Rows)
                if (!string.IsNullOrWhiteSpace(Convert.ToString(row[codeColumn]))) n++;
            return n;
        }

        public static DataTable Build(DataTable master, string codeColumn, string displayColumn,
            bool allowEmpty, string emptyText, Func<DataRow, bool> include, string orphanCode)
        {
            DataTable result = master == null ? new DataTable() : master.Clone();
            if (!result.Columns.Contains(codeColumn)) result.Columns.Add(codeColumn, typeof(string));
            bool derivedDisplay = !result.Columns.Contains(displayColumn);
            if (derivedDisplay) result.Columns.Add(displayColumn, typeof(string));
            result.TableName = master == null ? "Lookup" : master.TableName;

            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (allowEmpty)
            {
                DataRow blank = result.NewRow();
                blank[codeColumn] = string.Empty;
                blank[displayColumn] = emptyText ?? string.Empty;
                result.Rows.Add(blank);
                seen.Add(string.Empty);
            }

            if (master != null && master.Columns.Contains(codeColumn))
            {
                foreach (DataRow source in master.Rows)
                {
                    string code = (Convert.ToString(source[codeColumn]) ?? string.Empty).Trim();
                    if (code.Length == 0) continue;
                    if (include != null && !include(source)) continue;
                    if (!seen.Add(code)) continue;
                    result.ImportRow(source);
                    if (derivedDisplay) result.Rows[result.Rows.Count - 1][displayColumn] = code;
                }
            }

            string orphan = (orphanCode ?? string.Empty).Trim();
            if (orphan.Length > 0 && !seen.Contains(orphan))
            {
                DataRow row = result.NewRow();
                row[codeColumn] = orphan;
                row[displayColumn] = orphan + OrphanSuffix;
                result.Rows.Add(row);
            }
            result.AcceptChanges();
            return result;
        }
    }
}
