using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Hợp đồng nguồn của migration 350/351: các dòng cần vá phải còn đúng MỘT lần trong định nghĩa gốc.</summary>
public sealed class HuQrAllocatorContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));
    private static int Count(string text, string needle) => (text.Length - text.Replace(needle, string.Empty).Length) / needle.Length;

    [Fact]
    public void Patch_anchors_exist_exactly_once_in_source_definitions()
    {
        string co = Read("347_MES_HandlingUnitCreateOutputStubRepair.sql");
        string body = co.Substring(co.IndexOf("ALTER PROCEDURE MES.usp_FVN_HandlingUnitOperation_CreateOutput", StringComparison.Ordinal));
        Assert.Equal(1, Count(body, "SET @QrPayload=N'FVN-HU:'+CONVERT(nvarchar(36),@Uid);"));
        Assert.Equal(1, Count(body, "CreatedBy,SealedBy,SealedAtUtc)"));
        Assert.Equal(1, Count(body, "VALUES(@Uid,@Site,@ContainerCode,@QrPayload,'BOX','SEALED',@ActorCode,@ActorCode,SYSUTCDATETIME());"));

        string rc = Read("338_MES_ComponentPartialReceiptNewTagsBothParts.sql");
        int a = rc.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentLot_SyncTemHandlingUnit", StringComparison.Ordinal);
        int b = rc.IndexOf("ALTER PROCEDURE MES.usp_FVN_ComponentPO_LabelData", StringComparison.Ordinal);
        Assert.Equal(1, Count(rc.Substring(a, b - a), "SET @ReceivedQr=CONCAT(N'FVN-HU:',CONVERT(nvarchar(36),@NewUid));"));
    }

    [Fact]
    public void Migration_350_keeps_legacy_qr_when_switch_is_off_and_uses_the_shared_numbering()
    {
        string sql = Read("350_MES_HuQrAllocatorAndMergedLot.sql");
        Assert.Contains("IsLegacy=0 AND IsEmitted=1", sql, StringComparison.Ordinal);        // chỉ phát tiền tố mới khi công tắc bật
        Assert.Contains("IF @Prefix IS NULL RETURN;", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_Tem_NextTemNo", sql, StringComparison.Ordinal);
        Assert.Contains("usp_FVN_MergedLot_Issue", sql, StringComparison.Ordinal);
        Assert.Contains("@OpType='MERGE' AND ISNULL(@LotCnt,0)>1", sql, StringComparison.Ordinal);
        Assert.Contains("IF @QrPayload IS NULL SET @QrPayload=N''FVN-HU:''", sql, StringComparison.Ordinal);
        Assert.Contains("@ReaderDeployed", sql, StringComparison.Ordinal);
        string executable = Regex.Replace(sql, @"/\*.*?\*/|--[^\r\n]*", string.Empty, RegexOptions.Singleline);
        Assert.DoesNotContain("CREATE OR ALTER", executable, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public void Migration_351_only_rewrites_the_two_known_prefix_tests_and_backs_up_first()
    {
        string sql = Read("351_MES_QrReaderSweep.sql");
        Assert.Contains("FVN_QrReaderSweepBackup", sql, StringComparison.Ordinal);
        Assert.Contains("h.QrPayload LIKE N''FVN-HU:%''", sql, StringComparison.Ordinal);
        Assert.Contains("LEFT(@QrPayload,7)=N''FVN-HU:''", sql, StringComparison.Ordinal);
        Assert.Contains("FVNFG|", sql, StringComparison.Ordinal);
    }
}
