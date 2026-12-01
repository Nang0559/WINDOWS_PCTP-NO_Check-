using System;
using System.Windows.Forms;

namespace PCTP.Modules.IfsSync
{
    /// <summary>Hộp thoại chọn nơi lưu file .xlsx dùng chung cho các màn IFS Sync.</summary>
    internal static class ExcelExportHelper
    {
        /// <returns>Đường dẫn file hoặc null nếu người dùng hủy.</returns>
        public static string AskPath(IWin32Window owner, string baseName)
        {
            using (var dialog = new SaveFileDialog())
            {
                dialog.Filter = "Excel File (*.xlsx)|*.xlsx";
                dialog.FileName = baseName + "_" + DateTime.Now.ToString("yyyyMMdd_HHmmss") + ".xlsx";
                return dialog.ShowDialog(owner) == DialogResult.OK ? dialog.FileName : null;
            }
        }
    }
}
