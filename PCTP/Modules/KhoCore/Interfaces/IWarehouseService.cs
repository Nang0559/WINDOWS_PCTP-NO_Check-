using PCTP.Modules.KhoCore.Models;

using System.Collections.Generic;
using System.Data;


namespace PCTP.Modules.KhoVatLy.Application.Interfaces
{
    public interface IWarehouseService
    {
        List<Warehouse> GetAll();

        //void Save(Warehouse warehouse);

        string GetProductName(string itemCode);
        InspectionConfig GetInspectionConfig(string itemCode);
        bool Exists(string warehouseName);
        List<string> GetRackNames(string warehouseName);
        DataTable GetActiveItemList();

        /// <summary>
        /// Kho đã khai báo của Site hiện tại (đã lọc theo phạm vi dữ liệu của tài khoản): WarehouseId, Name, IfsWarehouseCode, IfsLocationNo, RackCount.
        /// Kho chỉ được TẠO ở màn khai báo hệ thống (Map Kho PCTP ↔ Kho IFS), không tạo ở màn Đăng ký Rack.
        /// </summary>
        DataTable GetWarehouseOptions();

        /// <summary>
        /// Đăng ký Rack cho một Kho ĐÃ khai báo: tạo Rack mới + đủ RowCount*ColumnCount Slot trống với capacity chỉ định,
        /// rồi đồng bộ Location IFS của Kho xuống Slot mới. Toàn bộ chạy trong 1 transaction.
        /// </summary>
        void RegisterRack(
            int warehouseId, string rackName,
            int rowCount, int columnCount, int slotCapacity);


    }
}
