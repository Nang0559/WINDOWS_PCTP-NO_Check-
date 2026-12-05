using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading.Tasks;

namespace PCTP.Shared.Enums
{
    public enum NguonXuLyBatThuong
    {
        TraNoiBo = 1,
        KhachTra = 2,
        /// <summary>Linh kiện NG (kho PART): tồn kho/giao bù đi qua MES canonical, không dùng SlotLot/StockTP.</summary>
        LinhKienNG = 3
    }
}
