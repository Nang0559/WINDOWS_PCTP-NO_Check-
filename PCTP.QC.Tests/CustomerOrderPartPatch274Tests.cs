using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using PCTP.Modules.CustomerOrderPart;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class CustomerOrderPartUiTests
{
    [Theory]
    [InlineData(null, false)] [InlineData("", false)] [InlineData("  ", false)] [InlineData("false", false)] [InlineData("0", false)]
    [InlineData("maybe", false)] [InlineData("true", true)] [InlineData("TRUE", true)] [InlineData(" 1 ", true)] [InlineData("Yes", true)] [InlineData("on", true)]
    public void IfsFlagIsOffUnlessExplicitlyEnabled(string raw, bool expected) => Assert.Equal(expected, CustomerOrderPartUi.ParseFlag(raw));

    [Theory]
    [InlineData("NOT_ISSUED", "Chưa xuất")] [InlineData("IN_TRANSIT", "Đang chuyển, chờ kho FG nhận")]
    [InlineData("PARTLY_RECEIVED", "Kho FG nhận một phần")] [InlineData("AT_FG", "Đã ở kho FG, chưa giao")]
    [InlineData("PARTLY_DELIVERED", "Đã giao một phần")] [InlineData("DELIVERED", "Đã giao hết")] [InlineData("CANCELLED", "Đã hủy")]
    [InlineData("at_fg", "Đã ở kho FG, chưa giao")] [InlineData("", "")] [InlineData(null, "")] [InlineData("SOMETHING_NEW", "SOMETHING_NEW")]
    public void FulfilmentLabelsAreVietnameseAndUnknownCodesPassThrough(string code, string expected) =>
        Assert.Equal(expected, CustomerOrderPartUi.FulfilmentLabel(code));
}

public sealed class CustomerOrderPartPatch274ContractTests
{
    private static string Read(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));
    private static string ViewOf(string sql)
    {
        int a = sql.IndexOf("CREATE VIEW MES.vw_FVN_CustomerOrderPartRequestReconciliation", StringComparison.Ordinal);
        Assert.True(a >= 0);
        int b = sql.IndexOf("\nGO", a, StringComparison.Ordinal);
        return sql.Substring(a, b - a);
    }
    // Only the top-level select list (sub-query aliases in the OUTER APPLY blocks come after it and are not output columns).
    private static string[] Aliases(string view)
    {
        int from = view.IndexOf("FROM MES.FVN_CustomerOrderPartRequest q", StringComparison.Ordinal);
        Assert.True(from > 0);
        return Regex.Matches(view.Substring(0, from), @"\bAS\s+(?<n>[A-Za-z0-9_]+)\s*(,|\r?\n|$)")
            .Cast<Match>().Select(m => m.Groups["n"].Value).ToArray();
    }

    [Fact] public void KeepsEveryColumnOf269InTheSameOrderAndAppendsFulfilmentStatusLast()
    {
        string[] old = Aliases(ViewOf(Read("269_MES_CustomerOrderPartFgReturnAndReopen.sql")));
        string[] now = Aliases(ViewOf(Read("274_MES_CustomerOrderPartFulfilmentStatus.sql")));
        Assert.Contains("ReturnedQty", old);
        Assert.Equal(old.Concat(new[] { "FulfilmentStatus" }).ToArray(), now);
    }

    [Fact] public void AllSevenStatusesAreProducedAndDeliveredNeedsTheWholeRequest()
    {
        string v = ViewOf(Read("274_MES_CustomerOrderPartFulfilmentStatus.sql"));
        foreach (string s in new[] { "CANCELLED", "NOT_ISSUED", "DELIVERED", "PARTLY_DELIVERED", "IN_TRANSIT", "PARTLY_RECEIVED", "AT_FG" })
            Assert.Contains("'" + s + "'", v);
        Assert.Contains("q.RequestedQty>0 AND ISNULL(i.DeliveredQty,0)>=q.RequestedQty THEN 'DELIVERED'", v);
        Assert.True(v.IndexOf("'DELIVERED'", StringComparison.Ordinal) < v.IndexOf("'PARTLY_DELIVERED'", StringComparison.Ordinal));
    }

    [Fact] public void MigrationIsGuardedAndLeavesTablesAndRequestStatusAlone()
    {
        string sql = Read("274_MES_CustomerOrderPartFulfilmentStatus.sql");
        Assert.Contains("MigrationVersion='269'", sql);
        Assert.Contains("THROW 63300", sql);
        Assert.DoesNotContain("ALTER TABLE", sql);
        Assert.DoesNotContain("UPDATE MES.FVN_CustomerOrderPartRequest", sql);
    }

    [Fact] public void IfsPartsOfTheQueueScreenAreOnlyBuiltWhenTheFlagIsOn()
    {
        string form = Read("FormCustomerOrderPartQueue.source.txt");
        Assert.Contains("CustomerOrderPartSettings.IfsOutboxEnabled", form);
        Assert.Contains("if (_ifsEnabled) { var p3 = tabs.TabPages.Add(\"Outbox IFS\")", form);
        Assert.Contains("if (_ifsEnabled) bar.Controls.Add(requeue);", form);
        Assert.Contains("if (_ifsEnabled)\n                {\n                    try", form.Replace("\r\n", "\n"));
        Assert.Contains("CustomerOrderPartUi.FulfilmentLabel", form);
    }

    [Fact] public void ServiceSkipsIfsStatusQueryAndRefusesRequeueWhileDisabled()
    {
        string svc = Read("CustomerOrderPartService.source.txt");
        Assert.Contains("_repo.ListQueue(site, status, customer, part, CustomerOrderPartSettings.IfsOutboxEnabled)", svc);
        int req = svc.IndexOf("public DataTable RequeueOutbox", StringComparison.Ordinal);
        Assert.True(svc.IndexOf("if (!CustomerOrderPartSettings.IfsOutboxEnabled)", req, StringComparison.Ordinal) > req);
        string repo = Read("CustomerOrderPartRepository.source.txt");
        Assert.Contains("if (includeIfsStatus)", repo);
        Assert.Contains("SELECT *\nFROM MES.vw_FVN_CustomerOrderPartRequestReconciliation", repo.Replace("\r\n", "\n"));
    }

    [Fact] public void AppConfigDefaultsTheIfsFlagToFalse()
    {
        string cfg = Read("PCTP.App.config.source.txt");
        Assert.Matches(@"<add key=""IFS_OUTBOX_ENABLED"" value=""false""\s*/>", cfg);
    }

    [Fact] public void FlowCatalogShowsTheCorqStepsInsideTheirModules()
    {
        string cat = Read("ModuleFlowCatalog.source.cs");
        int lk = cat.IndexOf("[LinhKien] = new", StringComparison.Ordinal), sx = cat.IndexOf("[SanXuat] = new", StringComparison.Ordinal);
        int tp = cat.IndexOf("[ThanhPham] = new", StringComparison.Ordinal), gh = cat.IndexOf("[GiaoHang] = new", StringComparison.Ordinal);
        Assert.True(lk >= 0 && sx > lk && tp > sx && gh > tp);
        string linhKien = cat.Substring(lk, sx - lk), thanhPham = cat.Substring(tp, gh - tp);
        foreach (string n in new[] { "menuCorqRule", "menuCorqQueue", "menuCorqIssue" }) Assert.Contains("new FlowStage(\"" + n + "\"", linhKien);
        Assert.Contains("new FlowStage(\"menuCorqReceive\"", thanhPham);
        Assert.True(linhKien.IndexOf("menuYeuCauXuatLinhKien", StringComparison.Ordinal) < linhKien.IndexOf("menuCorqRule", StringComparison.Ordinal));
        Assert.True(linhKien.IndexOf("menuCorqIssue", StringComparison.Ordinal) < linhKien.IndexOf("menuMesComponentFlow", StringComparison.Ordinal));
    }
}
