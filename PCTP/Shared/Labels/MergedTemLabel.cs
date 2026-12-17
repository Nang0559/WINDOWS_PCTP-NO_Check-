using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Chuẩn bị dữ liệu nhãn để tem GHÉP nhận ra được: tiêu đề "TEM GHÉP", mã lô ghép (GH-...) và danh sách "LOT1: 300 | LOT2: 200".
    /// QR vẫn chỉ mang mã lô ghép + STT; số lượng từng LOT chỉ nằm trên chữ in và trong DB (MES.FVN_HandlingUnitContent).
    /// Thuần C# (không DevExpress) để kiểm thử được.
    /// </summary>
    public static class MergedTemLabel
    {
        public const string NormalTitle = "FCC – TEM THÙNG MES";
        public const string MergedTitle = "FCC – TEM GHÉP";
        public const string ColTitle = "LabelTitle";
        public const string ColMergedLotCode = "MergedLotCode";
        public const string ColLotListText = "LotListText";

        /// <summary>"LOT1-300,LOT2-200" (chuỗi LotChain cũ) → "LOT1: 300 | LOT2: 200". Số lượng là phần sau dấu '-' CUỐI CÙNG của mỗi mục.</summary>
        public static string FormatLotList(string lotChain)
        {
            if (string.IsNullOrWhiteSpace(lotChain)) return string.Empty;
            var parts = new List<string>();
            foreach (string raw in lotChain.Split(','))
            {
                string item = raw.Trim();
                if (item.Length == 0) continue;
                int dash = item.LastIndexOf('-');
                if (dash <= 0 || dash == item.Length - 1) { parts.Add(item); continue; }
                parts.Add(item.Substring(0, dash).Trim() + ": " + item.Substring(dash + 1).Trim());
            }
            return string.Join(" | ", parts);
        }

        /// <summary>Số LOT trong chuỗi LotChain cũ.</summary>
        public static int CountLots(string lotChain)
        {
            if (string.IsNullOrWhiteSpace(lotChain)) return 0;
            int n = 0;
            foreach (string raw in lotChain.Split(',')) if (raw.Trim().Length > 0) n++;
            return n;
        }

        /// <summary>
        /// Trả bản sao của <paramref name="raw"/> có đủ 3 cột <c>LabelTitle</c>, <c>MergedLotCode</c>, <c>LotListText</c>.
        /// Tem ghép = có MergedLotCode, hoặc QR mang mã lô GH-..., hoặc có chuỗi LotChain từ 2 LOT trở lên (tem ghép đời cũ).
        /// Không sửa bảng gốc; không đổi QrPayload.
        /// </summary>
        public static DataTable Prepare(DataTable raw)
        {
            if (raw == null) throw new ArgumentNullException("raw");
            DataTable t = raw.Copy();
            if (!t.Columns.Contains(ColMergedLotCode)) t.Columns.Add(ColMergedLotCode, typeof(string));
            if (!t.Columns.Contains(ColLotListText)) t.Columns.Add(ColLotListText, typeof(string));
            if (!t.Columns.Contains(ColTitle)) t.Columns.Add(ColTitle, typeof(string));

            foreach (DataRow row in t.Rows)
            {
                string merged = Txt(row, ColMergedLotCode);
                if (merged.Length == 0)
                {
                    QrKind kind; string lot; int tem;
                    if (QrKindRegistry.TryParseTem(Txt(row, "QrPayload"), out kind, out lot, out tem) && QrKindRegistry.IsMergedLotCode(lot))
                        merged = lot;
                }

                string list = Txt(row, ColLotListText);
                string chain = t.Columns.Contains("LotChain") ? Txt(row, "LotChain") : string.Empty;
                if (list.Length == 0 && CountLots(chain) > 0) list = FormatLotList(chain);

                bool isMerged = merged.Length > 0 || CountLots(chain) > 1 || list.Contains(" | ");
                row[ColMergedLotCode] = merged;
                row[ColLotListText] = isMerged ? list : string.Empty;
                row[ColTitle] = isMerged ? MergedTitle : NormalTitle;
            }
            return t;
        }

        private static string Txt(DataRow row, string column)
        {
            if (!row.Table.Columns.Contains(column) || row[column] == DBNull.Value) return string.Empty;
            return Convert.ToString(row[column], CultureInfo.InvariantCulture).Trim();
        }
    }
}
