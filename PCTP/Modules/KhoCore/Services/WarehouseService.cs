using PCTP.Modules.KhoCore.Models;
using PCTP.Modules.KhoVatLy.Application.Interfaces;
using PCTP.Modules.KhoVatLy.Repositories;
using PCTP.Modules.KhoVatLy.Repository;
using PCTP.Shared.Common;
using PCTP.Infrastructure.Security;
using PCTP.Modules.GiaoHangKhach;
using System.Linq;
using System;
using System.Collections.Generic;
using System.Data;


namespace PCTP.Modules.KhoVatLy.Application.Services
{
    public sealed class WarehouseService : IWarehouseService
    {
        private readonly IWarehouseRepository _repository;
        private readonly IRackRepository _rackRepo;
        private readonly IUnitOfWork _uow;
        public WarehouseService(
            IWarehouseRepository repository, IRackRepository rackRepo, IUnitOfWork uow)
        {
            _repository = repository
                ?? throw new ArgumentNullException(nameof(repository));
            _rackRepo = rackRepo
                ?? throw new ArgumentNullException(nameof(rackRepo));
            _uow = uow
                ?? throw new ArgumentNullException(nameof(uow));
        }
        public DataTable GetWarehouseOptions()
        {
            var session = AuthorizationGuard.Demand("WAREHOUSE.STOCK_VIEW", "VIEW");
            string site = AppSettingsSiteContext.Default.SiteCode;
            DataTable all = _repository.GetWarehouseOptions();
            if (all == null) return new DataTable();
            DataTable result = all.Clone();
            foreach (DataRow row in all.Rows)
            {
                string name = row["Name"] == DBNull.Value ? string.Empty : Convert.ToString(row["Name"]);
                if (session.HasDataScope("WAREHOUSE.STOCK_VIEW", "WAREHOUSE", name, site))
                    result.ImportRow(row);
            }
            return result;
        }

        public void RegisterRack(
            int warehouseId, string rackName,
            int rowCount, int columnCount, int slotCapacity)
        {
            if (warehouseId <= 0)
                throw new ArgumentException("Chọn Kho đã khai báo.");
            if (string.IsNullOrWhiteSpace(rackName))
                throw new ArgumentException("Tên Rack không được rỗng.");
            if (rowCount <= 0 || columnCount <= 0)
                throw new ArgumentException("Số hàng/cột phải lớn hơn 0.");
            if (slotCapacity <= 0)
                throw new ArgumentException("Sức chứa Slot phải lớn hơn 0.");

            string site = AppSettingsSiteContext.Default.SiteCode;
            DataRow warehouse = null;
            foreach (DataRow row in _repository.GetWarehouseOptions().Rows)
            {
                if (Convert.ToInt32(row["WarehouseId"]) == warehouseId) { warehouse = row; break; }
            }
            if (warehouse == null)
                throw new InvalidOperationException("Kho không tồn tại hoặc đang ngừng dùng trong Site " + site + ". Khai báo Kho ở Thiết lập master → Đăng ký Warehouse.");

            string warehouseName = Convert.ToString(warehouse["Name"]);
            var session = AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_ADJUST", "ADMIN", "WAREHOUSE", warehouseName, site);

            if (warehouse["IfsWarehouseCode"] == DBNull.Value || string.IsNullOrWhiteSpace(Convert.ToString(warehouse["IfsWarehouseCode"])))
                throw new InvalidOperationException("Kho \"" + warehouseName + "\" chưa gắn Kho IFS. Map Kho PCTP ↔ Kho IFS ở Thiết lập master → Đăng ký Warehouse trước khi khai báo Rack.");
            bool hasLocation = warehouse["IfsLocationNo"] != DBNull.Value && !string.IsNullOrWhiteSpace(Convert.ToString(warehouse["IfsLocationNo"]));

            _uow.Begin();
            try
            {
                if (_rackRepo.Exists(warehouseId, rackName))
                    throw new InvalidOperationException("Rack \"" + rackName.Trim() + "\" đã tồn tại trong Kho \"" + warehouseName + "\".");

                int rackId = _rackRepo.Create(warehouseId, rackName, rowCount, columnCount);

                int slotCount = rowCount * columnCount;
                for (int i = 1; i <= slotCount; i++)
                    _rackRepo.InsertSlot(rackId, i, slotCapacity);

                // Slot mới thừa hưởng Location IFS của Kho (IFS không có Rack / Slot).
                if (hasLocation)
                    _rackRepo.SyncSlotLocations(warehouseId, session.ActorCode);

                _uow.Commit();
            }
            catch
            {
                _uow.Rollback();
                throw;
            }
        }
        public List<Warehouse> GetAll()
        {
            var session = AuthorizationGuard.Demand("WAREHOUSE.STOCK_VIEW", "VIEW");
            return (_repository.GetAllWarehouses() ?? new List<Warehouse>())
                .Where(w => w != null && session.HasDataScope(
                    "WAREHOUSE.STOCK_VIEW", "WAREHOUSE", w.Name, AppSettingsSiteContext.Default.SiteCode)).ToList();
        }
        public bool Exists(string warehouseName)
        {
            AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_VIEW", "VIEW", "WAREHOUSE", warehouseName, AppSettingsSiteContext.Default.SiteCode);
            if (string.IsNullOrWhiteSpace(warehouseName)) return false;
            return _repository.Exists(warehouseName);
        }
        public List<string> GetRackNames(string warehouseName)
        {
            AuthorizationGuard.DemandActionAndScope("WAREHOUSE.STOCK_VIEW", "VIEW", "WAREHOUSE", warehouseName, AppSettingsSiteContext.Default.SiteCode);
            if (string.IsNullOrWhiteSpace(warehouseName))
                return new List<string>();
            return _repository.GetRackNames(warehouseName);
        }
        public DataTable GetActiveItemList()
        {
            AuthorizationGuard.Demand("WAREHOUSE.STOCK_VIEW", "VIEW");
            return _repository.GetActiveItemList();
        }

        public string GetProductName(string itemCode)
        {
            AuthorizationGuard.Demand("WAREHOUSE.STOCK_VIEW", "VIEW");
            if (string.IsNullOrWhiteSpace(itemCode))
                return string.Empty;

            return _repository.GetProductNameByCode(itemCode);
        }
        public InspectionConfig GetInspectionConfig(string itemCode)
        {
            AuthorizationGuard.Demand("SHIPPING.DISPATCH", "VIEW");
            if (string.IsNullOrWhiteSpace(itemCode)) return null;
            return _repository.GetInspectionConfig(itemCode);
        }

    }
}
