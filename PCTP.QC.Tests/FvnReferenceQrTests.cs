using PCTP.Shared.Labels;
using Xunit;

namespace PCTP.QC.Tests
{
    public class FvnReferenceQrTests
    {
        private const string Id = "3f2504e0-4f89-11d3-9a0c-0305e82c3301";

        private sealed class Allocator : ILabelIdAllocator
        {
            public string Allocate(string a, string b, string c, string d, string e) { return Id; }
        }

        private static FvnIssuedLabel Issue(string part, params FvnLabelContent[] lines)
        {
            return FvnLabelIssuer.Issue(new Allocator(), "VN01", "COMPONENT", "CARTON", part, lines, "k", "u",
                preferCompactComponent: true);
        }

        [Fact]
        public void SingleLot_StaysCompact_AndReprintKeepsPayload()
        {
            var label = Issue("A-1", new FvnLabelContent("L1", 5, "PCS"));
            Assert.StartsWith(FvnLabelCodec.CompactComponentPrefix, label.QrText);
            var table = FvnLabelPrintTable.BuildFromQr(new[] { label.QrText });
            Assert.Equal(label.QrText, table.Rows[0][FvnLabelPrintTable.ColQrPayload]);
        }

        [Theory]
        [InlineData("A 1", "L1")]
        [InlineData("A-1", "L/1")]
        public void UnsupportedCharacters_UseReference(string part, string lot)
        {
            Assert.Equal("FVN3R|" + Id, Issue(part, new FvnLabelContent(lot, 5, "PCS")).QrText);
        }

        [Fact]
        public void MultiLot_UsesReference()
        {
            var label = Issue("A-1", new FvnLabelContent("L1", 5, "PCS"), new FvnLabelContent("L2", 6, "PCS"));
            Assert.Equal("FVN3R|" + Id, label.QrText);
            FvnLabelSnapshot s; string error;
            Assert.False(FvnLabelCodec.TryDecode(label.QrText, out s, out error));
            Assert.True(FvnLabelCodec.IsReference(label.QrText));
        }

        [Theory]
        [InlineData(49, "FVN3C|", 120)]
        [InlineData(50, "FVN3R|", 42)]
        public void LengthBoundary(int lotLength, string prefix, int length)
        {
            var qr = Issue("12345-ABC-0000", new FvnLabelContent(new string('A', lotLength), 100, "PCS")).QrText;
            Assert.StartsWith(prefix, qr);
            Assert.Equal(length, qr.Length);
        }
    }
}
