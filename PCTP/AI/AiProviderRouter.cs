using Newtonsoft.Json.Linq;
using System;
using System.Collections.Generic;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Text;
using System.Threading;
using System.Threading.Tasks;

namespace PCTP.AI
{
    internal sealed class AiProviderRouter
    {
        private static readonly HttpClient Client = new HttpClient { Timeout = TimeSpan.FromSeconds(90) };
        private readonly IReadOnlyList<AiProviderOptions> _providers;

        public AiProviderRouter()
        {
            _providers = AiProviderOptions.LoadHybrid();
        }

        public string ProviderStatus
        {
            get
            {
                if (_providers.Count == 0)
                    return "Chưa cấu hình Ollama local. Chọn Cấu hình AI để thiết lập.";
                return "AI ưu tiên local: " + string.Join(" → ", System.Linq.Enumerable.Select(_providers, p => p.Name));
            }
        }

        public Task<string> AskAsync(string question, CancellationToken cancellationToken)
        {
            if (string.IsNullOrWhiteSpace(question))
                throw new ArgumentException("Vui lòng nhập câu hỏi.", nameof(question));
            return AskAsync(new List<AiChatMessage>
            {
                new AiChatMessage { role = "user", content = question }
            }, cancellationToken);
        }

        public Task<string> AskAsync(IReadOnlyList<AiChatMessage> history, CancellationToken cancellationToken)
        {
            return AskAsync(history, null, cancellationToken);
        }

        public async Task<string> AskAsync(IReadOnlyList<AiChatMessage> history, IProgress<string> tokenProgress, CancellationToken cancellationToken)
        {
            if (history == null || history.Count == 0)
                throw new ArgumentException("Vui lòng nhập câu hỏi.", nameof(history));
            if (_providers.Count == 0)
                throw new InvalidOperationException("Chưa có AI provider khả dụng. Hãy mở Cấu hình AI để thiết lập Ollama local.");

            var errors = new List<string>();
            foreach (AiProviderOptions provider in _providers)
            {
                try
                {
                    return await SendAsync(provider, history, tokenProgress, cancellationToken).ConfigureAwait(false);
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception ex)
                {
                    errors.Add(provider.Name + ": " + ex.Message);
                }
            }
            throw new InvalidOperationException("Không có nhà cung cấp AI nào phản hồi thành công. " + string.Join(" | ", errors));
        }

        private static async Task<string> SendAsync(AiProviderOptions provider, IReadOnlyList<AiChatMessage> history, IProgress<string> tokenProgress, CancellationToken cancellationToken)
        {
            string lastUserQuestion = string.Empty;
            for (int i = history.Count - 1; i >= 0; i--)
                if (history[i] != null && history[i].role == "user") { lastUserQuestion = history[i].content ?? string.Empty; break; }
            bool isOllama = string.Equals(provider.Name, "Ollama", StringComparison.OrdinalIgnoreCase);
            string embeddingModel = Environment.GetEnvironmentVariable("PCTP_AI_EMBEDDING_MODEL");
            if (string.IsNullOrWhiteSpace(embeddingModel)) embeddingModel = "nomic-embed-text";
            bool useSemantic = isOllama && !string.Equals(
                Environment.GetEnvironmentVariable("PCTP_AI_ENABLE_SEMANTIC_RAG"), "false", StringComparison.OrdinalIgnoreCase);
            string system = await PctpAiKnowledge.BuildSystemPromptAsync(
                lastUserQuestion, provider.Endpoint, embeddingModel, useSemantic, cancellationToken).ConfigureAwait(false);
            var messages = new JArray
            {
                new JObject { ["role"] = "system", ["content"] = system }
            };
            int first = Math.Max(0, history.Count - 12);
            for (int i = first; i < history.Count; i++)
            {
                AiChatMessage item = history[i];
                if (item == null || string.IsNullOrWhiteSpace(item.content)) continue;
                string role = item.role == "assistant" ? "assistant" : "user";
                messages.Add(new JObject { ["role"] = role, ["content"] = item.content });
            }

            // Ollama's native local API uses /api/chat and returns message.content.
            // Cloud providers continue using the OpenAI Chat Completions contract.
            var payload = new JObject
            {
                ["model"] = provider.Model,
                ["messages"] = messages,
                ["stream"] = isOllama && tokenProgress != null
            };
            if (!isOllama) payload["temperature"] = 0.2;
            // num_ctx: mặc định của Ollama có thể nhỏ hơn prompt + tài liệu, phần dư bị cắt âm thầm.
            else payload["options"] = new JObject
            {
                ["temperature"] = 0.1,
                ["num_ctx"] = 8192,
                ["num_predict"] = 700
            };

            string endpoint = provider.Endpoint;
            if (isOllama && !endpoint.EndsWith("/api/chat", StringComparison.OrdinalIgnoreCase) &&
                !endpoint.EndsWith("/v1/chat/completions", StringComparison.OrdinalIgnoreCase))
                endpoint += "/api/chat";
            if (!string.IsNullOrWhiteSpace(provider.ApiVersion))
            {
                string separator = endpoint.Contains("?") ? "&" : "?";
                endpoint += separator + "api-version=" + Uri.EscapeDataString(provider.ApiVersion);
            }

            using (var request = new HttpRequestMessage(HttpMethod.Post, endpoint))
            {
                request.Content = new StringContent(payload.ToString(), Encoding.UTF8, "application/json");
                if (provider.Name == "AzureOpenAI")
                    request.Headers.TryAddWithoutValidation("api-key", provider.ApiKey);
                else if (provider.RequiresApiKey)
                    request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", provider.ApiKey);

                HttpCompletionOption completion = isOllama && tokenProgress != null
                    ? HttpCompletionOption.ResponseHeadersRead : HttpCompletionOption.ResponseContentRead;
                using (HttpResponseMessage response = await Client.SendAsync(request, completion, cancellationToken).ConfigureAwait(false))
                {
                    if (!response.IsSuccessStatusCode)
                    {
                        string errorBody = await response.Content.ReadAsStringAsync().ConfigureAwait(false);
                        throw new InvalidOperationException("HTTP " + (int)response.StatusCode + ": " + Limit(errorBody, 700));
                    }
                    if (isOllama && tokenProgress != null && endpoint.EndsWith("/api/chat", StringComparison.OrdinalIgnoreCase))
                        return await ReadOllamaStreamAsync(response, tokenProgress, cancellationToken).ConfigureAwait(false);

                    string body = await response.Content.ReadAsStringAsync().ConfigureAwait(false);
                    JObject result = JObject.Parse(body);
                    string answer = isOllama && endpoint.EndsWith("/api/chat", StringComparison.OrdinalIgnoreCase)
                        ? (string)result["message"]?["content"]
                        : (string)result["choices"]?[0]?["message"]?["content"];
                    if (string.IsNullOrWhiteSpace(answer))
                        throw new InvalidOperationException("Phản hồi AI không có nội dung hợp lệ.");
                    tokenProgress?.Report(answer.Trim());
                    return answer.Trim();
                }
            }
        }

        private static async Task<string> ReadOllamaStreamAsync(HttpResponseMessage response, IProgress<string> progress, CancellationToken cancellationToken)
        {
            var answer = new StringBuilder();
            using (var stream = await response.Content.ReadAsStreamAsync().ConfigureAwait(false))
            using (var reader = new System.IO.StreamReader(stream, Encoding.UTF8))
            {
                while (true)
                {
                    cancellationToken.ThrowIfCancellationRequested();
                    string line = await reader.ReadLineAsync(cancellationToken).ConfigureAwait(false);
                    if (line == null) break;
                    if (string.IsNullOrWhiteSpace(line)) continue;
                    JObject chunk;
                    try { chunk = JObject.Parse(line); }
                    catch (Exception ex) { throw new InvalidOperationException("Dữ liệu streaming từ Ollama không hợp lệ: " + ex.Message); }
                    string token = (string)chunk["message"]?["content"];
                    if (!string.IsNullOrEmpty(token))
                    {
                        answer.Append(token);
                        progress.Report(token);
                    }
                    if ((bool?)chunk["done"] == true) break;
                    if (chunk["error"] != null)
                        throw new InvalidOperationException((string)chunk["error"]);
                }
            }
            if (answer.Length == 0) throw new InvalidOperationException("Ollama kết thúc nhưng không trả nội dung.");
            return answer.ToString().Trim();
        }

        private static string Limit(string value, int max)
        {
            if (string.IsNullOrEmpty(value)) return string.Empty;
            return value.Length <= max ? value : value.Substring(0, max) + "...";
        }
    }
}
