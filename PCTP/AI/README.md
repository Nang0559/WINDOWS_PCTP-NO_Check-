# PCTP AI Assistant (.NET 10)

The first AI integration slice adds a provider-neutral, advisory-only chat entry to the PCTP shell.

## Supported provider contract

The router uses the OpenAI Chat Completions-compatible HTTP contract. Configure one or more providers; the router tries them in this order and falls back to the next configured provider on request failure:

1. Azure OpenAI
2. OpenAI
3. Ollama (local)

All endpoint values must be full chat-completions URLs. No provider SDK or additional NuGet package is required.

## Windows environment configuration

Set only the providers you intend to use. Restart PCTP after changing environment variables.

### Azure OpenAI
- `PCTP_AI_AZURE_ENDPOINT`: full deployment chat-completions URL, for example `https://YOUR-RESOURCE.openai.azure.com/openai/deployments/YOUR-DEPLOYMENT/chat/completions`
- `PCTP_AI_AZURE_API_KEY`: Azure API key
- `PCTP_AI_AZURE_DEPLOYMENT`: deployment/model identifier sent in the request body
- `PCTP_AI_AZURE_API_VERSION`: API version, for example the version approved for your Azure resource

### OpenAI
- `PCTP_AI_OPENAI_ENDPOINT`: `https://api.openai.com/v1/chat/completions`
- `PCTP_AI_OPENAI_API_KEY`: API key
- `PCTP_AI_OPENAI_MODEL`: model identifier enabled for your account

### Ollama
- `PCTP_AI_OLLAMA_ENDPOINT`: local OpenAI-compatible endpoint, commonly `http://localhost:11434/v1/chat/completions`
- `PCTP_AI_OLLAMA_MODEL`: locally installed model name

Example (PowerShell, current user; replace all placeholders with approved values):

```powershell
[Environment]::SetEnvironmentVariable("PCTP_AI_OPENAI_ENDPOINT", "https://api.openai.com/v1/chat/completions", "User")
[Environment]::SetEnvironmentVariable("PCTP_AI_OPENAI_API_KEY", "<your-key>", "User")
[Environment]::SetEnvironmentVariable("PCTP_AI_OPENAI_MODEL", "<enabled-model>", "User")
```

Environment variables are not encrypted secrets storage. For managed deployments, inject keys through the organization's approved secret-management mechanism and restrict access to the Windows account that runs PCTP. Never commit keys or place them in App.config, PCTP.Database.config, SQL scripts, or logs.

## Safety boundary

- The assistant has no SQL connection, database repository, business-service command, or write tool.
- It cannot post receipts/issues, consume BOM, allocate FIFO, move stock, confirm production, or create deliveries.
- Prompts and answers are not written to the audit file. Only timestamp, signed-in username, configured provider names, and success/failure metadata are recorded under `%ProgramData%\PCTP\Logs\ai-audit.log`.
- Do not paste passwords, API keys, personal data, customer-confidential records, or other restricted information into the assistant.
- Cloud providers receive the text entered by the user. Use Ollama for local-only inference where required by company policy.

## Current scope and next integration stages

This is the connectivity/UI foundation only. It does not yet retrieve live PCTP/MES data and must not be presented as a live inventory, shortage, quality, or genealogy query tool.

Next stages, each behind read-only, user/site-scoped query services:
1. Inventory, PO and production-plan context.
2. BOM component-demand and shortage analysis.
3. LOT genealogy and delivery impact summaries.
4. Quality/defect trend and anomaly analysis.
5. Document retrieval (RAG) and dashboard insights.

Each stage requires explicit authorization, data minimization, audit review, and QC coverage before exposing operational data to an external provider.
