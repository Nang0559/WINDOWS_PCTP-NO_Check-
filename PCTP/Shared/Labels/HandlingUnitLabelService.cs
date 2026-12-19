using System;
using System.Data;
using System.Data.SqlClient;
using System.Drawing.Printing;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;

namespace PCTP.Shared.Labels
{
    /// <summary>
    /// Single database gateway for original/reprint print history across HU and typed non-HU label identities.
    /// HU entry points preserve existing QR aliases; typed subject entry points preserve pallet and operation identities.
    /// This class does not generate replacement QR or alter inventory.
    /// </summary>
    public static class HandlingUnitLabelService
    {
        public static DataTable RequestLabelPrint(
            string qrPayload, string printPurpose, string reprintReason, string previousLabelDisposition,
            long? replacesLabelPrintId, string labelTemplateCode, string labelTemplateVersion,
            int copyCount, string idempotencyKey)
        {
            if (string.IsNullOrWhiteSpace(qrPayload))
                throw new ArgumentException("Thiếu QR tem.", "qrPayload");
            if (qrPayload.Trim().Length > PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength)
                throw new ArgumentException("QR tem vượt quá giới hạn " + PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength + " ký tự của HU.", "qrPayload");
            if (string.IsNullOrWhiteSpace(printPurpose))
                throw new ArgumentException("Thiếu loại in ORIGINAL/REPRINT.", "printPurpose");
            if (string.IsNullOrWhiteSpace(labelTemplateCode) || string.IsNullOrWhiteSpace(labelTemplateVersion))
                throw new ArgumentException("Thiếu mã mẫu tem hoặc phiên bản mẫu.");
            if (copyCount <= 0) throw new ArgumentOutOfRangeException("copyCount");
            if (string.IsNullOrWhiteSpace(idempotencyKey))
                throw new ArgumentException("Thiếu khóa chống gửi lặp.", "idempotencyKey");

            EnsureLabelIdentity(qrPayload);

            return Query("MES.usp_FVN_HandlingUnit_LabelPrintRequest", cmd =>
            {
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qrPayload.Trim();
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

        /// <summary>Explicitly register the existing component carton QR as an HU identity before looking up its print history.</summary>
        public static void EnsureLabelIdentityForPrint(string qrPayload)
        {
            if (string.IsNullOrWhiteSpace(qrPayload)) throw new ArgumentException("Thiếu QR tem.", "qrPayload");
            if (qrPayload.Trim().Length > PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) throw new ArgumentException("QR tem vượt quá giới hạn " + PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength + " ký tự của HU.", "qrPayload");
            EnsureLabelIdentity(qrPayload.Trim());
        }

        /// <summary>
        /// Resolve the existing QR to a HU. For component carton QR this creates only the HU identity shell
        /// before the first print; inventory and HU content are still created/posted by the receipt workflow.
        /// FG QR must already identify an existing HU.
        /// </summary>
        private static void EnsureLabelIdentity(string qrPayload)
        {
            Query("MES.usp_FVN_HandlingUnit_EnsureLabelIdentity", cmd =>
            {
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qrPayload.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
        }

        /// <summary>Shared print API for existing non-HU label identities (pallets and operation labels).</summary>
        public static DataTable RequestLabelPrintForSubject(
            string subjectType, long subjectId, string qrPayload, string printPurpose,
            string reprintReason, string reprintNote, string previousLabelDisposition,
            long? replacesLabelPrintId, string labelTemplateCode, string labelTemplateVersion,
            int copyCount, string idempotencyKey)
        {
            if (string.IsNullOrWhiteSpace(subjectType)) throw new ArgumentException("Thiếu loại định danh tem.", "subjectType");
            if (subjectId <= 0) throw new ArgumentOutOfRangeException("subjectId");
            if (string.IsNullOrWhiteSpace(qrPayload)) throw new ArgumentException("Thiếu QR tem.", "qrPayload");
            if (qrPayload.Trim().Length > PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) throw new ArgumentException("QR tem vượt quá " + PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength + " ký tự.", "qrPayload");
            if (string.IsNullOrWhiteSpace(printPurpose)) throw new ArgumentException("Thiếu loại in ORIGINAL/REPRINT.", "printPurpose");
            if (string.IsNullOrWhiteSpace(labelTemplateCode) || string.IsNullOrWhiteSpace(labelTemplateVersion))
                throw new ArgumentException("Thiếu mã mẫu tem hoặc phiên bản mẫu.");
            if (copyCount <= 0) throw new ArgumentOutOfRangeException("copyCount");
            if (string.IsNullOrWhiteSpace(idempotencyKey)) throw new ArgumentException("Thiếu khóa chống gửi lặp.", "idempotencyKey");

            return Query("MES.usp_FVN_LabelPrint_Request", cmd =>
            {
                cmd.Parameters.Add("@LabelSubjectType", SqlDbType.VarChar, 32).Value = subjectType.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@LabelSubjectId", SqlDbType.BigInt).Value = subjectId;
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qrPayload.Trim();
                cmd.Parameters.Add("@PrintPurpose", SqlDbType.VarChar, 8).Value = printPurpose.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@ReprintReason", SqlDbType.VarChar, 20).Value =
                    string.IsNullOrWhiteSpace(reprintReason) ? (object)DBNull.Value : reprintReason.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@ReprintNote", SqlDbType.NVarChar, 300).Value =
                    string.IsNullOrWhiteSpace(reprintNote) ? (object)DBNull.Value : reprintNote.Trim();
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

        public static DataTable RegisterLegacyPrintedComponentCombine(long combineId, string qrPayload, string labelTemplateCode)
        {
            if (combineId <= 0) throw new ArgumentOutOfRangeException("combineId");
            if (string.IsNullOrWhiteSpace(qrPayload)) throw new ArgumentException("Thiếu QR tem ghép.", "qrPayload");
            if (string.IsNullOrWhiteSpace(labelTemplateCode)) throw new ArgumentException("Thiếu mẫu tem.", "labelTemplateCode");
            return Query("MES.usp_FVN_LabelPrint_RegisterLegacyComponentCombine", cmd =>
            {
                cmd.Parameters.Add("@ComponentLotCombineId", SqlDbType.BigInt).Value = combineId;
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qrPayload.Trim();
                cmd.Parameters.Add("@LabelTemplateCode", SqlDbType.NVarChar, 80).Value = labelTemplateCode.Trim();
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
        }

        public static void ValidateHandlingUnitQrForSite(string siteCode, string qrPayload)
        {
            if (string.IsNullOrWhiteSpace(siteCode)) throw new ArgumentException("Thiếu Site.", "siteCode");
            if (string.IsNullOrWhiteSpace(qrPayload)) throw new ArgumentException("Thiếu QR thùng.", "qrPayload");
            DataTable resolved = Query("MES.usp_FVN_HandlingUnit_ResolveQr", cmd =>
            {
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qrPayload.Trim();
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = siteCode.Trim();
            });
            bool found = false;
            foreach (DataRow row in resolved.Rows)
            {
                if (resolved.Columns.Contains("MatchKind") &&
                    string.Equals(Convert.ToString(row["MatchKind"]), "HU", StringComparison.Ordinal) &&
                    resolved.Columns.Contains("HandlingUnitId") && row["HandlingUnitId"] != DBNull.Value)
                {
                    found = true;
                    break;
                }
            }
            if (!found)
                throw new InvalidOperationException("QR không phải mã thùng HU thuộc Site " + siteCode.Trim() + ".");
        }

        public static DataTable LabelPrintHistoryByQr(string qrPayload)
        {
            if (string.IsNullOrWhiteSpace(qrPayload)) throw new ArgumentException("Thiếu QR tem.", "qrPayload");
            if (qrPayload.Trim().Length > PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength) throw new ArgumentException("QR tem vượt quá " + PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength + " ký tự.", "qrPayload");
            return Query("MES.usp_FVN_LabelPrint_HistoryByQr", cmd =>
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qrPayload.Trim());
        }

        public static DataTable LabelPrintHistoryForSubject(string subjectType, long subjectId)
        {
            if (string.IsNullOrWhiteSpace(subjectType)) throw new ArgumentException("Thiếu loại định danh tem.", "subjectType");
            if (subjectId <= 0) throw new ArgumentOutOfRangeException("subjectId");
            return Query("MES.usp_FVN_LabelPrint_History", cmd =>
            {
                cmd.Parameters.Add("@LabelSubjectType", SqlDbType.VarChar, 32).Value = subjectType.Trim().ToUpperInvariant();
                cmd.Parameters.Add("@LabelSubjectId", SqlDbType.BigInt).Value = subjectId;
            });
        }

        public static DataTable CompleteLabelPrint(
            long labelPrintId, string printStatus, string printerName, string workstationName, string failureReason)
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

        public static string GetDefaultPrinterName()
        {
            string printer = new PrinterSettings().PrinterName;
            return string.IsNullOrWhiteSpace(printer) ? "UNKNOWN" : printer.Trim();
        }

        /// <summary>True when a prior print succeeded or failed after dispatch; a replacement must be audited as REPRINT.</summary>
        public static bool NeedsReprint(DataTable history)
        {
            if (history == null || !history.Columns.Contains("PrintStatus")) return false;
            foreach (DataRow row in history.Rows)
            {
                string status = Convert.ToString(row["PrintStatus"]);
                if (string.Equals(status, "PRINTED", StringComparison.OrdinalIgnoreCase)
                    || string.Equals(status, "FAILED", StringComparison.OrdinalIgnoreCase))
                    return true;
            }
            return false;
        }

        public static DataTable LabelPrintHistory(string qrPayload)
        {
            if (string.IsNullOrWhiteSpace(qrPayload))
                throw new ArgumentException("Thiếu QR tem.", "qrPayload");
            if (qrPayload.Trim().Length > PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength)
                throw new ArgumentException("QR tem vượt quá giới hạn " + PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength + " ký tự của HU.", "qrPayload");
            return Query("MES.usp_FVN_HandlingUnit_LabelPrintHistory", cmd =>
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, PCTP.Shared.Labels.FvnLabelCodec.MaxQrLength).Value = qrPayload.Trim());
        }

        private static DataTable Query(string procedure, Action<SqlCommand> bind)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure })
            {
                bind(cmd);
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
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
