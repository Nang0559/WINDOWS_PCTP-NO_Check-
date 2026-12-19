using System;
using System.Collections.Generic;
using System.Data;
using System.Globalization;
using System.Linq;
using System.Windows.Forms;
using DevExpress.XtraEditors;
using DevExpress.XtraReports.UI;
using PCTP.Modules.MesPlanning;
using PCTP.Shared.Labels;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Một nhịp dùng chung của chứng từ HU chung ở màn hình giao hàng: kiểm yêu cầu in đang chờ (REQUESTED, đúng mẫu + phiên bản) →
    /// in tem HU mới → người vận hành xác nhận → ghi sổ. Không in được / không xác nhận thì HỦY chứng từ, HU nguồn giữ nguyên.
    /// </summary>
    public static class HuOperationPrintFlow
    {
        /// <summary>
        /// labelData: đúng một dòng cho mỗi HU đầu ra, theo thứ tự đầu ra của chứng từ; QRCODE được ghi đè bằng QR HU mới.
        /// Trả true khi đã in đạt và ghi sổ. Lỗi ghi sổ sau khi tem đã in: ném lỗi kèm số chứng từ, KHÔNG hủy (tem đã dán).
        /// </summary>
        public static bool PrintAndPost(string site, HandlingUnitOperationDraft draft, string template, DataTable labelData, string what)
        {
            if (draft == null || draft.Outputs.Count == 0) throw new InvalidOperationException("Chứng từ không có HU đầu ra.");
            HandlingUnitOperationService.DemandPrintPermission(draft.OperationId);
            List<HandlingUnitOperationOutput> toPrint = draft.Outputs.Where(o => o.PendingPrintId.HasValue).ToList();
            if (toPrint.Count > 0)
            {
                if (labelData == null || labelData.Rows.Count != draft.Outputs.Count || !labelData.Columns.Contains("QRCODE"))
                {
                    Abandon(draft.OperationId, "Dữ liệu tem không khớp số HU đầu ra.");
                    throw new InvalidOperationException("Dữ liệu tem (" + (labelData == null ? 0 : labelData.Rows.Count) + " dòng) không khớp " + draft.Outputs.Count + " HU đầu ra; đã hủy chứng từ.");
                }
                for (int i = 0; i < draft.Outputs.Count; i++) labelData.Rows[i]["QRCODE"] = draft.Outputs[i].QrPayload;

                string version = LabelLayoutStore.GetVersion(template);
                foreach (HandlingUnitOperationOutput o in toPrint)
                {
                    DataTable history = HandlingUnitLabelService.LabelPrintHistory(o.QrPayload);
                    DataRow pending = history.Rows.Cast<DataRow>().FirstOrDefault(r => history.Columns.Contains("LabelPrintId")
                        && Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture) == o.PendingPrintId.Value);
                    if (pending == null
                        || !string.Equals(Convert.ToString(pending["PrintStatus"]), "REQUESTED", StringComparison.OrdinalIgnoreCase)
                        || !string.Equals(Convert.ToString(pending["LabelTemplateCode"]), template, StringComparison.OrdinalIgnoreCase)
                        || !string.Equals(Convert.ToString(pending["LabelTemplateVersion"]), version, StringComparison.Ordinal))
                    {
                        Abandon(draft.OperationId, "Yêu cầu in tem không còn REQUESTED hoặc đã đổi mẫu / phiên bản.");
                        throw new InvalidOperationException("Yêu cầu in tem của HU " + o.QrPayload + " không còn REQUESTED hoặc đã đổi mẫu / phiên bản; đã hủy chứng từ.");
                    }
                }

                var printIds = toPrint.Select(o => o.PendingPrintId.Value).ToList();
                bool confirmed;
                try
                {
                    bool previewed = false;
                    using (XtraReport report = TachLotPrintService.BuildMergeLabelReport(site, labelData))
                    {
                        var tool = new ReportPrintTool(report);
                        tool.PrintingSystem.EndPrint += (s, e) => previewed = true;
                        tool.ShowPreviewDialog();
                    }
                    if (!previewed)
                    {
                        Complete(printIds, "CANCELLED", null, null);
                        confirmed = false;
                    }
                    else
                    {
                        confirmed = XtraMessageBox.Show("Máy in đã in đủ " + toPrint.Count + " tem (" + what + ") và QR đọc được chưa?",
                            "Xác nhận kết quả in", MessageBoxButtons.YesNo, MessageBoxIcon.Question) == DialogResult.Yes;
                        if (confirmed) Complete(printIds, "PRINTED", HandlingUnitLabelService.GetDefaultPrinterName(), null);
                        else Complete(printIds, "FAILED", null, "Người vận hành xác nhận tem in thiếu hoặc QR không đọc được.");
                    }
                }
                catch (Exception ex)
                {
                    try { Complete(printIds, "FAILED", null, ex.Message); }
                    catch { /* giữ nguyên để quản trị đối soát */ }
                    Abandon(draft.OperationId, "Lỗi khi in tem: " + ex.Message);
                    throw new InvalidOperationException("Không hoàn tất in tem (" + what + "): " + ex.Message + " Đã hủy chứng từ, HU nguồn giữ nguyên.", ex);
                }
                if (!confirmed)
                {
                    Abandon(draft.OperationId, "Tem (" + what + ") chưa in xong; hủy chứng từ.");
                    return false;
                }
            }

            try { HandlingUnitOperationService.Post(draft.OperationId); }
            catch (Exception ex)
            {
                throw new InvalidOperationException("Tem (" + what + ") đã in nhưng ghi sổ chứng từ #" + draft.OperationId.ToString(CultureInfo.InvariantCulture)
                    + " lỗi: " + ex.Message + " KHÔNG in lại; báo quản trị ghi sổ lại chứng từ này.", ex);
            }
            return true;
        }

        private static void Complete(IEnumerable<long> ids, string status, string printer, string failure)
        {
            foreach (long id in ids)
                HandlingUnitLabelService.CompleteLabelPrint(id, status, printer, Environment.MachineName, failure);
        }

        private static void Abandon(long operationId, string reason)
        {
            try { HandlingUnitOperationService.Cancel(operationId, reason); }
            catch { /* chứng từ có thể đã terminal; quản trị đối soát */ }
        }
    }
}
