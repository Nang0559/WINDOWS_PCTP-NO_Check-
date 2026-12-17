# PCTP AI Assistant (.NET 10)

PCTP AI is a local-first, provider-neutral assistant. It is advisory: it reads PCTP data with permission and site-scope checks and never posts stock or documents. The only write it triggers is refreshing its own forecast table (`MES.FVN_AiForecast`).

## Deployment decision

- Initial audience: 1–5 users.
- Default provider: Ollama running locally on each workstation.
- SharePoint / OneDrive retrieval: deferred to a later phase.
- Azure OpenAI and OpenAI: optional cloud providers, disabled unless cloud fallback is explicitly enabled.
- Microsoft 365 Copilot API / Copilot Studio: not required for this local-first phase. Office 365 E3 remains the existing productivity license; do not purchase Copilot add-ons solely for local Ollama inference.

## Local setup (Windows)

1. Install Ollama from https://ollama.com/download.
2. Open Ollama and download a model suitable for the workstation's RAM/VRAM. Example:
   ```powershell
   ollama pull qwen2.5:7b
   ollama list
   ```
3. In PCTP, open **PCTP AI Assistant → Cấu hình AI**.
4. Keep the endpoint as `http://127.0.0.1:11434`, click **Tải model**, select the installed model, then **Lưu cấu hình**.
5. Send a test question in the chat. The settings dialog can query Ollama's local `/api/tags` endpoint to verify connectivity and discover installed models.

Ollama's local API is available at `http://localhost:11434/api`; local requests do not require an API key. Ollama binds to loopback by default. Do not expose port 11434 to the company network unless a separate authenticated gateway and network controls are designed.

## Settings and privacy

- The endpoint and model selection are stored per Windows user under `%LOCALAPPDATA%\PCTP\AI\settings.bin`.
- The settings file is encrypted with Windows DPAPI CurrentUser. It is not a shared machine-wide configuration.
- Local chat requests go to the Ollama process on `127.0.0.1`. No API key is needed for local inference.
- Chat prompts and answers are not written to the audit file.
- Audit metadata only: UTC timestamp, signed-in PCTP username, provider status and success/failure, under `%ProgramData%\PCTP\Logs\ai-audit.log`.

## Optional cloud fallback (explicit opt-in)

Cloud fallback is intentionally OFF by default. A failed local request must not silently send a user's prompt to an external service.

To permit cloud fallback, an administrator must set:
- `PCTP_AI_ALLOW_CLOUD_FALLBACK=true`

Then configure one or both providers:
- Azure OpenAI: `PCTP_AI_AZURE_ENDPOINT`, `PCTP_AI_AZURE_API_KEY`, `PCTP_AI_AZURE_DEPLOYMENT`, optional `PCTP_AI_AZURE_API_VERSION`.
- OpenAI: `PCTP_AI_OPENAI_ENDPOINT`, `PCTP_AI_OPENAI_API_KEY`, `PCTP_AI_OPENAI_MODEL`.

Cloud providers are attempted only after local Ollama and only when the explicit opt-in is enabled. Cloud requests send the chat context to the configured provider. Use the organization's approved secret-management method; never commit keys or place them in App.config, database config, SQL scripts, or logs.

## Safety boundary and current limitations

- Data checks, statistics, BOM, delivery, LOT timeline and forecasts query SQL Server; they require the matching PCTP permission.
- Consumption forecasting needs migrations 339, 340 and 364, plus the optional SQL Agent job. Demand sources are listed in `MES.FVN_AiDemandReference`.
- Reversed transactions are excluded only when `ReversalOfTransactionId` is filled; current posting code does not fill it.
- Dismissed warnings are stored per Windows/PCTP user; accepted quantity thresholds expire after 90 days.
- The assistant cannot post receipts/issues, consume BOM, allocate FIFO, move stock, confirm production, or create deliveries.
- The chat retains only a bounded recent conversation context in memory for the current form session. It is not persisted as a conversation transcript.
- Ollama responses use native NDJSON streaming: PCTP appends each generated text chunk to the chat as it arrives instead of waiting for the full answer. Optional cloud providers still use the current non-streaming completion path.
- The system prompt includes a source-derived capability registry based on the .NET 10 project compile list. It describes code areas but does not claim every function is enabled in every deployment.
- Local knowledge retrieval searches up to 300 Markdown/TXT text documents, ranks matching terms, and injects up to four excerpts (maximum 9,000 characters) into the system context. Knowledge documents are stored per Windows user under `%LOCALAPPDATA%\\PCTP\\AI\\Knowledge`.
- In PCTP AI Assistant, use **Quản trị kiến thức** to import and remove documents, or **Tài liệu AI** to open the folder. Markdown/TXT files are indexed directly. PDF, DOC and DOCX files are converted to UTF-8 TXT for retrieval; the original source file is not modified. Scanned/image-only PDFs need OCR before import. The manager currently operates on the current Windows user's local Knowledge folder; it is not yet a centrally shared company library or a role-managed administration service. The assistant must not infer exact menu names or live transaction status if those are not documented.
- Free-form chat answers are not live operational facts unless they come from one of the data commands above.
- Do not paste passwords, API keys, personal data, customer-confidential records, or restricted information into AI chat.

## Knowledge document authoring guidance

Use one Markdown or TXT file per workflow, with clear headings such as purpose, prerequisites, required inputs, menu path (only if verified), steps, validation rules, common errors, and escalation contact. Mark each document with its applicable PCTP version and effective date. Remove obsolete instructions when the workflow changes. Avoid including passwords, API keys, personal data, customer-confidential records, or database extracts.

The current retrieval is lightweight keyword ranking, not a vector database or semantic embedding index. It does not yet parse PDF/Word files directly; convert approved content to UTF-8 Markdown/TXT before adding it.

## Later phases

1. Add read-only, user/site-scoped PCTP query services for inventory, PO and production plans.
2. Add BOM demand, shortage, LOT genealogy, delivery-impact and quality analysis.
3. Add SharePoint / OneDrive document retrieval with Microsoft Entra ID and delegated user permissions.
4. Evaluate Microsoft 365 Copilot APIs only when the tenant license and business requirement justify it.

Every later stage requires explicit authorization, data minimization, audit review and QC coverage before exposing operational data to an external provider.
