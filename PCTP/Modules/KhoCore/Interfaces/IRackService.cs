using PCTP.Modules.KhoCore.Models;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.KhoVatLy.Application.Interfaces
{
    public interface IRackService
    {
        List<Rack> GetByWarehouse(int warehouseId);

        Rack GetById(int rackId);

        int Create(
            int warehouseId,
            string rackName,
            int rowCount,
            int columnCount);

        void UpdateLayout(
            int rackId,
            int rowCount,
            int columnCount);

        void Delete(int rackId);

        List<RackRenderInfo> GetRackRenderInfos();

        /// <summary>Rack / Slot của một Area; kiểm tra quyền AREA và WAREHOUSE trước khi trả dữ liệu.</summary>
        List<RackRenderInfo> GetRackRenderInfos(string areaCode);
    }
}
