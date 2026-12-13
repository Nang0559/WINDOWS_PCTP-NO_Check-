using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using PCTP.ClassSQL;
using PCTP.Domain.Entities;
using PCTP.Infrastructure.Security;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Tách thùng thành phẩm THẬT (tạo HU + QR mới) và chứng từ ghép LOT khi giao hàng (migration 290).
    /// Chỉ mức thùng; không tách / ghép pallet.
    /// </summary>
    public static class FgCartonService
    {
        public const string HandlingUnitQrPrefix = "FVN-HU:";

        public static bool IsCartonQr(string raw)
        {
            return !string.IsNullOrWhiteSpace(raw) && raw.Trim().StartsWith(HandlingUnitQrPrefix, StringComparison.OrdinalIgnoreCase);
        }

        /// <summary>Thông tin thùng (SL hiệu lực sau các lần tách, có tách được không). null nếu QR không phải thùng của Site.</summary>
        public static DataRow GetCarton(string site, string qr)
        {
            DataTable t = Query("MES.usp_FVN_FgHU_Get", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@QrPayload", qr.Trim());
            });
            return t.Rows.Count == 0 ? null : t.Rows[0];
        }

        /// <summary>Phần 1 ở lại thùng gốc, các phần sau là HU mới. Trả về các thùng sau tách (Seq, QrPayload, Quantity...).</summary>
        public static DataTable SplitCarton(string site, string sourceQr, IList<int> parts, string reason, string idempotencyKey)
        {
            if (parts == null || parts.Count < 2 || parts.Any(p => p <= 0))
                throw new InvalidOperationException("Cần 2-3 phần có số lượng nguyên dương.");
            return Query("MES.usp_FVN_FgHU_SplitMulti", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@SourceQrPayload", sourceQr.Trim());
                cmd.Parameters.AddWithValue("@QuantityList", string.Join(";", parts.Select(p => p.ToString(System.Globalization.CultureInfo.InvariantCulture))));
                cmd.Parameters.AddWithValue("@Reason", reason);
                cmd.Parameters.AddWithValue("@ActorCode", Actor());
                cmd.Parameters.AddWithValue("@IdempotencyKey", idempotencyKey);
            });
        }

        /// <summary>Dữ liệu in 11 cột (như GHEPLOT), QRCODE = QR thùng để quét giao theo thùng.</summary>
        public static DataTable LabelData(string site, IEnumerable<string> qrs)
        {
            return Query("MES.usp_FVN_FgHU_LabelData", cmd =>
            {
                cmd.Parameters.AddWithValue("@SiteCode", site);
                cmd.Parameters.AddWithValue("@QrList", string.Join(";", qrs));
            });
        }

        /// <summary>
        /// Gọi khi bấm IN tem ghép ở phiếu giao (phiên MES): ghi chứng từ ghép và tách thùng thật nếu cần.
        /// In lại không tạo trùng (cùng chuỗi LOT => trả chứng từ cũ).
        /// </summary>
        public static DataTable RecordLotCombine(Guid deliverySessionId, IEnumerable<GhepLotItem> selected)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("Thiếu phiên giao hàng.", "deliverySessionId");
            string pairs = string.Join(";", (selected ?? Enumerable.Empty<GhepLotItem>())
                .Where(r => r != null && !string.IsNullOrWhiteSpace(r.MaHang) && !string.IsNullOrWhiteSpace(r.Lot))
                .Select(r => r.MaHang.Trim() + "|" + r.Lot.Trim()));
            if (pairs.Length == 0) throw new InvalidOperationException("Chưa chọn dòng ghép LOT.");
            return Query("MES.usp_FVN_Delivery_RecordFgLotCombine", cmd =>
            {
                cmd.Parameters.Add("@DeliverySessionId", SqlDbType.UniqueIdentifier).Value = deliverySessionId;
                cmd.Parameters.AddWithValue("@Pairs", pairs);
                cmd.Parameters.AddWithValue("@ActorCode", Actor());
            });
        }

        /// <summary>Kế hoạch ghép của phiên: mỗi dòng cần ghép kèm Cần / Đủ / Thiếu / số thùng dự kiến tách (migration 291).</summary>
        public static DataTable GetCombinePlan(Guid deliverySessionId)
        {
            if (deliverySessionId == Guid.Empty) throw new ArgumentException("Thiếu phiên giao hàng.", "deliverySessionId");
            return Query("MES.usp_FVN_Delivery_FgCombinePlan", cmd =>
                cmd.Parameters.Add("@DeliverySessionId", SqlDbType.UniqueIdentifier).Value = deliverySessionId);
        }

        /// <summary>QR các thùng phải dán tem mới sau khi tách: thùng mới và thùng gốc đã đổi số lượng.</summary>
        public static IList<string> CartonQrs(IEnumerable<long> combineIds)
        {
            var qrs = new List<string>();
            DataTable t = Query("MES.usp_FVN_FgLotCombine_CartonQrs", cmd =>
                cmd.Parameters.AddWithValue("@FgLotCombineIds", string.Join(";", combineIds)));
            foreach (DataRow r in t.Rows)
            {
                string qr = Convert.ToString(r["QrPayload"]);
                if (!qrs.Contains(qr)) qrs.Add(qr);
            }
            return qrs;
        }

        /// <summary>Ghi nhận tem ghép đã in ra giấy.</summary>
        public static void MarkPrinted(IEnumerable<long> combineIds)
        {
            Query("MES.usp_FVN_FgLotCombine_MarkPrinted", cmd =>
            {
                cmd.Parameters.AddWithValue("@FgLotCombineIds", string.Join(";", combineIds));
                cmd.Parameters.AddWithValue("@ActorCode", Actor());
            });
        }

        /// <summary>
        /// Tạo yêu cầu in tem gốc/in lại cho HU hiện có. REPRINT giữ nguyên QR và bắt buộc ghi
        /// lý do + cách xử lý tem cũ. Cần migration 294; chưa tự động gọi từ form in hiện hữu.
        /// </summary>
        public static DataTable RequestLabelPrint(
            string qrPayload,
            string printPurpose,
            string reprintReason,
            string previousLabelDisposition,
            long? replacesLabelPrintId,
            string labelTemplateCode,
            string labelTemplateVersion,
            int copyCount,
            string idempotencyKey)
        {
            if (string.IsNullOrWhiteSpace(qrPayload))
                throw new ArgumentException("Thiếu QR thùng.", "qrPayload");
            if (string.IsNullOrWhiteSpace(printPurpose))
                throw new ArgumentException("Thiếu loại in ORIGINAL/REPRINT.", "printPurpose");
            if (string.IsNullOrWhiteSpace(labelTemplateCode) || string.IsNullOrWhiteSpace(labelTemplateVersion))
                throw new ArgumentException("Thiếu mã mẫu tem hoặc phiên bản mẫu.");
            if (copyCount <= 0)
                throw new ArgumentOutOfRangeException("copyCount", "Số bản in phải lớn hơn 0.");
            if (string.IsNullOrWhiteSpace(idempotencyKey))
                throw new ArgumentException("Thiếu khóa chống gửi lặp.", "idempotencyKey");

            return Query("MES.usp_FVN_HandlingUnit_LabelPrintRequest", cmd =>
            {
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, 120).Value = qrPayload.Trim();
                cmd.Parameters.Add("@PrintPurpose", SqlDbType.VarChar, 8).Value = printPurpose.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@ReprintReason", SqlDbType.VarChar, 20).Value =
                    string.IsNullOrWhiteSpace(reprintReason) ? (object)DBNull.Value : reprintReason.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@PreviousLabelDisposition", SqlDbType.VarChar, 16).Value =
                    string.IsNullOrWhiteSpace(previousLabelDisposition) ? (object)DBNull.Value : previousLabelDisposition.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@ReplacesLabelPrintId", SqlDbType.BigInt).Value =
                    replacesLabelPrintId.HasValue ? (object)replacesLabelPrintId.Value : DBNull.Value;
                cmd.Parameters.Add("@LabelTemplateCode", SqlDbType.NVarChar, 80).Value = labelTemplateCode.Trim();
                cmd.Parameters.Add("@LabelTemplateVersion", SqlDbType.NVarChar, 40).Value = labelTemplateVersion.Trim();
                cmd.Parameters.Add("@CopyCount", SqlDbType.Int).Value = copyCount;
                cmd.Parameters.Add("@RequestedBy", SqlDbType.NVarChar, 128).Value = Actor();
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = idempotencyKey.Trim();
            });
        }

        /// <summary>Ghi nhận kết quả thực tế do máy in trả về cho một yêu cầu tem.</summary>
        public static DataTable CompleteLabelPrint(
            long labelPrintId,
            string printStatus,
            string printerName,
            string workstationName,
            string failureReason)
        {
            if (labelPrintId <= 0) throw new ArgumentOutOfRangeException("labelPrintId");
            if (string.IsNullOrWhiteSpace(printStatus))
                throw new ArgumentException("Thiếu trạng thái PRINTED/FAILED/CANCELLED.", "printStatus");

            return Query("MES.usp_FVN_HandlingUnit_LabelPrintComplete", cmd =>
            {
                cmd.Parameters.Add("@LabelPrintId", SqlDbType.BigInt).Value = labelPrintId;
                cmd.Parameters.Add("@PrintStatus", SqlDbType.VarChar, 12).Value = printStatus.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@PrinterName", SqlDbType.NVarChar, 128).Value =
                    string.IsNullOrWhiteSpace(printerName) ? (object)DBNull.Value : printerName.Trim();
                cmd.Parameters.Add("@WorkstationName", SqlDbType.NVarChar, 128).Value =
                    string.IsNullOrWhiteSpace(workstationName) ? (object)DBNull.Value : workstationName.Trim();
                cmd.Parameters.Add("@FailureReason", SqlDbType.NVarChar, 400).Value =
                    string.IsNullOrWhiteSpace(failureReason) ? (object)DBNull.Value : failureReason.Trim();
            });
        }

        /// <summary>Lịch sử in tem của đúng QR HU; không sinh QR hoặc HU mới.</summary>
        public static DataTable LabelPrintHistory(string qrPayload)
        {
            if (string.IsNullOrWhiteSpace(qrPayload))
                throw new ArgumentException("Thiếu QR thùng.", "qrPayload");
            return Query("MES.usp_FVN_HandlingUnit_LabelPrintHistory", cmd =>
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, 120).Value = qrPayload.Trim());
        }

        private static DataTable Query(string procedure, Action<SqlCommand> bind)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure })
            {
                bind(cmd);
                new SqlDataAdapter(cmd).Fill(result);
            }
            return result;
        }

        private static string Actor()
        {
            try
            {
                string actor = AuthorizationGuard.ActorCode;
                return string.IsNullOrWhiteSpace(actor) ? Environment.UserName : actor;
            }
            catch { return Environment.UserName; }
        }
    }
}
