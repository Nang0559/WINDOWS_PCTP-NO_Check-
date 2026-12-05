using System;
using System.Collections.Generic;
using PCTP.Common;
using Xunit;

namespace PCTP.QC.Tests
{
    /// <summary>
    /// Giai đoạn D: các hàm không có tham số layout phải nhận ra LOT V2 (có PLANT) qua catalog layout thay vì cắt 20 ký tự,
    /// và giữ đúng kết quả V1 khi chưa có catalog / chuỗi không khớp. Dùng Push() (AsyncLocal) nên không ảnh hưởng test khác.
    /// </summary>
    [CollectionDefinition("LotAmbientGlobal", DisableParallelization = true)]
    public sealed class LotAmbientGlobalCollection { }

    [Collection("LotAmbientGlobal")]
    public sealed class LotNoLayoutAmbientTests
    {
        private const string V1Lot = "26080700748100851600";
        private const string V2Lot = "27030700748100851600A7";
        private const string Label = "00010050";

        private static LotNoLayoutSegment Seg(int no, string code, int len, string source)
        {
            return new LotNoLayoutSegment { SequenceNo = no, SegmentCode = code, Length = len, ValueSource = source, IsRequired = true };
        }

        private static LotNoLayout Layout(long id, int version, DateTime from, string status, DateTime? retiredAt, bool plant)
        {
            var segments = new List<LotNoLayoutSegment>
            {
                Seg(1, "DATE", 6, "PRODUCTION_DATE"), Seg(2, "ITEM", 5, "ITEM_ID5"),
                Seg(3, "SHIFT", 1, "SHIFT_CODE_CHAR"), Seg(4, "GEAR", 1, "SHIFT_CODE_CHAR"),
                Seg(5, "LINE", 3, "PRODUCTION_LINE_CODE"), Seg(6, "MACHINE", 4, "MACHINE_CODE4")
            };
            if (plant) segments.Add(Seg(7, "PLANT", 2, "SITE_PLANT_CODE"));
            return new LotNoLayout
            {
                LayoutId = id, SiteCode = "SWARM", LotType = "FG", VersionNo = version, LayoutMode = "GENERATED",
                EffectiveFrom = from, MaxLotLength = 60, Status = status, RetiredAtUtc = retiredAt, Segments = segments
            };
        }

        private static LotNoLayoutCatalog V1AndV2()
        {
            return new LotNoLayoutCatalog(new[]
            {
                Layout(1, 1, new DateTime(1900, 1, 1), "PUBLISHED", null, false),
                Layout(2, 2, new DateTime(2027, 1, 1), "PUBLISHED", null, true)
            });
        }

        [Fact]
        public void WithoutCatalogLegacyFunctionsKeepV1Behaviour()
        {
            using (LotNoLayoutAmbient.Push(null))
            {
                Assert.Equal(V1Lot, LotCodeHelper.GetFullKey(V1Lot + Label));
                Assert.Equal(V1Lot, LotCodeHelper.GetSearchKey(V1Lot + Label));
                Assert.Equal(V1Lot, LotCodeHelper.StripCounterAndQty(V1Lot + Label));
                Assert.Equal(V2Lot.Substring(0, 20), LotCodeHelper.GetFullKey(V2Lot));
            }
        }

        [Fact]
        public void V1LotsReadIdenticallyWhenCatalogIsInstalled()
        {
            using (LotNoLayoutAmbient.Push(V1AndV2()))
            {
                Assert.Equal(V1Lot, LotCodeHelper.GetFullKey(V1Lot));
                Assert.Equal(V1Lot, LotCodeHelper.GetFullKey(V1Lot + Label));
                Assert.Equal(V1Lot, LotCodeHelper.GetSearchKey(V1Lot + Label));
                Assert.Equal(V1Lot, LotCodeHelper.StripCounterAndQty(V1Lot + Label));
            }
        }

        [Fact]
        public void V2LotKeepsPlantInEveryKey()
        {
            using (LotNoLayoutAmbient.Push(V1AndV2()))
            {
                Assert.Equal(V2Lot, LotCodeHelper.GetFullKey(V2Lot));
                Assert.Equal(V2Lot, LotCodeHelper.GetFullKey(V2Lot + Label));
                Assert.Equal(V2Lot, LotCodeHelper.GetSearchKey(V2Lot + Label));
                Assert.Equal(V2Lot, LotCodeHelper.StripCounterAndQty(V2Lot + Label));
            }
        }

        [Fact]
        public void UnrecognisedLengthFallsBackToV1AndNeverGuessesLayout()
        {
            using (LotNoLayoutAmbient.Push(V1AndV2()))
                Assert.Equal(V1Lot, LotCodeHelper.GetFullKey(V1Lot + "X"));
        }

        [Fact]
        public void ScopeRestoresPreviousCatalog()
        {
            using (LotNoLayoutAmbient.Push(V1AndV2()))
            {
                using (LotNoLayoutAmbient.Push(null))
                    Assert.Equal(V2Lot.Substring(0, 20), LotCodeHelper.GetFullKey(V2Lot));
                Assert.Equal(V2Lot, LotCodeHelper.GetFullKey(V2Lot));
            }
        }

        [Fact]
        public void RetiredBeforeEffectiveLayoutIsNeverUsedByDateLookup()
        {
            // Khớp ufn_FVN_LotNoLayout_Resolve: chỉ PUBLISHED; layout RETIRED trước EffectiveFrom chưa từng có hiệu lực.
            var never = Layout(3, 3, new DateTime(2028, 1, 1), "RETIRED", new DateTime(2027, 6, 1), true);
            var catalog = new LotNoLayoutCatalog(new[]
            {
                Layout(1, 1, new DateTime(1900, 1, 1), "PUBLISHED", null, false),
                Layout(2, 2, new DateTime(2027, 1, 1), "PUBLISHED", null, true),
                never
            });
            Assert.Equal(2, catalog.Count);
            Assert.Equal(2L, catalog.LayoutForDate(new DateTime(2028, 2, 1)).LayoutId);
        }

        [Fact]
        public void RetiredAfterItWasEffectiveStillReadsOldLots()
        {
            var retired = Layout(4, 2, new DateTime(2027, 1, 1), "RETIRED", new DateTime(2027, 9, 1), true);
            var catalog = new LotNoLayoutCatalog(new[]
            {
                Layout(1, 1, new DateTime(1900, 1, 1), "PUBLISHED", null, false), retired
            });
            Assert.Equal(2, catalog.Count);
            using (LotNoLayoutAmbient.Push(catalog))
                Assert.Equal(V2Lot, LotCodeHelper.GetFullKey(V2Lot));
        }

        [Fact]
        public void DraftLayoutsAreIgnored()
        {
            var catalog = new LotNoLayoutCatalog(new[]
            {
                Layout(1, 1, new DateTime(1900, 1, 1), "PUBLISHED", null, false),
                Layout(9, 9, new DateTime(2027, 1, 1), "DRAFT", null, true)
            });
            Assert.Equal(1, catalog.Count);
        }

        [Fact]
        public void StrictMatchSqlUsesLayoutLengthAsNumericLiteral()
        {
            string sql = LotCodeHelper.BuildLotMatchSql("c.LotNo", "@lot", 22);
            Assert.Contains("SUBSTRING(c.LotNo,1,22) = SUBSTRING(@lot,1,22)", sql);
            Assert.Contains("SUBSTRING(c.LotNo,1,13) = SUBSTRING(@lot,1,13)", sql);
            Assert.Throws<ArgumentOutOfRangeException>(() => LotCodeHelper.BuildLotMatchSql("c", "@l", 5));
        }

        [Fact]
        public void LazySourceLoadsOncePerSiteAndFallsBackOnFailure()
        {
            int loads = 0;
            var source = new CountingSource(() => { loads++; return new List<LotNoLayout> { Layout(1, 1, new DateTime(1900, 1, 1), "PUBLISHED", null, false), Layout(2, 2, new DateTime(2027, 1, 1), "PUBLISHED", null, true) }; });
            try
            {
                LotNoLayoutAmbient.Configure(source, () => "SWARM");
                Assert.Equal(V2Lot, LotCodeHelper.GetFullKey(V2Lot));
                Assert.Equal(V2Lot, LotCodeHelper.GetSearchKey(V2Lot + Label));
                Assert.Equal(4, loads); // 4 LotType x 1 lần nạp cho Site, không nạp lại ở lần gọi thứ hai

                LotNoLayoutAmbient.Configure(new CountingSource(() => { throw new InvalidOperationException("no migration 163"); }), () => "VN2W");
                Assert.Equal(V2Lot.Substring(0, 20), LotCodeHelper.GetFullKey(V2Lot));
            }
            finally { LotNoLayoutAmbient.Clear(); }
        }

        [Fact]
        public void ExternalLotWithDashNumberIsNotSplitIntoQuantityOrTruncated()
        {
            const string raw19 = "261126A0023A01IP1-1";
            const string raw20 = "261126A0023A01IP1-10";
            try
            {
                LotNoLayoutAmbient.ConfigureExternalLookup(new FakeExternal(raw19, raw20));
                var parts = LotCodeHelper.ParseCompositeLotTolerant(raw19, null);
                Assert.Single(parts);
                Assert.Equal(raw19, parts[0].LotNo);
                Assert.False(parts[0].HasQuantity);
                Assert.True(parts[0].IsValid);
                Assert.Equal(raw19, LotCodeHelper.GetSearchKey(raw19));
                Assert.Equal(raw19, LotCodeHelper.GetFullKey(raw19));
                Assert.Equal(raw20, LotCodeHelper.StripCounterAndQty(raw20));

                // LOT chưa biết là EXTERNAL vẫn tách LOT-SL như cũ (FG ghép lot).
                var composite = LotCodeHelper.ParseCompositeLotTolerant(V1Lot + "-100", null);
                Assert.Equal(V1Lot, composite[0].LotNo);
                Assert.Equal(100m, composite[0].Quantity);
            }
            finally { LotNoLayoutAmbient.Clear(); }
        }

        [Fact]
        public void V1ShapedLotsNeverTriggerExternalLookup()
        {
            var lookup = new FakeExternal();
            try
            {
                LotNoLayoutAmbient.ConfigureExternalLookup(lookup);
                LotCodeHelper.GetSearchKey(V1Lot);
                LotCodeHelper.GetSearchKey(V1Lot + Label);
                Assert.Equal(0, lookup.Calls);
                LotCodeHelper.GetSearchKey("261126A0023A01IP1-1");
                LotCodeHelper.GetSearchKey("261126A0023A01IP1-1");
                Assert.Equal(1, lookup.Calls); // kết quả được nhớ
            }
            finally { LotNoLayoutAmbient.Clear(); }
        }

        private sealed class FakeExternal : IExternalLotLookup
        {
            private readonly HashSet<string> _lots;
            public int Calls;
            public FakeExternal(params string[] lots) { _lots = new HashSet<string>(lots); }
            public bool IsExternalLot(string siteCode, string lotNo) { Calls++; return _lots.Contains(lotNo); }
        }

        private sealed class CountingSource : ILotLayoutSource
        {
            private readonly Func<IList<LotNoLayout>> _load;
            public CountingSource(Func<IList<LotNoLayout>> load) { _load = load; }
            public IList<LotNoLayout> Load(string siteCode, string lotType) { return _load(); }
        }
    }
}
