using DevExpress.XtraEditors;
using PCTP.Modules.KhoLinhKien;
using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;

namespace PCTP.Modules.MesPlanning.UI
{
    /// <summary>
    /// In tem cho TÁCH TEM / GHÉP LOT THỦ CÔNG linh kiện bằng đúng mẫu tem thùng linh kiện (ComponentLabelCatalog.Carton),
    /// nên bố cục chỉnh ở "Thiết kế layout tem" áp dụng chung cho tem PO, tem con sau tách và tem ghép.
    /// </summary>
    internal static class ComponentTemLabelPrinter
    {
        /// <summary>In tem thùng theo QR (usp_FVN_ComponentHU_LabelData). Trả true khi người dùng thật sự bấm In.</summary>
        public static bool PrintCartons(IWin32Window owner, IComponentDemandService service, string site, IList<string> qrs, string title)
        {
            if (qrs == null || qrs.Count == 0) return false;
            DataTable labels = service.GetHandlingUnitLabels(site, qrs);
            if (labels == null || labels.Rows.Count == 0)
                throw new InvalidOperationException("Không đọc được dữ liệu tem của các thùng cần in.");
            if (labels.Rows.Count != qrs.Count)
                throw new InvalidOperationException("Chỉ đọc được " + labels.Rows.Count + "/" + qrs.Count + " tem; kiểm tra lại QR thùng.");
            return Print(owner, labels, title);
        }

        /// <summary>
        /// In tem ghép LOT: mỗi tem ghép là MỘT tem, QR = FVNG|id (quét một lần ở màn hình xuất), dòng LOT = chuỗi LOT1-SL1,LOT2-SL2,
        /// số lượng = tổng SL ghép, ô Maker ghi số tem ghép.
        /// </summary>
        public static bool PrintCombines(IWin32Window owner, IEnumerable<DataTable> combines, string title)
        {
            DataTable labels = CartonTable();
            int seq = 0;
            foreach (DataTable rows in combines)
            {
                if (rows == null || rows.Rows.Count == 0) continue;
                DataRow h = rows.Rows[0];
                seq++;
                labels.Rows.Add(
                    Convert.ToInt64(h["ComponentLotCombineId"], CultureInfo.InvariantCulture),
                    DateTime.Today,
                    seq,
                    Txt(h, "PartNo"),
                    rows.Rows.Cast<DataRow>().Select(r => Txt(r, "PartDescription")).FirstOrDefault(x => x.Length > 0) ?? string.Empty,
                    0,
                    string.Empty,
                    "TEM GHÉP " + Txt(h, "CombineNo"),
                    Txt(h, "CombineQrPayload"),
                    Txt(h, "LotChain"),
                    0,
                    Convert.ToDecimal(h["TotalQty"], CultureInfo.InvariantCulture));
            }
            if (labels.Rows.Count == 0) return false;
            return Print(owner, labels, title);
        }

        private static bool Print(IWin32Window owner, DataTable labels, string title)
        {
            IList<string> overflow = ComponentPoLabelData.FindOverflow(ComponentPoLabelData.PrepareCarton(labels, DateTime.Now));
            if (overflow.Count > 0)
            {
                string warn = overflow.Count + " tem có chữ không vừa ô, sẽ bị co nhỏ hoặc cắt:\r\n" +
                              string.Join("\r\n", overflow.Take(8)) + (overflow.Count > 8 ? "\r\n..." : string.Empty) +
                              "\r\n\r\nVẫn tiếp tục in?";
                if (XtraMessageBox.Show(owner, warn, "Tem có chữ quá dài", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) != DialogResult.Yes)
                    return false;
            }
            return ComponentPoLabelSheet.Print(owner, labels, title);
        }

        /// <summary>Cùng cột với MES.usp_FVN_ComponentPO_LabelData / usp_FVN_ComponentHU_LabelData.</summary>
        private static DataTable CartonTable()
        {
            var t = new DataTable();
            t.Columns.Add("ComponentLotId", typeof(long));
            t.Columns.Add("LotIssueDate", typeof(DateTime));
            t.Columns.Add("Seq", typeof(int));
            t.Columns.Add("PartNo", typeof(string));
            t.Columns.Add("PartDescription", typeof(string));
            t.Columns.Add("LineNo", typeof(int));
            t.Columns.Add("SupplierCode", typeof(string));
            t.Columns.Add("SupplierName", typeof(string));
            t.Columns.Add("QrPayload", typeof(string));
            t.Columns.Add("LotNo", typeof(string));
            t.Columns.Add("TemNo", typeof(int));
            t.Columns.Add("IssuedQty", typeof(decimal));
            return t;
        }

        private static string Txt(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]).Trim();
        }
    }
}