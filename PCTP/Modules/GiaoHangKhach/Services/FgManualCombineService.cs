using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Xml.Linq;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Đã ngừng hỗ trợ (migration 380): luồng ghép LOT thủ công legacy FVN_FgLotCombine. Dùng chứng từ HU chung (HandlingUnitOperationService).</summary>
    public static class FgManualCombineService
    {
        [Obsolete("MES.usp_FVN_FgManualCombine đã bị loại bỏ (migration 380). Dùng HandlingUnitOperationService.DraftMerge + QR FVN v3.")]
        public static DataSet Run(string site, IEnumerable<KeyValuePair<string, decimal>> cartons, decimal? targetQty,
            bool commit, string idempotencyKey)
        {
            throw new NotSupportedException("MES.usp_FVN_FgManualCombine đã bị loại bỏ (migration 380). Dùng HandlingUnitOperationService.DraftMerge + QR FVN v3.");
        }

        [Obsolete("MES.usp_FVN_FgManualCombine_List đã bị loại bỏ (migration 380).")]
        public static DataTable ListOpen(string site)
        {
            return new DataTable();
        }

        [Obsolete("MES.usp_FVN_FgLotCombine_Void đã bị loại bỏ (migration 380).")]
        public static void Void(long combineId, string reason)
        {
            throw new NotSupportedException("MES.usp_FVN_FgLotCombine_Void đã bị loại bỏ (migration 380).");
        }

        [Obsolete("dbo.usp_FVN_Delivery_StageGhepLotPrint / usp_FVN_Report_MergeLotLabel đã bị loại bỏ (migration 380).")]
        public static DataTable LabelData(string site, string partNo, string lotChain)
        {
            throw new NotSupportedException("Thủ tục in tem ghép legacy đã bị loại bỏ (migration 380). Dùng FvnLabelPrintTable + FVN_CARTON/FVN_PALLET.");
        }
    }
}
