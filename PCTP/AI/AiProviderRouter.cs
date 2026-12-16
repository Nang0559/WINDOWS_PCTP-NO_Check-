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
                    return "Chưa cấu hình nhà cung cấp. Hãy khai báo biến môi trường PCTP_AI_*.";
                return "Hybrid sẵn sàng: " + string.Join(", ", System.Linq.Enumerable.Select(_providers, p => p.Name));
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

        public async Task<string> AskAsync(IReadOnlyList<AiChatMessage> history, CancellationToken cancellationToken)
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
                    return await SendAsync(provider, history, cancellationToken).ConfigureAwait(false);
                }
                catch (OperationCanceledException) { throw; }
                catch (Exception ex)
                {
                    errors.Add(provider.Name + ": " + ex.Message);
                }
            }
            throw new InvalidOperationException("Không có nhà cung cấp AI nào phản hồi thành công. " + string.Join(" | ", errors));
        }

        private static async Task<string> SendAsync(AiProviderOptions provider, IReadOnlyList<AiChatMessage> history, CancellationToken cancellationToken)
        {
            var system = "Bạn là PCTP AI Assistant, trợ lý phân tích cho hệ thống sản xuất, kho, BOM, FIFO, LOT, chất lượng và giao hàng. " +
                "Trả lời bằng tiếng Việt rõ ràng, nêu giả định và dữ liệu còn thiếu. Chỉ phân tích và đề xuất (advisory). " +
                "Không khẳng định đã thực hiện thao tác. Không hướng dẫn bỏ qua quy trình phê duyệt. " +
                "Không tự suy diễn số liệu PCTP khi chưa được cung cấp dữ liệu. Trong phiên bản này bạn chưa được cấp công cụ truy vấn dữ liệu trực tiếp.";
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
            bool isOllama = string.Equals(provider.Name, "Ollama", StringComparison.OrdinalIgnoreCase);
            var payload = new JObject
            {
                ["model"] = provider.Model,
                ["messages"] = messages,
                ["stream"] = false
            };
            if (!isOllama) payload["temperature"] = 0.2;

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

                using (HttpResponseMessage response = await Client.SendAsync(request, HttpCompletionOption.ResponseContentRead, cancellationToken).ConfigureAwait(false))
                {
                    string body = await response.Content.ReadAsStringAsync().ConfigureAwait(false);
                    if (!response.IsSuccessStatusCode)
                        throw new InvalidOperationException("HTTP " + (int)response.StatusCode + ": " + Limit(body, 700));
                    JObject result = JObject.Parse(body);
                    string answer = isOllama && endpoint.EndsWith("/api/chat", StringComparison.OrdinalIgnoreCase)
                        ? (string)result["message"]?["content"]
                        : (string)result["choices"]?[0]?["message"]?["content"];
                    if (string.IsNullOrWhiteSpace(answer))
                        throw new InvalidOperationException("Phản hồi AI không có nội dung hợp lệ.");
                    return answer.Trim();
                }
            }
        }

        private static string Limit(string value, int max)
        {
            if (string.IsNullOrEmpty(value)) return string.Empty;
            return value.Length <= max ? value : value.Substring(0, max) + "...";
        }
    }
}
