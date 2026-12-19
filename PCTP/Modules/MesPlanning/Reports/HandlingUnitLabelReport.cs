using PCTP.Shared.Labels;

namespace PCTP.Modules.MesPlanning.Reports
{
    /// <summary>
    /// Tem thùng HU thành phẩm (FG_HU_CARTON) theo UNIFIED_LABEL_STANDARD.md §5.1: tiêu đề "FVN - CARTON", PartNo, Site,
    /// TOTAL (khi nhiều LOT), LabelId, QR FVN và từng dòng LOT/Qty/Uom. Bố cục dùng chung với <see cref="FvnLabelReport"/>;
    /// lớp này giữ tên cũ để layout .repx đã lưu và mã tem FG_HU_CARTON không đổi. Dữ liệu PHẢI qua
    /// <see cref="HandlingUnitLabelData.Prepare"/> (dựng từ QR FVN v3, không ghép chữ riêng).
    /// </summary>
    public sealed class HandlingUnitLabelReport : FvnLabelReport
    {
    }
}
