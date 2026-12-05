using System;
using System.Collections.Generic;
using System.IO;
using System.Text.RegularExpressions;
using PCTP.Common;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class LotLayoutHardeningMigrationTests
    {
        private static string Read(string name)
        {
            string path = Path.Combine(AppContext.BaseDirectory, name);
            Assert.True(File.Exists(path), "Fixture is missing: " + name);
            return File.ReadAllText(path);
        }

        private static string M169() { return Read("169_MES_LotLayoutHardeningRetireGateSeedDb57.sql"); }

        [Fact]
        public void Migration_169_requires_165_and_168_and_records_itself_last()
        {
            string sql = M169();
            Assert.Contains("MigrationVersion='165'", sql);
            Assert.Contains("MigrationVersion='168'", sql);
            Assert.DoesNotContain("CREATE OR ALTER", sql, StringComparison.OrdinalIgnoreCase);
            int post = sql.IndexOf("Post-check failed", StringComparison.Ordinal);
            int ledger = sql.IndexOf("INSERT MES.FVN_SchemaMigration", StringComparison.Ordinal);
            Assert.True(post > 0 && ledger > post, "The ledger row must be written after the post-checks.");
            Assert.Equal(sql.LastIndexOf("INSERT MES.FVN_SchemaMigration", StringComparison.Ordinal), ledger);
        }

        [Fact]
        public void Retire_refuses_the_currently_effective_layout()
        {
            string sql = M169();
            Assert.Contains("THROW 55760", sql);
            Assert.Contains("@LayoutId=(SELECT TOP (1) r.LayoutId FROM MES.ufn_FVN_LotNoLayout_Resolve(@SiteCode,@LotType,CONVERT(date,GETDATE())) r)", sql);
            Assert.DoesNotContain("THROW 55701", sql);
        }

        [Fact]
        public void SaveDraft_caps_generated_layouts_at_60_before_the_sum_check()
        {
            string sql = M169();
            int cap = sql.IndexOf("IF @MaxLotLength>60", StringComparison.Ordinal);
            int sum = sql.IndexOf("IF (SELECT SUM(CONVERT(int,SegmentLength)) FROM @Segments)>@MaxLotLength", StringComparison.Ordinal);
            Assert.True(cap > 0 && sum > cap);
            Assert.Contains("THROW 55761", sql);
        }

        [Fact]
        public void Publish_of_version_2_or_later_needs_the_site_readiness_record()
        {
            string sql = M169();
            Assert.Contains("IF @VersionNo>1 AND NOT EXISTS", sql);
            Assert.Contains("THROW 55762", sql);
            Assert.Contains("ORDER BY q.ReadinessId DESC", sql);
            Assert.Contains("r.Db57LocalConfigReady=1 AND r.LegacyConsumersMigrated=1", sql);
            int gate = sql.IndexOf("IF @VersionNo>1 AND NOT EXISTS", StringComparison.Ordinal);
            int update = sql.IndexOf("SET LayoutStatus='PUBLISHED'", gate, StringComparison.Ordinal);
            Assert.True(update > gate, "The readiness gate must run before the PUBLISHED update.");
            Assert.Contains("EXEC MES.usp_FVN_LotNoLayout_AssertPublishable @LayoutId=@LayoutId;", sql);
        }

        [Fact]
        public void Layout_assignment_uses_the_lot_date_instead_of_today_when_manufactured_date_is_null()
        {
            string sql = M169();
            Assert.Contains("TRY_CONVERT(date,'20'+LEFT(i.LotNo,6),112)", sql);
            Assert.Contains("i.LotType IN('WIP','FG')", sql);
            Assert.DoesNotContain("ISNULL(i.ManufacturedDate,CONVERT(date,GETDATE()))", sql);
        }

        [Fact]
        public void Seed_site_promotes_after_the_segments_exist_and_asserts_generated_layouts()
        {
            string sql = M169();
            Assert.Contains("'DRAFT',CONVERT(date,'19000101')", sql);
            int seg = sql.IndexOf("INSERT MES.FVN_LotNoLayoutSegment", sql.IndexOf("usp_FVN_LotNoLayout_SeedSiteV1", StringComparison.Ordinal), StringComparison.Ordinal);
            int promote = sql.IndexOf("SET LayoutStatus='PUBLISHED',PublishedBy=@Actor", seg, StringComparison.Ordinal);
            Assert.True(seg > 0 && promote > seg);
            Assert.Contains("EXEC MES.usp_FVN_LotNoLayout_AssertPublishable @LayoutId=@Id;", sql);
        }

        [Fact]
        public void Rollback_restores_the_replaced_objects_and_removes_the_ledger_row()
        {
            string rb = Read("169_ROLLBACK.sql");
            Assert.Contains("MigrationVersion='169'", rb);
            Assert.Contains("DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='169'", rb);
            Assert.Contains("THROW 55701", rb);                     // original 165 Retire text
            Assert.DoesNotContain("THROW 55760", rb);
            Assert.DoesNotContain("THROW 55762", rb);              // original 168 Publish has no readiness gate
            Assert.DoesNotContain("TRY_CONVERT(date,'20'", rb);    // original 163 trigger
            Assert.Contains("ISNULL(i.ManufacturedDate,CONVERT(date,GETDATE()))", rb);
            foreach (string drop in new[] { "usp_FVN_LotNoLayout_ExportForDb57", "ufn_FVN_LotNoLayout_Checksum",
                                            "usp_FVN_LotNoLayout_SeedSiteV1", "usp_FVN_LotLayoutReadiness_Set", "ufn_FVN_LotNo_IsWellFormed" })
                Assert.Matches(@"DROP (PROCEDURE|FUNCTION) MES\." + drop + ";", rb);
        }

        [Fact]
        public void Db57_script_is_self_contained_and_checks_the_checksum()
        {
            string sql = Read("DB57_LotNoLayoutLocalConfig.sql");
            Assert.DoesNotContain("FVN_PCTP.", sql);
            Assert.DoesNotContain("MES.", sql.Replace("MES.usp_FVN_LotNoLayout_ExportForDb57", "").Replace("MES.ufn_FVN_LotNoLayout_Checksum", ""));
            Assert.DoesNotContain("MES].", sql);
            Assert.DoesNotContain("OPENQUERY", sql, StringComparison.OrdinalIgnoreCase);
            Assert.DoesNotContain("sp_addlinkedserver", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("THROW 55783", sql);   // changed definition under same LayoutId
            Assert.Contains("THROW 55784", sql);   // checksum mismatch
            Assert.Contains("THROW 55785", sql);   // unknown layout is refused, not guessed

            // Same canonical checksum text on MES and DB57.
            string mes = M169();
            foreach (string piece in new[] { "N'#'+CONVERT(nvarchar(12),s.SequenceNo)+N':'+s.SegmentCode", "ISNULL(s.SourceParameter,N'')+N':'+ISNULL(s.FormatCode,N'')", "HASHBYTES('SHA2_256',@c)" })
            {
                Assert.Contains(piece, mes);
                Assert.Contains(piece, sql);
            }
        }

        // ---- offset guard patterns (the .ps1 is the single source) ----

        private static List<string> Patterns()
        {
            var list = new List<string>();
            foreach (Match m in Regex.Matches(Read("lot-layout-offset-patterns.ps1"), @"^\s*'(.*)',?\s*$", RegexOptions.Multiline))
                list.Add(m.Groups[1].Value);
            Assert.True(list.Count >= 8);
            return list;
        }

        private static bool Flagged(string line)
        {
            foreach (string p in Patterns()) if (Regex.IsMatch(line, p)) return true;
            return false;
        }

        [Theory]
        [InlineData("var g = lot[12];")]
        [InlineData("var k = lot.Substring(0, 13);")]
        [InlineData("var k = lot.Substring(0,20);")]
        [InlineData("if (value.Length == 28) return value;")]
        [InlineData("SELECT substring(LOT,0,14)")]
        [InlineData("SELECT LEFT(LOT,20)")]
        [InlineData("SELECT LEFT(ISNULL(a,b),13)")]
        [InlineData("WHERE LEN(LotNo)>=20")]
        public void Guard_flags_new_fixed_width_forms(string line)
        {
            Assert.True(Flagged(line), line);
        }

        [Theory]
        [InlineData("string head = lot.Substring(0, layout.TotalLength);")]
        [InlineData("if (lot.Length == layout.TotalLength + 8) { }")]
        [InlineData("SELECT LEFT(i.LotNo,6)")]
        [InlineData("SELECT SUBSTRING(@LotNo,s.StartPosition,s.SegmentLength)")]
        public void Guard_does_not_flag_layout_driven_forms(string line)
        {
            Assert.False(Flagged(line), line);
        }

        // ---- layout-aware search key ----

        private static LotNoLayout V1(long id)
        {
            return new LotNoLayout
            {
                LayoutId = id, SiteCode = "SWARM", LotType = "WIP", VersionNo = 1, LayoutMode = "GENERATED",
                EffectiveFrom = new DateTime(1900, 1, 1), MaxLotLength = 60,
                Segments = new List<LotNoLayoutSegment>
                {
                    new LotNoLayoutSegment { SequenceNo=1, SegmentCode="DATE", Length=6, ValueSource="PRODUCTION_DATE", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=2, SegmentCode="ITEM", Length=5, ValueSource="ITEM_ID5", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=3, SegmentCode="SHIFT", Length=1, ValueSource="SHIFT_CODE_CHAR", SourceParameter="CHAR_INDEX=1", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=4, SegmentCode="GEAR", Length=1, ValueSource="SHIFT_CODE_CHAR", SourceParameter="CHAR_INDEX=2", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=5, SegmentCode="LINE", Length=3, ValueSource="PRODUCTION_LINE_CODE", IsRequired=true },
                    new LotNoLayoutSegment { SequenceNo=6, SegmentCode="MACHINE", Length=4, ValueSource="MACHINE_CODE4", IsRequired=true }
                }
            };
        }

        [Fact]
        public void Search_key_by_layout_keeps_plant_and_strips_only_the_label_suffix()
        {
            const string v1Lot = "26080700748100851600";
            LotNoLayout v1 = V1(101);
            Assert.Equal(v1Lot, LotCodeHelper.GetSearchKey(v1Lot, v1));
            Assert.Equal(v1Lot, LotCodeHelper.GetSearchKey(v1Lot + "00010100", v1));

            LotNoLayout v2 = V1(102);
            v2.VersionNo = 2;
            v2.Segments.Add(new LotNoLayoutSegment { SequenceNo = 7, SegmentCode = "PLANT", Length = 2, ValueSource = "SITE_PLANT_CODE", IsRequired = true });
            const string v2Lot = v1Lot + "VN";
            Assert.Equal(v2Lot, LotCodeHelper.GetSearchKey(v2Lot, v2));
            Assert.Equal(v2Lot, LotCodeHelper.GetSearchKey(v2Lot + "00010100", v2));
            // The legacy layout-less key cuts to 20 characters and loses PLANT: the reason callers must pass the layout.
            Assert.Equal(v1Lot, LotCodeHelper.GetSearchKey(v2Lot + "00010100"));
        }

        [Fact]
        public void Search_key_by_layout_rejects_values_that_do_not_fit_the_layout()
        {
            Assert.Equal(string.Empty, LotCodeHelper.GetSearchKey("2608070074810085160", V1(101)));
            Assert.Equal(string.Empty, LotCodeHelper.GetSearchKey("", V1(101)));
            Assert.Throws<ArgumentNullException>(() => LotCodeHelper.GetSearchKey("26080700748100851600", (LotNoLayout)null));
        }
    }
}
