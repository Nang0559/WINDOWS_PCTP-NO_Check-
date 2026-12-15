using PCTP.Modules.XuatKho.Models;
using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Modules.XuatKho.Interfaces
{
    public interface IStockExportRepository
    {
        /// <summary>SLCONLAI hiện tại của LOT — dùng để validate trước khi trừ.</summary>
        int GetSlConLai(string lotNo);


        List<StockTpLotInfo> FindLotsWithStock(string maHang, string lotNo);
    }
}
