using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Repositories;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Enums;
using System;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Creates a durable session only when IFS/MES resolves every customer code
    /// through the approved customer -> catalog -> factory-part mapping.
    /// Unresolved/ambiguous rows never get guessed or partially inserted.
    /// </summary>
    public sealed class DeliverySessionLoadCoordinator
    {
        private readonly DeliverySessionOrderAdapter _adapter;
        private readonly DeliveryStockPartResolver _partResolver;
        private readonly DeliverySessionReadModelRepository _repository;

        public DeliverySessionLoadCoordinator(DeliverySessionOrderAdapter adapter,
            DeliveryStockPartResolver partResolver, DeliverySessionReadModelRepository repository)
        {
            _adapter = adapter ?? throw new ArgumentNullException(nameof(adapter));
            _partResolver = partResolver ?? throw new ArgumentNullException(nameof(partResolver));
            _repository = repository ?? throw new ArgumentNullException(nameof(repository));
        }

        public DeliverySessionContext Create(DataTable orderRows, string siteCode, string customerNo,
            OrderCategory category, OrderSourceKind source, DateTime sessionDate, string deliveryHour)
        {
            if (orderRows == null || orderRows.Rows.Count == 0)
                throw new InvalidOperationException("Không tạo MES session từ đơn hàng rỗng.");
            if (string.IsNullOrWhiteSpace(siteCode) || string.IsNullOrWhiteSpace(customerNo))
                throw new InvalidOperationException("Thiếu SiteCode hoặc CustomerNo để tạo MES session.");
            if (!orderRows.Columns.Contains("MAHANG"))
                throw new InvalidOperationException("Nguồn đơn không có MAHANG (CustomerPartNo); không thể resolve mã khách.");
            string sourceCode = ToSourceCode(source);
            string mode = category == OrderCategory.SP ? "SP" : "MP";
            // No implicit profile defaults: require the exact source/mode mapping
            // before the transaction creates a session or its order lines.
            _repository.RequireCustomerProfile(siteCode, customerNo, mode, sourceCode);
            string actor = AuthorizationGuard.ActorCode;
            return _adapter.CreateSessionFromOrders(orderRows, siteCode, customerNo,
                category == OrderCategory.SP ? "SP" : "MP", sourceCode,
                sessionDate, deliveryHour, actor, row =>
                {
                    string customerPart = Convert.ToString(row["MAHANG"]).Trim();
                    StockPartResolution resolution = _partResolver.Resolve(siteCode, customerNo, customerPart);
                    if (!resolution.IsUsable)
                        throw new InvalidOperationException(resolution.Message);
                    return new DeliverySessionPartMapping
                    {
                        CustomerPartNo = customerPart,
                        CatalogNo = resolution.CatalogNo,
                        FactoryPartNo = resolution.StockPartNo,
                        Description = Read(row, "TENHANG"),
                        Uom = !string.IsNullOrEmpty(Read(row, "DVT")) ? Read(row, "DVT") : Read(row, "DV")
                    };
                });
        }

        /// <summary>
        /// Dùng lại phiên PREPARING (đã có tem quét, đang giữ tồn) cùng Site/khách/ngày/MP-SP/nguồn đơn/giờ giao
        /// thay vì tạo thêm phiên mới mỗi lần tải lại phiếu. Không dùng lại phiên OPEN rỗng (chưa giữ tồn gì).
        /// Trả null khi không có phiên phù hợp: bên gọi tạo phiên mới như cũ.
        /// </summary>
        public DeliverySessionContext TryResume(string siteCode, string customerNo, OrderCategory category,
            OrderSourceKind source, DateTime sessionDate, string deliveryHour)
        {
            if (string.IsNullOrWhiteSpace(siteCode) || string.IsNullOrWhiteSpace(customerNo)) return null;
            string mode = category == OrderCategory.SP ? "SP" : "MP";
            string sourceCode = ToSourceCode(source);
            DataTable sessions = _repository.ListSessions(siteCode, customerNo, sessionDate, mode);   // mới nhất trước
            if (sessions == null || !sessions.Columns.Contains("DeliverySessionId")
                || !sessions.Columns.Contains("SessionStatus")) return null;
            bool hasHour = sessions.Columns.Contains("DeliveryHour");
            bool hasSource = sessions.Columns.Contains("OrderSource");
            string wantHour = NormalizeHour(deliveryHour);
            foreach (DataRow row in sessions.Rows)
            {
                if (!string.Equals(Convert.ToString(row["SessionStatus"]), "PREPARING", StringComparison.OrdinalIgnoreCase)) continue;
                if (hasSource && !string.Equals(Convert.ToString(row["OrderSource"]), sourceCode, StringComparison.OrdinalIgnoreCase)) continue;
                string haveHour = hasHour ? NormalizeHour(Convert.ToString(row["DeliveryHour"])) : string.Empty;
                if (!string.Equals(haveHour, wantHour, StringComparison.OrdinalIgnoreCase)) continue;
                Guid id;
                if (!Guid.TryParse(Convert.ToString(row["DeliverySessionId"]), out id) || id == Guid.Empty) continue;
                return new DeliverySessionContext(id, siteCode.Trim(), customerNo.Trim(), mode, sessionDate.Date);
            }
            return null;
        }

        private static string NormalizeHour(string hour)
            => (hour ?? string.Empty).Replace("'", string.Empty).Trim();

        public DataTable LoadReadModel(DeliverySessionContext session)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            return _repository.LoadReadModel(session);
        }

        private static string ToSourceCode(OrderSourceKind source)
        {
            switch (source)
            {
                case OrderSourceKind.IFS: return "IFS";
                case OrderSourceKind.TableOrder: return "TABLE_ORDER";
                case OrderSourceKind.GiaoDB: return "GIAODB";
                default: throw new InvalidOperationException("Nguồn đơn không hỗ trợ tạo MES session: " + source);
            }
        }

        private static string Read(DataRow row, string column)
            => row.Table.Columns.Contains(column) && row[column] != DBNull.Value
                ? Convert.ToString(row[column]).Trim() : string.Empty;
    }
}
