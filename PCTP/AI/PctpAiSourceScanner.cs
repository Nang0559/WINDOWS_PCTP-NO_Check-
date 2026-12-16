using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Xml.Linq;

namespace PCTP.AI
{
    /// <summary>Creates source-derived screen, SQL and architecture knowledge. Output remains an unverified draft.</summary>
    internal static class PctpAiSourceScanner
    {
        private sealed class Screen
        {
            public string Name;
            public string BaseType;
            public string File;
            public string[] Captions;
            public string[] Methods;
            public int Clicks;
        }

        public static string Generate(string selectedRoot)
        {
            if (string.IsNullOrWhiteSpace(selectedRoot) || !Directory.Exists(selectedRoot))
                throw new DirectoryNotFoundException("Không tìm thấy thư mục mã nguồn PCTP.");
            string root = Path.GetFullPath(selectedRoot);
            string projectRoot = File.Exists(Path.Combine(root, "PCTP.Net10.csproj")) ? root : Path.Combine(root, "PCTP");
            string projectFile = Path.Combine(projectRoot, "PCTP.Net10.csproj");
            if (!File.Exists(projectFile))
                throw new FileNotFoundException("Hãy chọn thư mục gốc repository hoặc thư mục PCTP có PCTP.Net10.csproj.", projectFile);
            if (projectRoot == root) root = Directory.GetParent(projectRoot)?.FullName ?? projectRoot;

            var sourceFiles = GetSourceFiles(projectRoot, projectFile).ToArray();
            var screens = new List<Screen>();
            foreach (string file in sourceFiles)
            {
                string source;
                try { source = File.ReadAllText(file, Encoding.UTF8); } catch { continue; }
                foreach (Match m in Regex.Matches(source, @"\bclass\s+(?<name>[A-Za-z_]\w*)\s*:\s*(?<base>[^{\r\n]+)"))
                {
                    string baseType = m.Groups["base"].Value.Trim();
                    if (!Regex.IsMatch(baseType, @"\b(Form|XtraForm|RibbonForm|UserControl|XtraUserControl)\b")) continue;
                    screens.Add(new Screen
                    {
                        Name = m.Groups["name"].Value,
                        BaseType = baseType,
                        File = Path.GetRelativePath(root, file).Replace('\\', '/'),
                        Captions = Regex.Matches(source, @"(?:this\.)?(?:Text|Caption)\s*=\s*""([^""]{2,100})""")
                            .Cast<Match>().Select(x => x.Groups[1].Value.Trim()).Distinct(StringComparer.OrdinalIgnoreCase).Take(10).ToArray(),
                        Methods = Regex.Matches(source, @"\b(?:public|private|protected|internal)\s+(?:static\s+)?(?:async\s+)?[\w<>,\[\]?.]+\s+(?<name>[A-Za-z_]\w*)\s*\(")
                            .Cast<Match>().Select(x => x.Groups["name"].Value).Distinct().Take(30).ToArray(),
                        Clicks = Regex.Matches(source, @"\b[A-Za-z_]\w*\.Click\s*\+=").Count
                    });
                }
            }

            var sql = new List<Tuple<string, string, string>>();
            foreach (string file in Directory.EnumerateFiles(root, "*.sql", SearchOption.AllDirectories).Where(IsRelevant))
            {
                string body;
                try { body = File.ReadAllText(file, Encoding.UTF8); } catch { continue; }
                foreach (Match m in Regex.Matches(body,
                    @"\bCREATE\s+(?<kind>TABLE|VIEW|PROC(?:EDURE)?|FUNCTION|TRIGGER)\s+(?:\[?(?<schema>[A-Za-z_]\w*)\]?\s*\.\s*)?\[?(?<name>[A-Za-z_]\w*)\]?",
                    RegexOptions.IgnoreCase))
                {
                    string name = m.Groups["schema"].Success ? m.Groups["schema"].Value + "." + m.Groups["name"].Value : m.Groups["name"].Value;
                    sql.Add(Tuple.Create(m.Groups["kind"].Value.ToUpperInvariant(), name, Path.GetRelativePath(root, file).Replace('\\', '/')));
                }
            }

            string output = Path.Combine(projectRoot, "AI", "Knowledge", "Generated");
            Directory.CreateDirectory(output);
            var index = new StringBuilder();
            index.AppendLine("# PCTP AI - Source Knowledge Index");
            index.AppendLine();
            index.AppendLine("- Generated: " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
            index.AppendLine("- C# files scanned: " + sourceFiles.Length);
            index.AppendLine("- Form/UserControl classes: " + screens.Count);
            index.AppendLine("- SQL CREATE objects detected: " + sql.Count);
            index.AppendLine("- Evidence status: SOURCE_DERIVED_DRAFT");
            index.AppendLine();
            index.AppendLine("> Code-derived inventory only. It does not prove runtime deployment, menu visibility, role permission or an approved business process.");
            index.AppendLine();
            index.AppendLine("- 01-SCREEN-CATALOG.md: detected screens, candidate captions and event handlers.");
            index.AppendLine("- 02-DATABASE-CATALOG.md: CREATE statements found in repository SQL.");
            index.AppendLine("- 03-SOURCE-MAP.md: source-directory map, not a business workflow.");
            index.AppendLine("- 04-VALIDATION-QUEUE.md: items requiring human confirmation.");
            Write(output, "00-INDEX.md", index.ToString());

            var screenDoc = new StringBuilder();
            screenDoc.AppendLine("# PCTP screen catalogue - source-derived draft");
            screenDoc.AppendLine();
            screenDoc.AppendLine("| Class | Base type | Source | Click events |");
            screenDoc.AppendLine("|---|---|---|---:|");
            foreach (var s in screens.OrderBy(x => x.File, StringComparer.OrdinalIgnoreCase))
                screenDoc.AppendLine("| " + s.Name + " | " + Cell(s.BaseType) + " | " + Cell(s.File) + " | " + s.Clicks + " |");
            screenDoc.AppendLine();
            foreach (var s in screens.OrderBy(x => x.Name, StringComparer.OrdinalIgnoreCase))
            {
                screenDoc.AppendLine("## " + s.Name);
                screenDoc.AppendLine("- Source: " + s.File);
                screenDoc.AppendLine("- Inheritance: " + Cell(s.BaseType));
                screenDoc.AppendLine("- Candidate Text/Caption values: " + (s.Captions.Length == 0 ? "Not detected" : string.Join("; ", s.Captions)));
                screenDoc.AppendLine("- Candidate method names: " + (s.Methods.Length == 0 ? "Not detected" : string.Join(", ", s.Methods)));
                screenDoc.AppendLine("- Click subscriptions detected: " + s.Clicks);
                screenDoc.AppendLine("- Validation status: NEEDS_RUNTIME_SCREENSHOT_AND_OWNER_CONFIRMATION");
                screenDoc.AppendLine();
                var detail = new StringBuilder();
                detail.AppendLine("# " + s.Name);
                detail.AppendLine();
                detail.AppendLine("- Evidence: SOURCE_DERIVED_DRAFT");
                detail.AppendLine("- Source: " + s.File);
                detail.AppendLine("- Base type: " + Cell(s.BaseType));
                detail.AppendLine("- Candidate captions: " + string.Join("; ", s.Captions));
                detail.AppendLine("- Candidate methods: " + string.Join(", ", s.Methods));
                detail.AppendLine("- Click event subscriptions: " + s.Clicks);
                detail.AppendLine("- Confirm actual menu path, screenshot, required fields, validation, role visibility and business meaning before publishing instructions.");
                Write(Path.Combine(output, "Screens"), SafeName(s.Name) + ".md", detail.ToString());
            }
            Write(output, "01-SCREEN-CATALOG.md", screenDoc.ToString());

            var db = new StringBuilder();
            db.AppendLine("# PCTP SQL object catalogue - source-derived draft");
            db.AppendLine();
            db.AppendLine("| Type | Object | SQL file |");
            db.AppendLine("|---|---|---|");
            foreach (var x in sql.OrderBy(x => x.Item1).ThenBy(x => x.Item2))
                db.AppendLine("| " + x.Item1 + " | " + x.Item2 + " | " + Cell(x.Item3) + " |");
            db.AppendLine();
            db.AppendLine("> Only CREATE statements are inventoried. Runtime DB contents, dynamic SQL, IFS objects, ownership and actual usage are not inferred.");
            Write(output, "02-DATABASE-CATALOG.md", db.ToString());

            var map = new StringBuilder();
            map.AppendLine("# PCTP source map");
            map.AppendLine();
            map.AppendLine("This graph groups UI classes by source directory; it is not an approved business process.");
            map.AppendLine();
            string fence = new string((char)96, 3);
            map.AppendLine(fence + "mermaid");
            map.AppendLine("flowchart TB");
            map.AppendLine("    PCTP[PCTP source project]");
            var groups = screens.GroupBy(x => Module(x.File)).OrderBy(x => x.Key).ToArray();
            for (int g = 0; g < groups.Length; g++)
            {
                string groupId = "M" + g;
                map.AppendLine("    PCTP --> " + groupId + "[\"" + Mermaid(groups[g].Key) + "\"]");
                int n = 0;
                foreach (var s in groups[g].Take(8))
                {
                    string id = groupId + "S" + (++n);
                    map.AppendLine("    " + groupId + " --> " + id + "[\"" + Mermaid(s.Name) + "\"]");
                }
            }
            map.AppendLine(fence);
            map.AppendLine();
            map.AppendLine("Edges represent source-directory grouping only. They do not imply runtime navigation, service calls, authorization or transaction order.");
            Write(output, "03-SOURCE-MAP.md", map.ToString());

            Write(output, "04-VALIDATION-QUEUE.md",
                "# PCTP AI knowledge validation queue\n\n" +
                "1. Capture runtime screenshots and confirm actual menu paths.\n" +
                "2. Verify each field, button, validation rule and role visibility.\n" +
                "3. Trace UI events to application services and read/write repositories.\n" +
                "4. Confirm SQL object ownership, source system, keys and units.\n" +
                "5. Draw approved business-process Mermaid flows with the process owner.\n" +
                "6. Define KPI formulas, date rules, exclusions and groupings before statistics are enabled.\n\n" +
                "Runtime screenshots, approved process flows and live business-data tools are not created by this static scanner.\n");

            string local = Path.Combine(PctpAiKnowledge.GetKnowledgeDirectory(), "Generated");
            CopyMarkdown(output, local);
            return "Đã quét " + sourceFiles.Length + " file C#; phát hiện " + screens.Count +
                " form/control và " + sql.Count + " SQL object. Tài liệu đã tạo tại " + output +
                " và đồng bộ vào Knowledge Base " + local + ". Tất cả được đánh dấu là bản nháp cần xác minh.";
        }

        private static IEnumerable<string> GetSourceFiles(string projectRoot, string projectFile)
        {
            var files = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            try
            {
                var doc = XDocument.Load(projectFile);
                foreach (var item in doc.Descendants().Where(x => x.Name.LocalName == "Compile"))
                {
                    string include = (string)item.Attribute("Include");
                    if (string.IsNullOrWhiteSpace(include) || include.IndexOfAny(new[] { '*', '?' }) >= 0) continue;
                    string path = Path.GetFullPath(Path.Combine(projectRoot, include.Replace('\\', Path.DirectorySeparatorChar)));
                    if (File.Exists(path)) files.Add(path);
                }
            }
            catch { }
            if (files.Count == 0)
                foreach (string file in Directory.EnumerateFiles(projectRoot, "*.cs", SearchOption.AllDirectories).Where(IsRelevant))
                    files.Add(Path.GetFullPath(file));
            return files.OrderBy(x => x, StringComparer.OrdinalIgnoreCase);
        }

        private static bool IsRelevant(string path)
        {
            return !path.Replace('\\', '/').Split('/').Any(x =>
                x.Equals(".git", StringComparison.OrdinalIgnoreCase) ||
                x.Equals("bin", StringComparison.OrdinalIgnoreCase) ||
                x.Equals("obj", StringComparison.OrdinalIgnoreCase) ||
                x.Equals("node_modules", StringComparison.OrdinalIgnoreCase));
        }

        private static string Module(string path)
        {
            string[] parts = path.Replace('\\', '/').Split('/');
            int i = Array.FindIndex(parts, x => x.Equals("Modules", StringComparison.OrdinalIgnoreCase));
            return i >= 0 && i + 1 < parts.Length ? "Modules/" + parts[i + 1] : (parts.Length > 1 ? parts[0] : "Other");
        }

        private static string Cell(string value) => (value ?? "").Replace("|", "\\|").Replace("\r", " ").Replace("\n", " ");
        private static string Mermaid(string value) => (value ?? "").Replace("\"", "'").Replace("[", "(").Replace("]", ")").Replace("\r", " ").Replace("\n", " ");
        private static string SafeName(string value) => Regex.Replace(value ?? "Screen", @"[^A-Za-z0-9_.-]+", "_").Trim('_');

        private static void Write(string folder, string name, string value)
        {
            Directory.CreateDirectory(folder);
            File.WriteAllText(Path.Combine(folder, name), value, new UTF8Encoding(false));
        }

        private static void CopyMarkdown(string source, string target)
        {
            Directory.CreateDirectory(target);
            foreach (string file in Directory.EnumerateFiles(source, "*.md", SearchOption.AllDirectories))
            {
                string relative = Path.GetRelativePath(source, file);
                string destination = Path.Combine(target, relative);
                Directory.CreateDirectory(Path.GetDirectoryName(destination));
                File.Copy(file, destination, true);
            }
        }
    }
}
