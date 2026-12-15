using DevExpress.XtraEditors;
using PCTP.ClassSQL;
using PCTP.Modules.GiaoHangKhach.Controls;
using PCTP.Infrastructure.Security;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Shared.Common;
using System;
using System.Windows.Forms;

namespace PCTP.Modules.GiaoHangKhach.SubForm
{
    /// <summary>Cửa sổ chứa <see cref="UploadedOrderManagerControl"/>: xem / sửa / xóa đơn đã upload.</summary>
    public class FRM_QuanLyDonUpload : XtraForm
    {
        private readonly UploadedOrderManagerControl _ctrl = new UploadedOrderManagerControl();

        /// <summary>Có lưu thay đổi ít nhất một lần (để form gọi biết cần nạp lại lưới đơn).</summary>
        public bool DaThayDoi { get; private set; }

        private readonly string _customerNo;
        private readonly string _orderTable;

        public FRM_QuanLyDonUpload(SQLPROVIDER sql, string orderTable, string title)
            : this(sql, orderTable, title, null) { }

        /// <param name="customerNo">Có mã khách thì mỗi lần Lưu thành công sẽ đối soát lại yêu cầu xuất 20-PART (CORQ) của khách đó.</param>
        public FRM_QuanLyDonUpload(SQLPROVIDER sql, string orderTable, string title, string customerNo)
        {
            _customerNo = customerNo;
            _orderTable = orderTable;
            AuthorizationGuard.Demand("SHIPPING.ORDER_UPLOAD", "VIEW");
            Text = string.IsNullOrWhiteSpace(title) ? $"Đơn đã upload — {orderTable}" : title;
            Size = new System.Drawing.Size(1150, 650);
            StartPosition = FormStartPosition.CenterParent;

            _ctrl.DaLuu += (s, e) =>
            {
                DaThayDoi = true;
                ReconcilePartRequests();
            };
            Controls.Add(_ctrl);
            _ctrl.Configure(sql.B7R2_FCCdb, orderTable);
        }

        /// <summary>
        /// Thêm / sửa / xóa dòng đơn làm yêu cầu CORQ cũ lỗi thời (số lượng, mã, dòng bị xóa). Đối soát ngay sau khi lưu để
        /// request được cập nhật / giữ / hủy theo đúng quy tắc của import, thay vì chờ lần upload kế tiếp.
        /// </summary>
        private void ReconcilePartRequests()
        {
            if (string.IsNullOrWhiteSpace(_customerNo)) return;
            Cursor previous = Cursor.Current;
            try
            {
                Cursor.Current = Cursors.WaitCursor;
                CustomerOrderPartReconciler.Result r = CustomerOrderPartReconciler.Run(
                    AppSettingsSiteContext.Default.SiteCode, _customerNo, _orderTable, CustomerOrderPartReconciler.SafeActor());
                string message = CustomerOrderPartReconciler.DescribeForUser(r, _customerNo);
                if (message != null)
                    XtraMessageBox.Show(this, message, "Yêu cầu xuất 20-PART", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally { Cursor.Current = previous; }
        }
    }
}
