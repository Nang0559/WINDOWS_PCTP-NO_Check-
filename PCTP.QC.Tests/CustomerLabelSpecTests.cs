using System.Collections.Generic;
using System.Data;
using System.Linq;
using PCTP.Common;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Services;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Cấu trúc tem là dữ liệu (Delivery.Labels trong DeliveryConfigJson), không phải code.
/// Các test này chứng minh cấu hình tái tạo đúng cách tách cứng trước đây (FCC 4/6 trường, tem khách HVN,
/// thẻ Yamaha ISO 15434) và khách đổi cấu trúc tem chỉ cần sửa cấu hình.
/// </summary>
public sealed class CustomerLabelSpecTests
{
    private const string GS = "\u001D";

    private static CustomerLabelField F(string key, int index, bool required = true, string type = "STRING",
        bool removeSpaces = false) =>
        new CustomerLabelField { Key = key, Index = index, Required = required, Type = type, RemoveSpaces = removeSpaces };

    private static CustomerLabelFormat Fcc4() => new CustomerLabelFormat
    {
        Name = "FCC-4", Role = LabelRole.Fcc, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 4,
        Fields = new List<CustomerLabelField>
        {
            F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1, removeSpaces: true), F(LabelKey.Date, 2, required: false), F(LabelKey.Qty, 3, type: "INT")
        }
    };

    private static CustomerLabelFormat Fcc6() => new CustomerLabelFormat
    {
        Name = "FCC-6", Role = LabelRole.Fcc, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 6,
        Fields = new List<CustomerLabelField>
        {
            F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1, removeSpaces: true), F(LabelKey.Date, 2, required: false),
            F(LabelKey.Qty, 3, type: "INT"), F(LabelKey.Counter, 4), F(LabelKey.TemCode, 5)
        }
    };

    private static CustomerLabelFormat HvnCustomer() => new CustomerLabelFormat
    {
        Name = "HVN", Role = LabelRole.Customer, Pairing = LabelPairing.Lot, Mode = LabelMode.Delimited, Delimiter = ":", MinFieldCount = 4,
        Fields = new List<CustomerLabelField>
        {
            F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1, removeSpaces: true), F(LabelKey.Qty, 3, type: "INT")
        }
    };

    private static CustomerLabelFormat YamahaCard() => new CustomerLabelFormat
    {
        Name = "YMVN-CARD", Role = LabelRole.Customer, Pairing = LabelPairing.PoPart, Mode = LabelMode.Identifier,
        // Máy quét hay làm rơi GS/RS: Pattern dự phòng lấy theo vị trí, tên nhóm = Key trường.
        Pattern = @"P(?<PartNo>[A-Z0-9]{14}).*?K(?<OrderNo>\d{5}).*?Q(?<Qty>\d{6})",
        Fields = new List<CustomerLabelField>
        {
            new CustomerLabelField { Key = LabelKey.PartNo, Identifier = "P" },
            new CustomerLabelField { Key = LabelKey.OrderNo, Identifier = "K" },
            new CustomerLabelField { Key = LabelKey.Qty, Identifier = "Q", Type = "INT" }
        }
    };

    private static CustomerLabelSpec Spec(params CustomerLabelFormat[] formats) =>
        new CustomerLabelSpec { Formats = formats.ToList() };

    [Fact]
    public void Fcc4ConfiguredLabelProducesCanonicalFields()
    {
        const string raw = "2610290059924081170005730005:1FP-E6300-01-00-80:29/10/2026:5";
        Assert.True(Spec(Fcc6(), Fcc4()).TryParse(raw, out var label, out var error), error);

        Assert.True(label.IsRole(LabelRole.Fcc));
        Assert.Equal("FCC-4", label.FormatName);
        Assert.Equal("2610290059924081170005730005", label.Get(LabelKey.LotNo));
        Assert.Equal("1FP-E6300-01-00-80", label.Get(LabelKey.PartNo));
        Assert.Equal("5", label.Get(LabelKey.Qty));
    }

    [Fact]
    public void Fcc6ConfiguredTotalLabelProducesCanonicalCounterAndTemCode()
    {
        const string raw = "LOT123:ABC 100:29/10/2026:12:PH0001:TEM777";
        Assert.True(Spec(Fcc4(), Fcc6()).TryParse(raw, out var label, out var error), error);

        Assert.Equal("LOT123", label.Get(LabelKey.LotNo));
        Assert.Equal("ABC100", label.Get(LabelKey.PartNo));
        Assert.Equal("12", label.Get(LabelKey.Qty));
        Assert.Equal("PH0001", label.Get(LabelKey.Counter));
        Assert.Equal("TEM777", label.Get(LabelKey.TemCode));
    }

    [Fact]
    public void CustomerTem_RemovesConfiguredSpacesFromCanonicalPartNo()
    {
        Assert.True(Spec(HvnCustomer()).TryParse("hvn-lot-9:40 100 ABC:x:20", out var label, out var error), error);

        Assert.True(label.IsRole(LabelRole.Customer));
        Assert.Equal("HVN-LOT-9", label.Get(LabelKey.LotNo));
        Assert.Equal("40100ABC", label.Get(LabelKey.PartNo));
        Assert.Equal("20", label.Get(LabelKey.Qty));
    }

    [Theory]
    [InlineData("[)>\u001E06" + GS + "9KY0E" + GS + "PB5VE6300000080" + GS + "V1073" + GS + "3L9204" + GS +
                "K01289" + GS + "Q000700" + GS + "10K" + "                " + GS + "Z" + "       " + GS + "\u001E\u0004")]
    [InlineData("[)>0699KY0EPB5VE6300000080V10733L9204K01289Q00070010K                Z       ")]
    public void YamahaItemCard_WithOrWithoutSeparators_GivesPartOrderAndOrderedQuantity(string raw)
    {
        Assert.True(Spec(YamahaCard()).TryParse(raw, out var label, out var error), error);

        Assert.Equal("B5VE6300000080", label.Get(LabelKey.PartNo));
        Assert.Equal("01289", label.Get(LabelKey.OrderNo));
        Assert.True(label.TryGetInt(LabelKey.Qty, out int qty));
        Assert.Equal(700, qty);
    }

    [Fact]
    public void CardWithoutPartOrOrder_IsRejectedRatherThanGuessed()
    {
        Assert.False(Spec(YamahaCard()).TryParse("[)>0699KY0EV10733L9204Z       ", out _, out var error));
        Assert.Contains("không khớp", error);
    }

    [Fact]
    public void FirstMatchingFormatWins_AndNoMatchExplainsWhy()
    {
        var spec = Spec(Fcc6(), Fcc4(), HvnCustomer());

        Assert.True(spec.TryParse("A:B:C:5", out var label, out _));
        Assert.Equal("FCC-4", label.FormatName);

        Assert.False(spec.TryParse("ONLYONEFIELD", out _, out var error));
        Assert.Contains("không khớp định dạng nào", error);
        Assert.Contains("FCC-6", error);
    }

    [Fact]
    public void MatchGuard_LetsTwoFormatsWithTheSameShapeCoexist()
    {
        var yamaha = new CustomerLabelFormat
        {
            Name = "CUS-A", Role = LabelRole.Customer, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 4,
            Match = "^YMV:",
            Fields = new List<CustomerLabelField> { F(LabelKey.PartNo, 1), F(LabelKey.Qty, 3, type: "INT") }
        };
        var other = new CustomerLabelFormat
        {
            Name = "CUS-B", Role = LabelRole.Customer, Mode = LabelMode.Delimited, Delimiter = ":", FieldCount = 4,
            Fields = new List<CustomerLabelField> { F(LabelKey.PartNo, 2), F(LabelKey.Qty, 3, type: "INT") }
        };
        var spec = Spec(yamaha, other);

        Assert.True(spec.TryParse("YMV:P-1:X:9", out var a, out _));
        Assert.Equal("CUS-A", a.FormatName);
        Assert.Equal("P-1", a.Get(LabelKey.PartNo));

        Assert.True(spec.TryParse("ABC:P-1:X:9", out var b, out _));
        Assert.Equal("CUS-B", b.FormatName);
        Assert.Equal("X", b.Get(LabelKey.PartNo));
    }

    [Fact]
    public void KhachDoiCauTruc_ChiCanSuaCauHinh_FixedPositionVaDinhDangNgay()
    {
        // Khách đổi sang tem không phân cách: LOT(8) + PART(10) + NGÀY(ddMMyyyy) + SL(4).
        var fixedFormat = new CustomerLabelFormat
        {
            Name = "FIXED-V2", Role = LabelRole.Fcc, Mode = LabelMode.Fixed,
            Fields = new List<CustomerLabelField>
            {
                new CustomerLabelField { Key = LabelKey.LotNo, Start = 0, Length = 8 },
                new CustomerLabelField { Key = LabelKey.PartNo, Start = 8, Length = 10 },
                new CustomerLabelField { Key = LabelKey.Date, Start = 18, Length = 8, Type = "DATE", Format = "ddMMyyyy" },
                new CustomerLabelField { Key = LabelKey.Qty, Start = 26, Length = 4, Type = "INT" }
            }
        };

        Assert.True(Spec(fixedFormat).TryParse("L0000042ABCDE12345" + "05112026" + "0030", out var label, out var error), error);
        Assert.Equal("L0000042", label.Get(LabelKey.LotNo));
        Assert.Equal("ABCDE12345", label.Get(LabelKey.PartNo));
        Assert.Equal("2026-11-05", label.Get(LabelKey.Date));
        Assert.Equal("30", label.Get(LabelKey.Qty));
    }

    [Fact]
    public void RegexMode_UsesNamedGroups()
    {
        var f = new CustomerLabelFormat
        {
            Name = "RX", Role = LabelRole.Customer, Mode = LabelMode.Regex,
            Pattern = @"^PN=(?<p>[^|]+)\|Q=(?<q>\d+)$",
            Fields = new List<CustomerLabelField>
            {
                new CustomerLabelField { Key = LabelKey.PartNo, Group = "p" },
                new CustomerLabelField { Key = LabelKey.Qty, Group = "q", Type = "INT" }
            }
        };

        Assert.True(Spec(f).TryParse("pn=abc-1|q=0012", out var label, out var error), error);
        Assert.Equal("ABC-1", label.Get(LabelKey.PartNo));
        Assert.Equal("12", label.Get(LabelKey.Qty));
    }

    [Fact]
    public void NonNumericQuantityOrBadDate_RejectsTheLabel()
    {
        Assert.False(Spec(Fcc4()).TryParse("L:P:D:12x", out _, out var error));
        Assert.Contains("không khớp", error);
    }

    [Fact]
    public void Validate_FlagsBrokenConfigurationBeforeItReachesProduction()
    {
        var bad = new CustomerLabelFormat
        {
            Name = "BAD", Role = "WAREHOUSE", Mode = LabelMode.Regex, Pattern = "([unclosed",
            Fields = new List<CustomerLabelField> { new CustomerLabelField { Key = LabelKey.PartNo, Group = "x" } }
        };
        var duplicate = HvnCustomer();
        duplicate.Name = "BAD";

        var errors = Spec(bad, duplicate).Validate();

        Assert.Contains(errors, e => e.Contains("Role"));
        Assert.Contains(errors, e => e.Contains("regex không hợp lệ"));
        Assert.Contains(errors, e => e.Contains("bị trùng"));
    }

    [Fact]
    public void Validate_RejectsCustomFieldKeysThatAreNotConsumedByTheScanEngine()
    {
        var format = Fcc4();
        format.Fields.Add(F("CustomerSerial", 4));
        format.FieldCount = 5;

        var errors = Spec(format).Validate();

        Assert.Contains(errors, e => e.Contains("CustomerSerial") && e.Contains("engine hỗ trợ"));
    }

    [Fact]
    public void ConfiguredParsedLabelScanRejectsGearQuantityOverrun()
    {
        var order = new DataTable();
        order.Columns.Add("MAHANGFCC", typeof(string));
        order.Columns.Add("GEAR", typeof(string));
        order.Columns.Add("SLTEMFCC", typeof(int));
        order.Rows.Add("P-100", "D", 10);

        var scanned = new DataTable();
        scanned.Columns.Add("MAHANGFCC", typeof(string));
        scanned.Columns.Add("LOTFCC", typeof(string));
        scanned.Columns.Add("SLTEMFCC", typeof(int));
        scanned.Columns.Add("GEAR", typeof(string));
        scanned.Rows.Add("P-100", "LOT-OLD", 5, "D");

        var format = Fcc4();
        format.GearSource = "FIELD";
        format.Fields.Add(F(LabelKey.Gear, 4));
        format.FieldCount = 5;
        Assert.Empty(Spec(format).Validate());
        Assert.True(Spec(format).TryParse("LOT:P-100:D:6:D", out var parsed, out var parseError), parseError);

        Assert.False(YmvnGearQuantityValidator.ValidateScan(parsed, order, scanned, out var error));
        Assert.Contains("vượt số lượng giao", error);
    }

    [Fact]
    public void CompletionUsesPersistedConfiguredGearInsteadOfLotCharacterThirteen()
    {
        var order = new DataTable();
        order.Columns.Add("MAHANGFCC", typeof(string));
        order.Columns.Add("GEAR", typeof(string));
        order.Columns.Add("SLTEMFCC", typeof(int));
        order.Rows.Add("P-100", "D", 10);

        var scanned = new DataTable();
        scanned.Columns.Add("MAHANGFCC", typeof(string));
        scanned.Columns.Add("LOTFCC", typeof(string));
        scanned.Columns.Add("SLTEMFCC", typeof(int));
        scanned.Columns.Add("GEAR", typeof(string));
        scanned.Rows.Add("P-100", "LOT-CHAR-IS-NOT-GEAR", 5, "D");

        Assert.True(YmvnGearQuantityValidator.ValidateCompletion(order, scanned, out var error), error);
    }

    [Fact]
    public void Validate_RequiresTheFieldsTheScanFlowsNeed()
    {
        var fcc = Fcc4();
        fcc.Fields.RemoveAll(x => x.Key == LabelKey.Qty);

        var errors = Spec(fcc).Validate();

        Assert.Contains(errors, e => e.Contains("cần trường Qty"));
    }

    [Fact]
    public void GearSource_LotCharacterIsExtractedAtConfiguredIndex()
    {
        var format = Fcc4();
        format.GearSource = "LOT_CHAR";
        format.GearPosition = 12;
        string lot = "2610290059917ABC00005730005";
        Assert.True(Spec(format).TryParse(lot + ":P:29/10/2026:5", out var label, out var error), error);
        Assert.Equal(LotCodeHelper.GetGearFromKey(lot), label.Get(LabelKey.Gear));
    }

    [Fact]
    public void GearSource_LotCharacterUsesConfiguredNonLegacyPosition()
    {
        var format = Fcc4();
        format.GearSource = "LOT_CHAR";
        format.GearPosition = 4;
        string lot = "LOT-D-123456";
        Assert.True(Spec(format).TryParse(lot + ":P:DATE:5", out var label, out var error), error);
        Assert.Equal("D", label.Get(LabelKey.Gear));
    }

    [Fact]
    public void GearSource_LotCharacterRejectsLabelWhenConfiguredPositionIsMissing()
    {
        var format = Fcc4();
        format.GearSource = "LOT_CHAR";
        format.GearPosition = 12;

        Assert.False(Spec(format).TryParse("SHORTLOT:P:D:5", out _, out var error));
        Assert.Contains("không có Gear tại vị trí 12", error);
    }

    [Fact]
    public void GearSource_FieldRequiresAndUsesExplicitGearField()
    {
        var format = Fcc4();
        format.GearSource = "FIELD";
        format.Fields.Add(F(LabelKey.Gear, 4));
        format.FieldCount = 5;
        Assert.Empty(Spec(format).Validate());
        Assert.True(Spec(format).TryParse("LOT123:ABC:D:5:7", out var label, out var error), error);
        Assert.Equal("7", label.Get(LabelKey.Gear));
    }

    [Fact]
    public void Validate_RejectsMissingRegexGroupAndOverlappingFixedFields()
    {
        var regex = new CustomerLabelFormat
        {
            Name = "RX-BAD", Role = LabelRole.Customer, Mode = LabelMode.Regex,
            Pattern = @"^PN=(?<part>.+)$",
            Fields = new List<CustomerLabelField>
            {
                new CustomerLabelField { Key = LabelKey.PartNo, Group = "missing" },
                new CustomerLabelField { Key = LabelKey.Qty, Group = "1", Type = "INT" }
            }
        };
        var fixedFormat = new CustomerLabelFormat
        {
            Name = "FIXED-BAD", Role = LabelRole.Fcc, Mode = LabelMode.Fixed,
            Fields = new List<CustomerLabelField>
            {
                new CustomerLabelField { Key = LabelKey.LotNo, Start = 0, Length = 8 },
                new CustomerLabelField { Key = LabelKey.PartNo, Start = 5, Length = 10 },
                new CustomerLabelField { Key = LabelKey.Qty, Start = 15, Length = 2, Type = "INT" }
            }
        };
        var errors = Spec(regex, fixedFormat).Validate();
        Assert.Contains(errors, x => x.Contains("Group 'missing'"));
        Assert.Contains(errors, x => x.Contains("chồng lấn"));
    }

    [Fact]
    public void Validate_FixedFieldOverlapChecksAllEarlierRanges()
    {
        var format = new CustomerLabelFormat
        {
            Name = "FIXED-NESTED", Role = LabelRole.Customer, Mode = LabelMode.Fixed,
            Fields = new List<CustomerLabelField>
            {
                new CustomerLabelField { Key = LabelKey.PartNo, Start = 0, Length = 30 },
                new CustomerLabelField { Key = LabelKey.Qty, Start = 5, Length = 2 },
                new CustomerLabelField { Key = "Extra", Start = 20, Length = 2 }
            }
        };

        var errors = Spec(format).Validate();

        Assert.Contains(errors, x => x.Contains("FIXED field Qty bị chồng lấn"));
        Assert.Contains(errors, x => x.Contains("FIXED field Extra bị chồng lấn"));
    }

    [Fact]
    public void PairingModes_RequireTheirKeyFields()
    {
        var po = YamahaCard();
        po.Fields.RemoveAll(x => x.Key == LabelKey.OrderNo);
        var lot = HvnCustomer();
        lot.Fields.RemoveAll(x => x.Key == LabelKey.LotNo);
        var errors = Spec(po, lot).Validate();
        Assert.Contains(errors, x => x.Contains("Pairing=PO_PART cần trường OrderNo"));
        Assert.DoesNotContain(errors, x => x.Contains("Pairing=LOT cần trường LotNo"));
    }

    [Fact]
    public void Validate_RequiresCounterAndTemCodeTogetherAndDateFormat()
    {
        var format = Fcc6();
        format.Fields.RemoveAll(x => x.Key == LabelKey.TemCode);
        format.Fields.Add(new CustomerLabelField { Key = LabelKey.Date, Index = 2, Type = "DATE" });
        var errors = Spec(format).Validate();
        Assert.Contains(errors, x => x.Contains("Counter và TemCode"));
        Assert.Contains(errors, x => x.Contains("DATE cần Format"));
    }

    [Fact]
    public void Validate_RejectsInvalidDateFormatTokens()
    {
        var format = Fcc4();
        // Key phải là key chuẩn: dùng trường Date đã có của Fcc4 (Validate bỏ qua kiểm Format khi Key lạ).
        var date = format.Fields.First(x => x.Key == LabelKey.Date);
        date.Type = "DATE";
        date.Format = "not-a-date-format";
        Assert.Contains(Spec(format).Validate(), x => x.Contains("Format DATE không hợp lệ"));
    }

    [Fact]
    public void RegexMatching_IsCaseInsensitive()
    {
        var f = new CustomerLabelFormat
        {
            Name = "RX-CASE", Role = LabelRole.Customer, Mode = LabelMode.Regex,
            Pattern = @"^pn=(?<p>[^|]+)[|]q=(?<q>[0-9]+)$",
            Fields = new List<CustomerLabelField>
            {
                new CustomerLabelField { Key = LabelKey.PartNo, Group = "p" },
                new CustomerLabelField { Key = LabelKey.Qty, Group = "q", Type = "INT" }
            }
        };
        Assert.True(Spec(f).TryParse("pn=abc|q=5", out var label, out var error), error);
        Assert.Equal("ABC", label.Get(LabelKey.PartNo));
    }

    [Fact]
    public void HumanReadableGsEscape_IsExpandedBeforeParsing()
    {
        var format = new CustomerLabelFormat
        {
            Name = "GS-LABEL", Role = LabelRole.Customer, Pairing = LabelPairing.Lot,
            Mode = LabelMode.Delimited, Delimiter = ((char)29).ToString(), FieldCount = 3,
            Fields = new List<CustomerLabelField>
            {
                F(LabelKey.LotNo, 0), F(LabelKey.PartNo, 1), F(LabelKey.Qty, 2, type: "INT")
            }
        };
        Assert.True(Spec(format).TryParse("LOT1<GS>PART1<GS>5", out var label, out var error), error);
        Assert.Equal("PART1", label.Get(LabelKey.PartNo));
        Assert.Equal("5", label.Get(LabelKey.Qty));
    }

    [Fact]
    public void Samples_AreValidatedAgainstExpectedParsedValues()
    {
        var spec = Spec(HvnCustomer());
        spec.Samples.Add(new CustomerLabelSample
        {
            Raw = "LOT-1:PART-9:X:5",
            ExpectedFormat = "HVN",
            ExpectedRole = LabelRole.Customer,
            ExpectedValues = new Dictionary<string, string> { { LabelKey.PartNo, "PART-9" }, { LabelKey.Qty, "5" } }
        });
        Assert.Empty(spec.Validate());

        spec.Samples[0].ExpectedValues[LabelKey.Qty] = "99";
        Assert.Contains(spec.Validate(), x => x.Contains("Qty mong '99'"));
    }

    [Fact]
    public void ValidDefaultSet_HasNoErrors()
    {
        Assert.Empty(Spec(Fcc6(), Fcc4(), HvnCustomer(), YamahaCard()).Validate());
    }

    [Fact]
    public void EffectiveDates_SelectTheFormatValidOnTheGivenDay()
    {
        var oldFmt = HvnCustomer(); oldFmt.Name = "HVN-OLD"; oldFmt.EffectiveTo = new System.DateTime(2026, 12, 31);
        var newFmt = HvnCustomer(); newFmt.Name = "HVN-NEW"; newFmt.EffectiveFrom = new System.DateTime(2027, 1, 1);
        var spec = Spec(newFmt, oldFmt);   // Format mới đứng đầu danh sách

        Assert.True(spec.TryParse("LOT-1:PART-9:X:5", new System.DateTime(2026, 12, 31), out var before, out var e1), e1);
        Assert.Equal("HVN-OLD", before.FormatName);

        Assert.True(spec.TryParse("LOT-1:PART-9:X:5", new System.DateTime(2027, 1, 1), out var after, out var e2), e2);
        Assert.Equal("HVN-NEW", after.FormatName);

        Assert.False(Spec(oldFmt).TryParse("LOT-1:PART-9:X:5", new System.DateTime(2027, 1, 1), out _, out var e3));
        Assert.Contains("hiệu lực", e3);
    }

    [Fact]
    public void EffectiveDates_RejectInvertedRange_AndSampleAsOfKeepsOldSamples()
    {
        var f = HvnCustomer();
        f.EffectiveFrom = new System.DateTime(2027, 2, 1);
        f.EffectiveTo = new System.DateTime(2027, 1, 1);
        Assert.Contains(Spec(f).Validate(), x => x.Contains("EffectiveFrom"));

        var oldFmt = HvnCustomer(); oldFmt.EffectiveTo = new System.DateTime(2020, 1, 1);
        var spec = Spec(oldFmt);
        spec.Samples.Add(new CustomerLabelSample { Raw = "LOT-1:PART-9:X:5", ExpectedFormat = "HVN", AsOf = new System.DateTime(2019, 6, 1) });
        Assert.Empty(spec.Validate());
    }

    [Fact]
    public void EffectivePairing_ExplicitValueWins_AndAutoFollowsOrderNo()
    {
        var withOrder = new ParsedLabel("X", LabelRole.Customer,
            new Dictionary<string, string> { { LabelKey.OrderNo, "12345" }, { LabelKey.LotNo, "L1" } }, LabelPairing.Auto);
        Assert.Equal(LabelPairing.PoPart, withOrder.Pairing);
        Assert.Equal(LabelPairing.PoPart, withOrder.EffectivePairing);

        var noOrder = new ParsedLabel("X", LabelRole.Customer,
            new Dictionary<string, string> { { LabelKey.LotNo, "L1" } }, LabelPairing.Auto);
        Assert.Equal(LabelPairing.Lot, noOrder.Pairing);
        Assert.Equal(LabelPairing.Lot, noOrder.EffectivePairing);

        // Khai báo tường minh thắng việc có OrderNo hay không.
        var explicitLot = new ParsedLabel("X", LabelRole.Customer,
            new Dictionary<string, string> { { LabelKey.OrderNo, "12345" }, { LabelKey.LotNo, "L1" } }, " lot ");
        Assert.Equal(LabelPairing.Lot, explicitLot.EffectivePairing);

        // Giá trị lạ không bị coi là LOT.
        var unknown = new ParsedLabel("X", LabelRole.Customer, new Dictionary<string, string>(), "FOO");
        Assert.Equal("FOO", unknown.EffectivePairing);
    }

    private static CustomerLabelFormat HvnWithTemplate(string name = "HVN-PRINT", string template = "{LotNo}:{PartNo}:X:{Qty:0000}")
    {
        var f = HvnCustomer();
        f.Name = name;
        f.Template = template;
        return f;
    }

    private static Dictionary<string, string> V(params string[] kv)
    {
        var d = new Dictionary<string, string>(System.StringComparer.OrdinalIgnoreCase);
        for (int i = 0; i + 1 < kv.Length; i += 2) d[kv[i]] = kv[i + 1];
        return d;
    }

    [Fact]
    public void Template_PrintScanCompare_RoundTripsPaddedQty()
    {
        var spec = Spec(HvnWithTemplate());
        Assert.True(spec.VerifyRoundTrip("HVN-PRINT", V("LotNo", "LOT-1", "PartNo", "PART-9", "Qty", "5"),
            System.DateTime.Today, out var raw, out var error), error);
        Assert.Equal("LOT-1:PART-9:X:0005", raw);
    }

    [Fact]
    public void Template_DateRoundTrip_UsesFieldFormatAndCanonicalDate()
    {
        var f = HvnWithTemplate(template: "{LotNo}:{PartNo}:{Date}:{Qty:0000}");
        f.Fields.Add(new CustomerLabelField { Key = LabelKey.Date, Index = 2, Type = "DATE", Format = "ddMMyyyy" });
        var spec = Spec(f);
        Assert.True(spec.VerifyRoundTrip("HVN-PRINT",
            V("LotNo", "LOT-1", "PartNo", "PART-9", "Date", "2026-10-29", "Qty", "12"),
            System.DateTime.Today, out var raw, out var error), error);
        Assert.Equal("LOT-1:PART-9:29102026:0012", raw);
    }

    [Fact]
    public void Template_Validate_RejectsUnknownTokenMissingRequiredAndBadFormat()
    {
        Assert.Contains(Spec(HvnWithTemplate(template: "{LotNo}:{PartNo}:{Nope}:{Qty}")).Validate(), e => e.Contains("{Nope}"));
        Assert.Contains(Spec(HvnWithTemplate(template: "{LotNo}:{PartNo}:X")).Validate(), e => e.Contains("{Qty}"));
        Assert.Contains(Spec(HvnWithTemplate(template: "{LotNo:00}:{PartNo}:X:{Qty}")).Validate(), e => e.Contains("STRING"));
        Assert.Contains(Spec(HvnWithTemplate(template: "{LotNo}:{PartNo}:X:{Qty:abc}")).Validate(), e => e.Contains("{Qty:abc}"));
        Assert.Contains(Spec(HvnWithTemplate(template: "{LotNo}:{PartNo}:{X:{Qty}")).Validate(), e => e.Contains("'{' hoặc '}'"));
    }

    [Fact]
    public void Template_RoundTrip_DetectsEarlierFormatStealingTheLabel()
    {
        var shadow = HvnCustomer(); shadow.Name = "HVN-SHADOW";   // đứng trước, cùng cấu trúc
        var spec = Spec(shadow, HvnWithTemplate());
        Assert.False(spec.VerifyRoundTrip("HVN-PRINT", V("LotNo", "LOT-1", "PartNo", "PART-9", "Qty", "5"),
            System.DateTime.Today, out _, out var error));
        Assert.Contains("HVN-SHADOW", error);
    }

    [Fact]
    public void Template_RoundTrip_ReportsValuesThatCannotBeRecovered()
    {
        var spec = Spec(HvnWithTemplate());
        // PartNo có khoảng trắng: RemoveSpaces khi quét làm giá trị không khôi phục được.
        Assert.False(spec.VerifyRoundTrip("HVN-PRINT", V("LotNo", "LOT-1", "PartNo", "PART 9", "Qty", "5"),
            System.DateTime.Today, out _, out var error));
        Assert.Contains("PartNo", error);
    }

    [Fact]
    public void PrintSamples_AreCheckedOnValidate()
    {
        var spec = Spec(HvnWithTemplate());
        spec.PrintSamples.Add(new CustomerLabelPrintSample { Format = "HVN-PRINT", Values = V("LotNo", "LOT-1", "PartNo", "PART-9", "Qty", "5") });
        Assert.Empty(spec.Validate());

        spec.PrintSamples.Add(new CustomerLabelPrintSample { Format = "HVN-PRINT", Values = V("LotNo", "LOT-1", "PartNo", "PART 9", "Qty", "5") });
        Assert.Contains(spec.Validate(), e => e.Contains("PrintSamples[1]"));
    }
}
