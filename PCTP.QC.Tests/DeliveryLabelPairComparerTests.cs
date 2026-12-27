using System.Collections.Generic;
using System.Linq;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Đối chiếu tem FCC ↔ tem khách chỉ dựa trên Delivery.Labels (tem định nghĩa động).</summary>
public sealed class DeliveryLabelPairComparerTests
{
    private static CustomerLabelField F(string key, int index, bool required = true, string type = "STRING", bool removeSpaces = false) =>
        new CustomerLabelField { Key = key, Index = index, Required = required, Type = type, RemoveSpaces = removeSpaces };

    private static CustomerLabelFormat Fcc4() => new CustomerLabelFormat
    {
        Name = "FCC-4", Role = LabelRole.Fcc, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 4, Match = @"^LOT-[0-9]+:PART-A:[0-9]{2}/[0-9]{2}/[0-9]{4}:",
        Fields = new List<CustomerLabelField> { F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1, removeSpaces: true), F(LabelKey.Date, 2, required: false), F(LabelKey.Qty, 3, type: "INT") }
    };

    private static CustomerLabelFormat HvnLot() => new CustomerLabelFormat
    {
        Name = "HVN", Role = LabelRole.Customer, Pairing = LabelPairing.Lot, Mode = LabelMode.Delimited, Delimiter = ":", MinFieldCount = 4, Match = @"^LOT-[0-9]+:PART-A:X:",
        Fields = new List<CustomerLabelField> { F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1, removeSpaces: true), F(LabelKey.Qty, 3, type: "INT") }
    };

    private static CustomerLabelSpec Spec(params CustomerLabelFormat[] f) => new CustomerLabelSpec { Formats = f.ToList() };

    [Fact]
    public void MatchingLotAndQty_Pass_AndLotComesFromFcc()
    {
        bool ok = DeliveryLabelPairComparer.TryCompare(Spec(Fcc4(), HvnLot()),
            "LOT-1:PART-A:29/10/2026:20", "lot-1:PART-A:x:20", null, out var r, out var error);
        Assert.True(ok, error);
        Assert.Equal("LOT-1", r.LotNo);
        Assert.Equal(20, r.Qty);
    }

    [Fact]
    public void DifferentLot_Fails()
    {
        Assert.False(DeliveryLabelPairComparer.TryCompare(Spec(Fcc4(), HvnLot()),
            "LOT-1:PART-A:29/10/2026:20", "LOT-2:PART-A:x:20", null, out _, out var error));
        Assert.Contains("khác LOT", error);
    }

    [Fact]
    public void DifferentQty_Fails()
    {
        Assert.False(DeliveryLabelPairComparer.TryCompare(Spec(Fcc4(), HvnLot()),
            "LOT-1:PART-A:29/10/2026:20", "LOT-1:PART-A:x:30", null, out _, out var error));
        Assert.Contains("khác số lượng", error);
    }

    [Fact]
    public void CustomerLabelInFccSlot_IsRejected()
    {
        Assert.False(DeliveryLabelPairComparer.TryCompare(Spec(Fcc4(), HvnLot()),
            "LOT-1:PART-A:29/10/2026:20", "LOT-1:PART-A:29/10/2026:20", null, out _, out var error));
        Assert.Contains("không phải CUSTOMER", error);
    }

    [Fact]
    public void NoFormatsConfigured_Fails()
    {
        Assert.False(DeliveryLabelPairComparer.TryCompare(new CustomerLabelSpec(), "a", "b", null, out _, out var error));
        Assert.Contains("Delivery.Labels", error);
    }
}
