using PCTP.Shared.Enums;
using PCTP.Modules.GiaoHangKhach.Models;
using System.Data;

namespace PCTP.Modules.GiaoHangKhach.Models
{
    /// <summary>
    /// Kết quả chuẩn của một lần load đơn hàng.
    /// Chỉ chứa dữ liệu nghiệp vụ, không chứa EventBus/UI state.
    /// </summary>
    public class OrderLoadResult
    {
        public DataTable Orders { get; set; }

        public DataTable HangThieu { get; set; }

        public bool HasMaNG { get; set; }

        public bool HasDifference { get; set; }

        public OrderSourceKind Source { get; set; }

        public OrderCategory Category { get; set; }

        public string Caption { get; set; }

        public string Warning { get; set; }

        public bool IsQr { get; set; }

        public long LoadRequestId { get; set; }

        /// <summary>Persisted session created from this loaded order; null if mapping was not safely resolved.</summary>
        public DeliverySessionContext DeliverySession { get; set; }

        /// <summary>
        /// True when the QR station skipped the legacy TMP/DOCQR staging procedure
        /// (Usp_Qrcode_LOAD_PHIEU_DOCQR2405) because MES Delivery Session is the working state.
        /// The grid then shows the session read model, same as a View terminal.
        /// </summary>
        public bool LegacyStagingSkipped { get; set; }

        /// <summary>Non-blocking reason why automatic session creation was skipped.</summary>
        public string DeliverySessionWarning { get; set; }

        public static OrderLoadResult Empty(OrderLoadContext context)
        {
            return new OrderLoadResult
            {
                Orders = new DataTable(),
                HangThieu = new DataTable(),
                HasMaNG = false,
                HasDifference = false,
                Source = context != null ? context.Source : OrderSourceKind.IFS,
                Category = context != null ? context.Category : OrderCategory.MP,
                Caption = string.Empty,
                Warning = null,
                IsQr = context != null && context.IsBanQR,
                LoadRequestId = context != null ? context.LoadRequestId : 0
            };
        }
    }
}
