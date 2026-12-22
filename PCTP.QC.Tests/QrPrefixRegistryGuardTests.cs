using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>Consumers must delegate QR prefix recognition to QrKindRegistry.</summary>
public sealed class QrPrefixRegistryGuardTests
{
    private static readonly Regex PrefixLiteral = new Regex(
        "\"[^\"]*(?:FVN(?:1|FG|WIP|2|G)?\\||FVN-HU:)[^\"]*\"",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    private static readonly string[] ConsumerFiles =
    {
        "Modules/NhapKho/ComponentReceiving/ComponentLabelQr.cs",
        "Modules/MesPlanning/WarehouseVoucherRules.cs",
        "Modules/GiaoHangKhach/Services/DeliveryScanRouter.cs",
        "Modules/KhoLinhKien/ComponentPoLabelPrint.cs",
        "Modules/MesPlanning/ProductionExecutionService.cs",
        "Modules/MesPlanning/ComponentTemSplitCombineRules.cs",
        "Modules/MesPlanning/ComponentIssueScanValidator.cs",
        "Modules/KhoLinhKien/UI/FormKiemKeHangVeScan.cs",
        "Modules/MesPlanning/UI/FormTachTemLinhKien.cs",
        "Modules/MesPlanning/Documents/ComponentDemandIssueInputProvider.cs",
        "Modules/GiaoHangKhach/SubForm/FormGhepLotThuCong.cs"
    };

    [Fact]
    public void Consumer_code_does_not_own_qr_prefix_literals()
    {
        DirectoryInfo dir = new DirectoryInfo(AppContext.BaseDirectory);
        string appRoot = null;
        while (dir != null)
        {
            if (Directory.Exists(Path.Combine(dir.FullName, "PCTP", "Shared"))
                && Directory.Exists(Path.Combine(dir.FullName, "PCTP.QC.Tests")))
            {
                appRoot = Path.Combine(dir.FullName, "PCTP");
                break;
            }
            dir = dir.Parent;
        }
        Assert.True(appRoot != null, "Không tìm thấy thư mục PCTP/.");

        var offenders = ConsumerFiles
            .SelectMany(path =>
            {
                string full = Path.Combine(appRoot, path.Replace('/', Path.DirectorySeparatorChar));
                Assert.True(File.Exists(full), "Không tìm thấy file consumer: " + path);
                return File.ReadAllLines(full).Select((line, index) => new { Path = path, Line = index + 1, Text = line });
            })
            .Where(x => !x.Text.TrimStart().StartsWith("//") && PrefixLiteral.IsMatch(x.Text))
            .Select(x => x.Path + ":" + x.Line + " " + x.Text.Trim())
            .ToList();

        Assert.True(offenders.Count == 0,
            "Consumer đang hard-code tiền tố QR; hãy dùng QrKindRegistry:\n" + string.Join("\n", offenders));
    }
}
