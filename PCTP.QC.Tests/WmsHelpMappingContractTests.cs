using System;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests;

public sealed class WmsHelpMappingContractTests
{
    private static string Source(string name) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, name));

    [Fact]
    public void EveryHardCodedRouteResolvesToACatalogTopic()
    {
        string catalog = Source("WmsHelpCatalog.source.cs");
        string context = Source("WmsHelpContext.source.cs");
        var keys = Regex.Matches(catalog, "Topic\\(\\s*\\\"([^\\\"]+)\\\"")
            .Cast<Match>().Select(match => match.Groups[1].Value).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var routes = Regex.Matches(context, "return \\\"([^\\\"]+)\\\"")
            .Cast<Match>().Select(match => match.Groups[1].Value).Where(key => key.Contains(".")).ToList();

        Assert.NotEmpty(routes);
        Assert.All(routes, route => Assert.Contains(route, keys));
        Assert.Contains("Help.NotMapped", keys);
        Assert.Contains("HelpKey", context);
        Assert.Contains("FormKey", context);
        Assert.Contains("RouteKey", context);
        Assert.Contains("ContextId", context);
    }

    [Fact]
    public void ViewerUsesBusinessTitlesAndSearchInsteadOfRuntimeTypeNames()
    {
        string topic = Source("WmsHelpTopic.source.cs");
        string viewer = Source("FormWmsHelp.source.cs");
        string service = Source("WmsHelpService.source.cs");
        string context = Source("WmsHelpContext.source.cs");

        Assert.Contains("DisplayTitle", topic);
        Assert.Contains("DisplayMember = nameof(WmsHelpTopic.DisplayTitle)", viewer);
        Assert.Contains("_topics.Items.Add(item)", viewer);
        Assert.Contains("override string ToString()", topic);
        Assert.Contains("Search_EditValueChanged", viewer);
        Assert.DoesNotContain("DisplayMember = \"WmsHelpTopic\"", viewer);
        Assert.Contains("Help.NotMapped", service);
        Assert.Contains("Where(x => !string.Equals(x.Key, \"Help.NotMapped\"", service);
        Assert.Contains("FormType={0}; RouteKey={1}; ContextId={2}", context);
        Assert.Contains("Key + \".png\"", topic);
        Assert.Contains("ScreenshotFileName", viewer);
    }

    [Fact]
    public void EveryTopicScreenshotReferenceExistsInCopiedAssets()
    {
        string captureStatus = Source("docs-help-capture-status.md");
        string readme = Source("docs-help-readme.md");
        var names = Regex.Matches(captureStatus + Environment.NewLine + readme, "!\\[[^\\]]*\\]\\(([^)]+\\.png)\\)")
            .Cast<Match>().Select(match => match.Groups[1].Value)
            .Select(path => Path.GetFileName(path)).Distinct(StringComparer.OrdinalIgnoreCase).ToList();

        Assert.NotEmpty(names);
        foreach (string name in names)
            Assert.True(File.Exists(Path.Combine(AppContext.BaseDirectory, "HelpAssets", name)), "Missing Help image: " + name);
    }
}
