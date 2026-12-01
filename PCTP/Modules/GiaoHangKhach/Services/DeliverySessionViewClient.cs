using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Repositories;
using System;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Read-only View station facade. Every read is scoped by the persisted
    /// DeliverySessionId; it has no hostname table, DDL, scan or stock-write API.
    /// </summary>
    public sealed class DeliverySessionViewClient
    {
        private readonly DeliverySessionReadModelRepository _repository;

        public DeliverySessionViewClient(DeliverySessionReadModelRepository repository)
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
            return _repository.LoadReadModel(session.DeliverySessionId);
        }
    }
}
