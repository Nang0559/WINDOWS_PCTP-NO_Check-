using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;
using PCTP.ClassSQL;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Labels;

namespace PCTP.Modules.MesPlanning
{
    /// <summary>Một HU đầu ra của chứng từ tách/ghép: QR mới, SL và yêu cầu in ORIGINAL đang chờ.</summary>
    public sealed class HandlingUnitOperationOutput
    {
        public long HandlingUnitId;
        public string QrPayload = string.Empty;
        public decimal Quantity;
        public long? PendingPrintId;
        public bool AlreadyPrinted;
    }

    /// <summary>Chứng từ SPLIT/MERGE DRAFT đã lập, chưa ghi sổ (Giai đoạn 4, phần 1).</summary>
    public sealed class HandlingUnitOperationDraft
    {
        public long OperationId;
        public string OperationType = string.Empty;
        public readonly List<HandlingUnitOperationOutput> Outputs = new List<HandlingUnitOperationOutput>();
        public IList<string> OutputQrs { get { return Outputs.Select(o => o.QrPayload).ToList(); } }
    }

    /// <summary>
    /// Cổng C# duy nhất tới cơ chế tách/ghép HU chung (migration 293–303: usp_FVN_HandlingUnitOperation_*).
    /// Quy trình: DRAFT (chứng từ + dòng nguồn + HU đầu ra mới + yêu cầu in ORIGINAL) -> in tem mới -> POST.
    /// POST mới khóa (RETIRED) HU nguồn; QR nguồn không được dùng lại. Mọi HU đầu ra đều có QR FVN-HU mới.
    /// Giai đoạn 1: một HU = một PartNo + một LOT, tách/ghép toàn bộ số lượng HU nguồn, nên MERGE chỉ ghép thùng cùng LOT.
    /// Không ghi tồn kho; tách/ghép chỉ đổi định danh thùng.
    /// </summary>
    public static class HandlingUnitOperationService
    {
        public const int MinSplitParts = 2;
        public const int MaxSplitParts = 10;

        private sealed class Source
        {
            public long HandlingUnitId;
            public string Qr = string.Empty;
            public string PartNo = string.Empty;
            public long MaterialLotId;
            public decimal Quantity;
        }

        /// <summary>Lập chứng từ SPLIT DRAFT: nguồn 1 thùng nguyên số lượng -> N thùng mới (mọi phần đều có QR mới).</summary>
        public static HandlingUnitOperationDraft DraftSplit(string site, string sourceQr, IList<decimal> parts, string reason,
            string idempotencyKey, string labelTemplateCode, string labelTemplateVersion)
        {
            RequireText(site, "Site"); RequireText(sourceQr, "QR thùng nguồn"); RequireText(reason, "Lý do");
            RequireText(idempotencyKey, "Khóa chống gửi lặp"); RequireText(labelTemplateCode, "Mã mẫu tem"); RequireText(labelTemplateVersion, "Phiên bản mẫu tem");
            if (parts == null || parts.Count < MinSplitParts || parts.Count > MaxSplitParts)
                throw new InvalidOperationException("Tách cần từ " + MinSplitParts + " đến " + MaxSplitParts + " phần.");
            if (parts.Any(p => p <= 0m)) throw new InvalidOperationException("Mọi phần tách phải lớn hơn 0.");

            Source src = ResolveSource(site, sourceQr);
            if (parts.Sum() != src.Quantity)
                throw new InvalidOperationException("Tổng các phần (" + parts.Sum().ToString("#,##0.######", CultureInfo.CurrentCulture) +
                    ") phải bằng đúng số lượng thùng (" + src.Quantity.ToString("#,##0.######", CultureInfo.CurrentCulture) + ").");

            var draft = new HandlingUnitOperationDraft { OperationType = "SPLIT" };
            draft.OperationId = CreateOperation(site, "SPLIT", reason, idempotencyKey);
            try
            {
                AddLine(draft.OperationId, 1, "SOURCE", src);
                for (int i = 0; i < parts.Count; i++)
                    draft.Outputs.Add(CreateOutput(draft.OperationId, i + 2, src, parts[i], labelTemplateCode, labelTemplateVersion));
                AttachPendingPrintIds(draft);
            }
            catch (Exception ex)
            {
                TryCancel(draft.OperationId, "Tự hủy khi lập chứng từ tách: " + ex.Message);
                throw;
            }
            return draft;
        }

        /// <summary>Lập chứng từ MERGE DRAFT: nhiều thùng nguồn cùng mã hàng và cùng LOT -> 1 thùng mới.</summary>
        public static HandlingUnitOperationDraft DraftMerge(string site, IList<string> sourceQrs, string reason,
            string idempotencyKey, string labelTemplateCode, string labelTemplateVersion)
        {
            RequireText(site, "Site"); RequireText(reason, "Lý do"); RequireText(idempotencyKey, "Khóa chống gửi lặp");
            RequireText(labelTemplateCode, "Mã mẫu tem"); RequireText(labelTemplateVersion, "Phiên bản mẫu tem");
            if (sourceQrs == null) throw new InvalidOperationException("Chưa có thùng nguồn.");
            List<string> qrs = sourceQrs.Select(q => (q ?? string.Empty).Trim()).ToList();
            if (qrs.Count < 2 || qrs.Count > 20) throw new InvalidOperationException("Ghép cần từ 2 đến 20 thùng.");
            if (qrs.Any(q => q.Length == 0) || qrs.Distinct(StringComparer.Ordinal).Count() != qrs.Count)
                throw new InvalidOperationException("Danh sách thùng nguồn rỗng hoặc trùng QR.");

            List<Source> sources = qrs.Select(q => ResolveSource(site, q)).ToList();
            if (sources.Select(s => s.PartNo).Distinct(StringComparer.OrdinalIgnoreCase).Count() != 1)
                throw new InvalidOperationException("Các thùng ghép phải cùng một mã hàng.");
            if (sources.Select(s => s.MaterialLotId).Distinct().Count() != 1)
                throw new InvalidOperationException(
                    "Giai đoạn 1: một thùng chỉ chứa một LOT nên chỉ ghép được các thùng cùng LOT. Ghép khác LOT dùng chứng từ tem ghép LOT.");

            var draft = new HandlingUnitOperationDraft { OperationType = "MERGE" };
            draft.OperationId = CreateOperation(site, "MERGE", reason, idempotencyKey);
            try
            {
                for (int i = 0; i < sources.Count; i++) AddLine(draft.OperationId, i + 1, "SOURCE", sources[i]);
                draft.Outputs.Add(CreateOutput(draft.OperationId, sources.Count + 1, sources[0], sources.Sum(s => s.Quantity),
                    labelTemplateCode, labelTemplateVersion));
                AttachPendingPrintIds(draft);
            }
            catch (Exception ex)
            {
                TryCancel(draft.OperationId, "Tự hủy khi lập chứng từ ghép: " + ex.Message);
                throw;
            }
            return draft;
        }

        /// <summary>Ghi sổ chứng từ (HU nguồn -> RETIRED, HU đầu ra -> IN_STOCK). SQL từ chối nếu tem mới chưa PRINTED.</summary>
        public static DataTable Post(long operationId)
        {
            if (operationId <= 0) throw new ArgumentOutOfRangeException("operationId");
            return Query("MES.usp_FVN_HandlingUnitOperation_Post", cmd =>
            {
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
        }

        /// <summary>Hủy chứng từ còn DRAFT (HU đầu ra thành VOID, QR không bao giờ dùng lại).</summary>
        public static void Cancel(long operationId, string reason)
        {
            if (operationId <= 0) throw new ArgumentOutOfRangeException("operationId");
            RequireText(reason, "Lý do hủy");
            Query("MES.usp_FVN_HandlingUnitOperation_Cancel", cmd =>
            {
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                cmd.Parameters.Add("@CancelReason", SqlDbType.NVarChar, 400).Value = Truncate(reason.Trim(), 400);
            });
        }

        // ------------------------------------------------------------------ nội bộ
        private static Source ResolveSource(string site, string qr)
        {
            DataTable resolved = Query("MES.usp_FVN_HandlingUnit_ResolveQr", cmd =>
            {
                cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, 500).Value = qr.Trim();
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site.Trim();
            });
            DataRow hu = resolved.Rows.Cast<DataRow>().FirstOrDefault(r => string.Equals(Text(r, "MatchKind"), "HU", StringComparison.Ordinal));
            if (hu == null || hu["HandlingUnitId"] == DBNull.Value)
                throw new InvalidOperationException("QR " + qr.Trim() + " không phải thùng (HU) của Site " + site.Trim() + ".");
            string life = Text(hu, "LifecycleState");
            if (!string.Equals(life, "IN_STOCK", StringComparison.Ordinal))
                throw new InvalidOperationException("Thùng " + qr.Trim() + " đang ở trạng thái " + (life.Length == 0 ? "(không rõ)" : life) +
                    "; chỉ tách/ghép thùng IN_STOCK (đã nhập kho, chưa xuất, chưa giữ).");

            long huId = Convert.ToInt64(hu["HandlingUnitId"], CultureInfo.InvariantCulture);
            // Đọc trực tiếp nội dung HU (một dòng LOT/HU ở Giai đoạn 1) để lấy MaterialLotId cho dòng chứng từ.
            DataTable content = QueryText(
                "SELECT c.MaterialLotId,c.PartNo,c.PackedQty FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=@HandlingUnitId",
                cmd => cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = huId);
            DataRow row = content.Rows.Count == 1 ? content.Rows[0] : null;
            if (row == null || !content.Columns.Contains("MaterialLotId") || !content.Columns.Contains("PartNo"))
                throw new InvalidOperationException("Không đọc được nội dung (LOT, mã hàng) của thùng " + qr.Trim() + ". Giai đoạn 1 yêu cầu đúng một LOT trên mỗi thùng.");
            decimal qty = hu["EffectiveQty"] == DBNull.Value ? 0m : Convert.ToDecimal(hu["EffectiveQty"], CultureInfo.InvariantCulture);
            if (qty <= 0m) throw new InvalidOperationException("Thùng " + qr.Trim() + " không còn số lượng hiệu lực.");
            return new Source
            {
                HandlingUnitId = huId,
                Qr = qr.Trim(),
                PartNo = Text(hu, "PartNo").Length > 0 ? Text(hu, "PartNo") : Text(row, "PartNo"),
                MaterialLotId = Convert.ToInt64(row["MaterialLotId"], CultureInfo.InvariantCulture),
                Quantity = qty
            };
        }

        private static long CreateOperation(string site, string type, string reason, string key)
        {
            DataTable t = Query("MES.usp_FVN_HandlingUnitOperation_Create", cmd =>
            {
                cmd.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site.Trim();
                cmd.Parameters.Add("@OperationType", SqlDbType.VarChar, 12).Value = type;
                cmd.Parameters.Add("@Reason", SqlDbType.NVarChar, 400).Value = Truncate(reason.Trim(), 400);
                cmd.Parameters.Add("@IdempotencyKey", SqlDbType.NVarChar, 180).Value = Truncate(key.Trim(), 180);
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                var op = cmd.Parameters.Add("@OperationId", SqlDbType.BigInt); op.Direction = ParameterDirection.Output;
            });
            if (t.Rows.Count != 1) throw new InvalidOperationException("Không lập được chứng từ " + type + ".");
            return Convert.ToInt64(t.Rows[0]["OperationId"], CultureInfo.InvariantCulture);
        }

        private static void AddLine(long operationId, int lineNo, string role, Source s)
        {
            Query("MES.usp_FVN_HandlingUnitOperation_AddLine", cmd =>
            {
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                cmd.Parameters.Add("@LineNo", SqlDbType.Int).Value = lineNo;
                cmd.Parameters.Add("@LineRole", SqlDbType.VarChar, 8).Value = role;
                cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt).Value = s.HandlingUnitId;
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = s.MaterialLotId;
                cmd.Parameters.Add("@PartNo", SqlDbType.NVarChar, 100).Value = s.PartNo;
                var q = cmd.Parameters.Add("@Quantity", SqlDbType.Decimal); q.Precision = 19; q.Scale = 6; q.Value = s.Quantity;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
            });
        }

        private static HandlingUnitOperationOutput CreateOutput(long operationId, int lineNo, Source like, decimal qty, string template, string version)
        {
            long huId = 0; string qr = null;
            DataTable t = Query("MES.usp_FVN_HandlingUnitOperation_CreateOutput", cmd =>
            {
                cmd.Parameters.Add("@OperationId", SqlDbType.BigInt).Value = operationId;
                cmd.Parameters.Add("@LineNo", SqlDbType.Int).Value = lineNo;
                cmd.Parameters.Add("@MaterialLotId", SqlDbType.BigInt).Value = like.MaterialLotId;
                var q = cmd.Parameters.Add("@Quantity", SqlDbType.Decimal); q.Precision = 19; q.Scale = 6; q.Value = qty;
                cmd.Parameters.Add("@ActorCode", SqlDbType.NVarChar, 128).Value = Actor();
                cmd.Parameters.Add("@LabelTemplateCode", SqlDbType.NVarChar, 80).Value = template.Trim();
                cmd.Parameters.Add("@LabelTemplateVersion", SqlDbType.NVarChar, 40).Value = version.Trim();
                var h = cmd.Parameters.Add("@HandlingUnitId", SqlDbType.BigInt); h.Direction = ParameterDirection.Output;
                var p = cmd.Parameters.Add("@QrPayload", SqlDbType.NVarChar, 120); p.Direction = ParameterDirection.Output;
            });
            // Procedure trả SELECT HandlingUnitId, QrPayload (lần đầu và khi replay); OUTPUT là dự phòng.
            if (t.Rows.Count == 1)
            {
                huId = Convert.ToInt64(t.Rows[0]["HandlingUnitId"], CultureInfo.InvariantCulture);
                qr = Text(t.Rows[0], "QrPayload");
            }
            if (huId <= 0 || string.IsNullOrEmpty(qr)) throw new InvalidOperationException("Không tạo được HU đầu ra (dòng " + lineNo + ").");
            return new HandlingUnitOperationOutput { HandlingUnitId = huId, QrPayload = qr, Quantity = qty };
        }

        private static void AttachPendingPrintIds(HandlingUnitOperationDraft draft)
        {
            foreach (HandlingUnitOperationOutput o in draft.Outputs)
            {
                DataTable history = HandlingUnitLabelService.LabelPrintHistory(o.QrPayload);
                if (!history.Columns.Contains("LabelPrintId") || !history.Columns.Contains("PrintStatus")) continue;
                DataRow latest = history.Rows.Cast<DataRow>()
                    .OrderByDescending(r => Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture)).FirstOrDefault();
                o.AlreadyPrinted = latest != null && string.Equals(Text(latest, "PrintStatus"), "PRINTED", StringComparison.OrdinalIgnoreCase);
                if (o.AlreadyPrinted) continue;
                DataRow pending = history.Rows.Cast<DataRow>()
                    .Where(r => string.Equals(Text(r, "PrintStatus"), "REQUESTED", StringComparison.OrdinalIgnoreCase))
                    .OrderByDescending(r => Convert.ToInt64(r["LabelPrintId"], CultureInfo.InvariantCulture)).FirstOrDefault();
                if (pending != null) o.PendingPrintId = Convert.ToInt64(pending["LabelPrintId"], CultureInfo.InvariantCulture);
            }
            // Replay cùng IdempotencyKey: HU đầu ra có thể đã PRINTED ở lần trước (PendingPrintId = null) -> chỉ cần ghi sổ.
            if (draft.Outputs.Any(o => !o.PendingPrintId.HasValue && !o.AlreadyPrinted))
                throw new InvalidOperationException("HU đầu ra chưa có yêu cầu in ORIGINAL đang chờ và chưa PRINTED; không thể ghi sổ.");
        }

        private static void TryCancel(long operationId, string reason)
        {
            try { Cancel(operationId, reason); }
            catch { /* giữ nguyên lỗi gốc; chứng từ DRAFT còn lại sẽ được dọn bằng màn hình đối soát */ }
        }

        private static DataTable Query(string procedure, Action<SqlCommand> bind)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(procedure, cn) { CommandType = CommandType.StoredProcedure, CommandTimeout = 90 })
            {
                bind(cmd);
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
            }
            return result;
        }

        private static DataTable QueryText(string sql, Action<SqlCommand> bind)
        {
            var result = new DataTable();
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(sql, cn) { CommandType = CommandType.Text, CommandTimeout = 60 })
            {
                bind(cmd);
                using (var adapter = new SqlDataAdapter(cmd)) adapter.Fill(result);
            }
            return result;
        }

        private static string Text(DataRow row, string name)
        {
            return row == null || !row.Table.Columns.Contains(name) || row[name] == DBNull.Value ? string.Empty : Convert.ToString(row[name]).Trim();
        }

        private static void RequireText(string value, string label)
        {
            if (string.IsNullOrWhiteSpace(value)) throw new ArgumentException("Thiếu " + label + ".");
        }

        private static string Truncate(string value, int max) { return value.Length <= max ? value : value.Substring(0, max); }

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
