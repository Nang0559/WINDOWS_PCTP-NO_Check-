using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Repositories;
using System;
using System.Data;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public interface IDeliverySessionReadModelSource
    {
        DataTable LoadReadModel(Guid deliverySessionId);
    }

    /// <summary>
    /// Read-only View station facade. Every read is scoped by the persisted
    /// DeliverySessionId; it has no hostname table, DDL, scan or stock-write API.
    /// </summary>
    public sealed class DeliverySessionViewClient
    {
        private readonly IDeliverySessionReadModelSource _repository;

        public DeliverySessionViewClient(IDeliverySessionReadModelSource repository)
        {
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public DataTable Load(DeliverySessionContext session)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (session.DeliverySessionId == Guid.Empty)
                throw new ArgumentException("DeliverySessionId không hợp lệ.", nameof(session));

            // Stored procedure MES.usp_FVN_DeliverySession_ReadModel filters on this ID.
            // No dynamic table names or client-side snapshot are involved.
            DataTable readModel = _repository.LoadReadModel(session.DeliverySessionId);
            if (readModel == null || readModel.Rows.Count == 0)
                throw new InvalidOperationException("Không tìm thấy DeliverySessionId trên MES server.");
            if (!readModel.Columns.Contains("DeliverySessionLineId")
                || !readModel.Rows.Cast<DataRow>().Any(row => !row.IsNull("DeliverySessionLineId")))
                throw new InvalidOperationException("Delivery Session tồn tại nhưng chưa có dòng đơn. Không thể mở grid giao hàng rỗng.");

            string returnedId = Convert.ToString(readModel.Rows[0]["DeliverySessionId"]);
            string returnedSite = Convert.ToString(readModel.Rows[0]["SiteCode"]);
            string returnedCustomer = Convert.ToString(readModel.Rows[0]["CustomerNo"]);
            string returnedMode = Convert.ToString(readModel.Rows[0]["DeliveryMode"]);
            DateTime returnedDate = Convert.ToDateTime(readModel.Rows[0]["SessionDate"]).Date;
            if (!string.Equals(returnedId, session.DeliverySessionId.ToString("D"), StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Read model trả về session ID không khớp.");
            if (!string.Equals(returnedSite, session.SiteCode, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliverySession thuộc Site khác.");
            if (!string.Equals(returnedCustomer, session.CustomerNo, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliverySession thuộc khách hàng khác.");
            if (!string.Equals(returnedMode, session.DeliveryMode, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliveryMode trên session không khớp MP/SP đang chọn.");
            if (returnedDate != session.SessionDate.Date)
                throw new InvalidOperationException("SessionDate trên server không khớp ngày đang mở.");

            return readModel;
        }
    }
}
