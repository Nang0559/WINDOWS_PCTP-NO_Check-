using System;
using System.IO;
using System.Linq;
using System.Text.Json;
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
    public void ShellFlowsAndRuntimeScreensExposeSafeHelpRoutes()
    {
        string flow = Source("FormModuleFlow.source.cs");
        string runtime = Source("UiScreenRuntimeForm.source.cs");
        string catalog = Source("WmsHelpCatalog.source.cs");
        var catalogKeys = Regex.Matches(catalog, "Topic\\(\\s*\\\"([^\\\"]+)\\\"")
            .Cast<Match>().Select(match => match.Groups[1].Value).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var formRoutes = Regex.Matches(flow + Environment.NewLine + runtime, "return \\\"([^\\\"]+)\\\"")
            .Cast<Match>().Select(match => match.Groups[1].Value).ToList();

        Assert.Contains("public string HelpKey", flow);
        Assert.Contains("public string HelpKey", runtime);
        Assert.NotEmpty(formRoutes);
        Assert.All(formRoutes, route => Assert.Contains(route, catalogKeys));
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

    [Fact]
    public void EverySelectableCatalogKeyHasImageAndManifestEntry()
    {
        string catalog = Source("WmsHelpCatalog.source.cs");
        var keys = Regex.Matches(catalog, "Topic\\(\\s*\\\"([^\\\"]+)\\\"")
            .Cast<Match>().Select(match => match.Groups[1].Value)
            .Where(key => !string.Equals(key, "Help.NotMapped", StringComparison.OrdinalIgnoreCase))
            .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
        using JsonDocument manifest = JsonDocument.Parse(Source("help-image-manifest.json"));

        Assert.NotEmpty(keys);
        foreach (string key in keys)
        {
            Assert.True(manifest.RootElement.TryGetProperty(key, out _), "Missing manifest entry: " + key);
            Assert.True(File.Exists(Path.Combine(AppContext.BaseDirectory, "HelpAssets", key + ".png")), "Missing real PNG: " + key);
        }
    }

    [Fact]
    public void EveryHelpMarkdownImageReferenceExists()
    {
        string docsRoot = Path.Combine(AppContext.BaseDirectory, "docs-help");
        Assert.True(Directory.Exists(docsRoot));
        foreach (string file in Directory.GetFiles(docsRoot, "*.md", SearchOption.AllDirectories))
        {
            string markdown = File.ReadAllText(file);
            foreach (Match image in Regex.Matches(markdown, "!\\[[^\\]]*\\]\\(([^)]+\\.png)\\)"))
            {
                string imageName = Path.GetFileName(image.Groups[1].Value);
                Assert.True(File.Exists(Path.Combine(AppContext.BaseDirectory, "HelpAssets", imageName)),
                    "Missing Help image " + imageName + " referenced by " + file);
            }
        }
    }
}
