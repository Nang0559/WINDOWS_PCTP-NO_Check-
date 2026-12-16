using Newtonsoft.Json.Linq;
using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net.Http;
using System.Security.Cryptography;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PCTP.AI
{
    /// <summary>Optional local Ollama embedding search with a per-user disk cache.</summary>
    internal static class PctpAiSemanticIndex
    {
        internal sealed class SearchHit
        {
            public string Source;
            public string Text;
            public double Score;
        }

        private sealed class Chunk
        {
            public string Source;
            public string Text;
            public string Key;
        }

        private static readonly HttpClient Http = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
        private static readonly object CacheLock = new object();
        private static readonly string CachePath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "PCTP", "AI", "Knowledge", ".semantic-cache.json");

        public static async Task<IReadOnlyList<SearchHit>> SearchAsync(
            string question, string endpoint, string embeddingModel, int maxHits, CancellationToken cancellationToken)
        {
            var chunks = LoadChunks();
            if (chunks.Count == 0 || string.IsNullOrWhiteSpace(question)) return new List<SearchHit>();

            JObject cache = LoadCache();
            string queryKey = Hash(embeddingModel + "\n" + question);
            float[] queryVector;
            if (cache[queryKey] is JArray cachedQuery)
                queryVector = cachedQuery.ToObject<float[]>();
            else
            {
                queryVector = (await EmbedAsync(endpoint, embeddingModel, new[] { question }, cancellationToken).ConfigureAwait(false))[0];
                cache[queryKey] = ToJson(queryVector);
            }

            var missing = chunks.Where(x => !(cache[x.Key] is JArray)).ToList();
            for (int offset = 0; offset < missing.Count; offset += 24)
            {
                cancellationToken.ThrowIfCancellationRequested();
                var batch = missing.Skip(offset).Take(24).ToArray();
                float[][] vectors = await EmbedAsync(endpoint, embeddingModel, batch.Select(x => x.Text).ToArray(), cancellationToken).ConfigureAwait(false);
                for (int i = 0; i < batch.Length && i < vectors.Length; i++)
                    cache[batch[i].Key] = ToJson(vectors[i]);
            }
            SaveCache(cache);

            return chunks.Select(x =>
            {
                var vector = cache[x.Key] is JArray arr ? arr.ToObject<float[]>() : null;
                return new SearchHit { Source = x.Source, Text = x.Text, Score = vector == null ? 0 : Cosine(queryVector, vector) };
            })
            .Where(x => x.Score > 0)
            .OrderByDescending(x => x.Score)
            .Take(Math.Max(1, maxHits))
            .ToArray();
        }

        private static List<Chunk> LoadChunks()
        {
            var result = new List<Chunk>();
            string[] roots =
            {
                Path.Combine(AppContext.BaseDirectory, "AI", "Knowledge"),
                PctpAiKnowledge.GetKnowledgeDirectory()
            };
            foreach (string root in roots.Distinct(StringComparer.OrdinalIgnoreCase))
            {
                if (!Directory.Exists(root)) continue;
                foreach (string path in Directory.GetFiles(root, "*.*", SearchOption.AllDirectories)
                    .Where(p => p.EndsWith(".md", StringComparison.OrdinalIgnoreCase) || p.EndsWith(".txt", StringComparison.OrdinalIgnoreCase))
                    .Take(300))
                {
                    try
                    {
                        var info = new FileInfo(path);
                        if (info.Length <= 0 || info.Length > 1024 * 1024) continue;
                        string text = File.ReadAllText(path, Encoding.UTF8);
                        string source = Path.GetFileName(path);
                        foreach (string part in SplitChunks(text, 1200).Take(30))
                        {
                            string normalized = source + "\n" + part.Trim();
                            if (normalized.Length < 40) continue;
                            result.Add(new Chunk { Source = source, Text = normalized, Key = Hash(normalized) });
                            if (result.Count >= 240) return result;
                        }
                    }
                    catch { }
                }
            }
            return result;
        }

        private static IEnumerable<string> SplitChunks(string text, int maxLength)
        {
            var current = new StringBuilder();
            foreach (string paragraph in (text ?? "").Replace("\r", "").Split(new[] { "\n\n" }, StringSplitOptions.RemoveEmptyEntries))
            {
                string value = paragraph.Trim();
                if (value.Length == 0) continue;
                if (value.Length > maxLength)
                {
                    if (current.Length > 0) { yield return current.ToString(); current.Clear(); }
                    for (int i = 0; i < value.Length; i += maxLength)
                        yield return value.Substring(i, Math.Min(maxLength, value.Length - i));
                    continue;
                }
                if (current.Length + value.Length + 2 > maxLength && current.Length > 0)
                {
                    yield return current.ToString();
                    current.Clear();
                }
                if (current.Length > 0) current.AppendLine().AppendLine();
                current.Append(value);
            }
            if (current.Length > 0) yield return current.ToString();
        }

        private static async Task<float[][]> EmbedAsync(
            string endpoint, string model, string[] input, CancellationToken cancellationToken)
        {
            string baseUrl = (endpoint ?? "").TrimEnd('/');
            if (baseUrl.EndsWith("/api/chat", StringComparison.OrdinalIgnoreCase))
                baseUrl = baseUrl.Substring(0, baseUrl.Length - "/api/chat".Length);
            if (baseUrl.EndsWith("/v1/chat/completions", StringComparison.OrdinalIgnoreCase))
                baseUrl = baseUrl.Substring(0, baseUrl.Length - "/v1/chat/completions".Length);
            var payload = new JObject
            {
                ["model"] = model,
                ["input"] = new JArray(input)
            };
            using (var response = await Http.PostAsync(baseUrl + "/api/embed",
                new StringContent(payload.ToString(), Encoding.UTF8, "application/json"), cancellationToken).ConfigureAwait(false))
            {
                string body = await response.Content.ReadAsStringAsync(cancellationToken).ConfigureAwait(false);
                if (!response.IsSuccessStatusCode)
                    throw new InvalidOperationException("Ollama embedding HTTP " + (int)response.StatusCode + ": " +
                        (body.Length > 500 ? body.Substring(0, 500) : body));
                JObject json = JObject.Parse(body);
                JArray embeddings = json["embeddings"] as JArray;
                if (embeddings == null || embeddings.Count == 0)
                    throw new InvalidOperationException("Mô hình embedding không trả về embeddings. Cài model embedding Ollama, ví dụ nomic-embed-text.");
                return embeddings.Select(x => x.ToObject<float[]>()).Where(x => x != null).ToArray();
            }
        }

        private static JObject LoadCache()
        {
            lock (CacheLock)
            {
                try
                {
                    if (File.Exists(CachePath)) return JObject.Parse(File.ReadAllText(CachePath, Encoding.UTF8));
                }
                catch { }
                return new JObject();
            }
        }

        private static void SaveCache(JObject cache)
        {
            lock (CacheLock)
            {
                try
                {
                    Directory.CreateDirectory(Path.GetDirectoryName(CachePath));
                    string temp = CachePath + ".tmp";
                    File.WriteAllText(temp, cache.ToString(), new UTF8Encoding(false));
                    if (File.Exists(CachePath)) File.Replace(temp, CachePath, null);
                    else File.Move(temp, CachePath);
                }
                catch { }
            }
        }

        private static JArray ToJson(float[] vector)
        {
            var result = new JArray();
            foreach (float value in vector) result.Add(value);
            return result;
        }

        private static string Hash(string value)
        {
            using (var sha = SHA256.Create())
            {
                byte[] bytes = sha.ComputeHash(Encoding.UTF8.GetBytes(value ?? ""));
                return BitConverter.ToString(bytes).Replace("-", "").ToLowerInvariant();
            }
        }

        private static double Cosine(float[] left, float[] right)
        {
            if (left == null || right == null || left.Length == 0 || left.Length != right.Length) return 0;
            double dot = 0, a = 0, b = 0;
            for (int i = 0; i < left.Length; i++)
            {
                dot += left[i] * right[i];
                a += left[i] * left[i];
                b += right[i] * right[i];
            }
            return a <= 0 || b <= 0 ? 0 : dot / (Math.Sqrt(a) * Math.Sqrt(b));
        }
    }
}
