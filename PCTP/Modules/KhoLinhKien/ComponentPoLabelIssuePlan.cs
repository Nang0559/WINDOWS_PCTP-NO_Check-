using System;
using System.Collections.Generic;
using System.Data;
using PCTP.Shared.Labels;

namespace PCTP.Modules.KhoLinhKien
{
    /// <summary>Một tem trong kế hoạch của PO (MES.usp_FVN_ComponentPO_PlanLabels, migration 392).</summary>
    public sealed class ComponentPoLabelPlanRow
    {
        public long PurchaseOrderLineId { get; set; }
        public int LineNo { get; set; }
        public int Seq { get; set; }
        public int TemNo { get; set; }
        public string PlanKey { get; set; }
        public string LabelId { get; set; }
        public string SiteCode { get; set; }
        public string PartNo { get; set; }
        public string LotNo { get; set; }
        public decimal Qty { get; set; }
        public string Uom { get; set; }
        public DateTime LotIssueDate { get; set; }
        public string PackageSpecCode { get; set; }
        public string PackageSpecVersion { get; set; }
    }

    /// <summary>Phần thuần (không chạm DB) của phát hành tem PO: dựng QR v3 từ kế hoạch và bảng MES.tt_FVN_LabelQr. Xem <see cref="ComponentPoLabelIssueService"/>.</summary>
    public static class ComponentPoLabelIssuePlan
    {
        public const string LabelCategory = FvnLabelCodec.CategoryComponent;
        public const string LabelType = FvnLabelCodec.TypeCarton;

        /// <summary>Dựng QR v3 cho từng dòng kế hoạch bằng <see cref="FvnLabelIssuer"/>; LabelId do allocator trả phải đúng LabelId của kế hoạch.</summary>
        public static IList<FvnIssuedLabel> BuildLabels(IList<ComponentPoLabelPlanRow> plan, ILabelIdAllocator allocator, string actorCode)
        {
            if (plan == null) throw new ArgumentNullException("plan");
            if (allocator == null) throw new ArgumentNullException("allocator");
            var issued = new List<FvnIssuedLabel>(plan.Count);
            foreach (ComponentPoLabelPlanRow row in plan)
            {
                FvnIssuedLabel label = FvnLabelIssuer.Issue(
                    allocator, row.SiteCode, LabelCategory, LabelType, row.PartNo,
                    new[] { new FvnLabelContent(row.LotNo, row.Qty, row.Uom) },
                    row.PlanKey, actorCode, row.PackageSpecCode, row.PackageSpecVersion);
                if (!string.Equals(label.Snapshot.LabelId, row.LabelId, StringComparison.Ordinal))
                    throw new InvalidOperationException("LabelId của allocator (" + label.Snapshot.LabelId + ") khác LabelId của kế hoạch tem "
                        + row.PlanKey + " (" + row.LabelId + "). Không phát hành.");
                issued.Add(label);
            }
            return issued;
        }

        /// <summary>Bảng MES.tt_FVN_LabelQr (LabelId, QrPayload) gửi cho IssueLabels.</summary>
        public static DataTable ToLabelQrTable(IEnumerable<FvnIssuedLabel> labels)
        {
            if (labels == null) throw new ArgumentNullException("labels");
            var t = new DataTable();
            t.Columns.Add("LabelId", typeof(string));
            t.Columns.Add("QrPayload", typeof(string));
            var seen = new HashSet<string>(StringComparer.Ordinal);
            foreach (FvnIssuedLabel l in labels)
            {
                if (l == null || l.Snapshot == null || string.IsNullOrWhiteSpace(l.Snapshot.LabelId) || string.IsNullOrWhiteSpace(l.QrText))
                    throw new InvalidOperationException("Kế hoạch tem có LabelId hoặc QR rỗng; không gửi bảng phát hành.");
                FvnLabelSnapshot qrSnapshot; string error;
                if (!FvnLabelCodec.TryDecode(l.QrText, out qrSnapshot, out error) ||
                    !string.Equals(qrSnapshot.LabelId, l.Snapshot.LabelId, StringComparison.Ordinal))
                    throw new InvalidOperationException("QR không mang đúng LabelId của chính dòng kế hoạch " + l.Snapshot.LabelId + ": " + (error ?? "LabelId không khớp."));
                if (!seen.Add(l.Snapshot.LabelId))
                    throw new InvalidOperationException("Kế hoạch phát hành chứa LabelId trùng: " + l.Snapshot.LabelId + ".");
                t.Rows.Add(l.Snapshot.LabelId, l.QrText);
            }
            return t;
        }

        public static IList<ComponentPoLabelPlanRow> ReadPlan(DataTable table)
        {
            var rows = new List<ComponentPoLabelPlanRow>(table.Rows.Count);
            foreach (DataRow r in table.Rows)
                rows.Add(new ComponentPoLabelPlanRow
                {
                    PurchaseOrderLineId = Convert.ToInt64(r["PurchaseOrderLineId"]),
                    LineNo = Convert.ToInt32(r["LineNo"]),
                    Seq = Convert.ToInt32(r["Seq"]),
                    TemNo = Convert.ToInt32(r["TemNo"]),
                    PlanKey = Convert.ToString(r["PlanKey"]),
                    LabelId = Convert.ToString(r["LabelId"]),
                    SiteCode = Convert.ToString(r["SiteCode"]),
                    PartNo = Convert.ToString(r["PartNo"]),
                    LotNo = Convert.ToString(r["LotNo"]),
                    Qty = Convert.ToDecimal(r["Qty"]),
                    Uom = Convert.ToString(r["Uom"]),
                    LotIssueDate = Convert.ToDateTime(r["LotIssueDate"]),
                    PackageSpecCode = table.Columns.Contains("PackageSpecCode") ? Convert.ToString(r["PackageSpecCode"]) : null,
                    PackageSpecVersion = table.Columns.Contains("PackageSpecVersion") ? Convert.ToString(r["PackageSpecVersion"]) : null
                });
            return rows;
        }
    }
}
