using System;
using System.Collections.Generic;

namespace PCTP.AI
{
    internal sealed class AiProviderOptions
    {
        public string Name { get; private set; }
        public string Endpoint { get; private set; }
        public string ApiKey { get; private set; }
        public string Model { get; private set; }
        public string ApiVersion { get; private set; }
        public bool RequiresApiKey { get; private set; }

        private AiProviderOptions(string name, string endpoint, string apiKey, string model, string apiVersion, bool requiresApiKey)
        {
            Name = name;
            Endpoint = endpoint;
            ApiKey = apiKey;
            Model = model;
            ApiVersion = apiVersion;
            RequiresApiKey = requiresApiKey;
        }

        public static IReadOnlyList<AiProviderOptions> LoadHybrid()
        {
            var providers = new List<AiProviderOptions>();
            Add(providers, "AzureOpenAI", "PCTP_AI_AZURE_ENDPOINT", "PCTP_AI_AZURE_API_KEY", "PCTP_AI_AZURE_DEPLOYMENT", "PCTP_AI_AZURE_API_VERSION", true);
            Add(providers, "OpenAI", "PCTP_AI_OPENAI_ENDPOINT", "PCTP_AI_OPENAI_API_KEY", "PCTP_AI_OPENAI_MODEL", null, true);
            Add(providers, "Ollama", "PCTP_AI_OLLAMA_ENDPOINT", null, "PCTP_AI_OLLAMA_MODEL", null, false);
            return providers.AsReadOnly();
        }

        private static void Add(List<AiProviderOptions> list, string name, string endpointVariable,
            string keyVariable, string modelVariable, string versionVariable, bool requiresKey)
        {
            string endpoint = Environment.GetEnvironmentVariable(endpointVariable);
            string model = Environment.GetEnvironmentVariable(modelVariable);
            string key = keyVariable == null ? null : Environment.GetEnvironmentVariable(keyVariable);
            string version = versionVariable == null ? null : Environment.GetEnvironmentVariable(versionVariable);
            if (string.IsNullOrWhiteSpace(endpoint) || string.IsNullOrWhiteSpace(model)) return;
            if (requiresKey && string.IsNullOrWhiteSpace(key)) return;
            if (!Uri.TryCreate(endpoint, UriKind.Absolute, out Uri uri) ||
                (uri.Scheme != Uri.UriSchemeHttps && !(name == "Ollama" && uri.Scheme == Uri.UriSchemeHttp)))
                return;
            list.Add(new AiProviderOptions(name, endpoint.Trim(), key, model.Trim(), version, requiresKey));
        }
    }
}
