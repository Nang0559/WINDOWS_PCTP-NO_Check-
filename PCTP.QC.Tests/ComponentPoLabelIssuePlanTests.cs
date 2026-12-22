using System;
using System.Collections.Generic;
using System.Data;
using PCTP.Modules.KhoLinhKien;
using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>docs/LABEL_PRE_RECEIPT_REMOVAL.md §2: tem PO = QR v3 một LOT dựng ở C#, LabelId theo PlanKey, không còn lot|stt.</summary>
public sealed class ComponentPoLabelIssuePlanTests
{
    private sealed class FakeAllocator : ILabelIdAllocator
    {
        public readonly Dictionary<string, string> ByKey = new Dictionary<string, string>();
        public readonly List<string> Calls = new List<string>();
        public string Allocate(string site, string category, string type, string key, string actor)
        {
            Calls.Add(site + "|" + category + "|" + type + "|" + key);
            string id;
            if (!ByKey.TryGetValue(key, out id)) ByKey[key] = id = new Guid(ByKey.Count + 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1).ToString("D");
            return id;
        }
    }

    private static ComponentPoLabelPlanRow Row(int ordinal, string labelId, decimal qty = 600m) => new ComponentPoLabelPlanRow
    {
        PurchaseOrderLineId = 7, LineNo = 1, Seq = ordinal, TemNo = ordinal, PlanKey = "COMPPO-LINE:7:" + ordinal, LabelId = labelId,
        SiteCode = "HN", PartNo = "23123-KPH-9002", LotNo = "26122000001" + "00001", Qty = qty, Uom = "PCS", LotIssueDate = new DateTime(2026, 12, 20), PackageSpecCode = "COMP-SUP-PART", PackageSpecVersion = "1.0"
    };

    [Fact]
    public void Builds_one_lot_component_carton_qr_per_plan_row_with_the_plan_label_id()
    {
        var alloc = new FakeAllocator();
        string id1 = alloc.Allocate("HN", "COMPONENT", "CARTON", "COMPPO-LINE:7:1", "a");
        string id2 = alloc.Allocate("HN", "COMPONENT", "CARTON", "COMPPO-LINE:7:2", "a");
        alloc.Calls.Clear();

        var labels = ComponentPoLabelIssuePlan.BuildLabels(new[] { Row(1, id1), Row(2, id2, 300m) }, alloc, "u");

        Assert.Equal(2, labels.Count);
        Assert.Equal(new[] { "HN|COMPONENT|CARTON|COMPPO-LINE:7:1", "HN|COMPONENT|CARTON|COMPPO-LINE:7:2" }, alloc.Calls);
        foreach (var l in labels)
        {
            Assert.StartsWith(FvnLabelCodec.CompactComponentPrefix, l.QrText, StringComparison.Ordinal);
            Assert.True(l.QrText.Length <= 120, "PO single-LOT QR should fit a compact 120-character target.");
            Assert.DoesNotContain("COMP-SUP-PART", l.QrText, StringComparison.Ordinal);
            Assert.DoesNotContain("FVN1|", l.QrText, StringComparison.Ordinal);
            Assert.Equal(FvnLabelCodec.CategoryComponent, l.Snapshot.LabelCategory);
            Assert.Equal("COMP-SUP-PART", l.Snapshot.PackageSpecCode);
            Assert.Equal("1.0", l.Snapshot.PackageSpecVersion);
            Assert.Single(l.Snapshot.Contents);
        }
        Assert.Equal(300m, labels[1].Snapshot.Contents[0].Quantity);
    }

    [Fact]
    public void Rejects_when_allocator_label_id_differs_from_the_plan()
    {
        var alloc = new FakeAllocator();
        string other = new Guid(99, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1).ToString("D");
        Assert.Throws<InvalidOperationException>(() => ComponentPoLabelIssuePlan.BuildLabels(new[] { Row(1, other) }, alloc, "u"));
    }

    [Fact]
    public void Label_qr_table_carries_exactly_label_id_and_qr()
    {
        var alloc = new FakeAllocator();
        string id1 = alloc.Allocate("HN", "COMPONENT", "CARTON", "COMPPO-LINE:7:1", "a");
        var labels = ComponentPoLabelIssuePlan.BuildLabels(new[] { Row(1, id1) }, alloc, "u");
        DataTable t = ComponentPoLabelIssuePlan.ToLabelQrTable(labels);
        Assert.Equal(new[] { "LabelId", "QrPayload" }, new[] { t.Columns[0].ColumnName, t.Columns[1].ColumnName });
        Assert.Equal(id1, t.Rows[0]["LabelId"]);
        Assert.Equal(labels[0].QrText, t.Rows[0]["QrPayload"]);
    }

    [Fact]
    public void Label_qr_table_rejects_a_qr_mapped_to_another_plan_label_id()
    {
        var alloc = new FakeAllocator();
        string id = alloc.Allocate("HN", "COMPONENT", "CARTON", "COMPPO-LINE:7:1", "a");
        var labels = ComponentPoLabelIssuePlan.BuildLabels(new[] { Row(1, id) }, alloc, "u");
        labels[0].Snapshot.LabelId = new Guid(99, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1).ToString("D");

        Assert.Throws<InvalidOperationException>(() => ComponentPoLabelIssuePlan.ToLabelQrTable(labels));
    }

    [Fact]
    public void Reads_plan_result_set_of_migration_392()
    {
        var t = new DataTable();
        foreach (string c in new[] { "PurchaseOrderLineId", "LineNo", "Seq", "TemNo", "PlanKey", "LabelId", "SiteCode", "PartNo", "LotNo", "Qty", "Uom", "SupplierCode", "LotIssueDate", "PackageSpecCode", "PackageSpecVersion" })
            t.Columns.Add(c, typeof(object));
        t.Rows.Add(7L, 1, 1, 1, "COMPPO-LINE:7:1", "00000000-0000-0000-0000-000000000001", "HN", "P-1", "L-1", 120m, "PCS", "SUP", new DateTime(2026, 12, 20), "COMP-SUP-PART", "1.0");
        var plan = ComponentPoLabelIssuePlan.ReadPlan(t);
        Assert.Equal(("COMPPO-LINE:7:1", 120m, "PCS", "COMP-SUP-PART", "1.0"),
            (plan[0].PlanKey, plan[0].Qty, plan[0].Uom, plan[0].PackageSpecCode, plan[0].PackageSpecVersion));
    }
}
