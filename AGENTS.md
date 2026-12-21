# Repository Guidelines

## Project Structure & Module Organization

- `PCTP/` contains the Windows Forms/WPF application. Business code is grouped under `Modules/`; shared domain, infrastructure, security, shell, resources, and workflow code live in their corresponding folders.
- `PCTP.QC.Tests/` contains xUnit tests. `PCTP.QC.SqlIntegration/`, `PCTP.QC.TestRunner/`, and `PCTP.QC.UI/` provide integration and UI validation tools.
- `SQL/FVN_PCTP/` is the organized SQL workspace. `05_MES/Migrations/` contains ordered migrations; `LegacyCandidates/`, `Diagnostics/`, and `90_Archive/` are not deployment steps. Read its README and migration guidance before SQL work.
- The main app project disables default compile items. Add each new source/resource file explicitly to `PCTP/PCTP.Net10.csproj`.

## Build, Test, and Development Commands

Run from the repository root with the .NET 10 SDK on Windows:

```powershell
dotnet build .\PCTP\PCTP.Net10.csproj -c Release
dotnet test .\PCTP.QC.Tests\PCTP.QC.Tests.csproj -c Release
```

The first builds the Windows desktop application; the second runs the xUnit suite. SQL integration requires an explicitly configured isolated test target and runtime credentials; follow `PCTP.QC.SqlIntegration/README.md`. Never point validation at production.

## Coding Style & Naming Conventions

Use four spaces for C# indentation, braces on separate lines, and existing project conventions. Use PascalCase for public types and members, camelCase for locals and parameters, and descriptive names consistent with neighboring Vietnamese or English module code. Keep business rules in the owning module/service, and route stock writes through the established KhoCore command and transaction boundaries. Preserve SQL Server 2016 compatibility in `FVN_PCTP` migrations; make migrations idempotent and document prerequisites, transaction behavior, and rollback notes.

## Testing Guidelines

Add or update focused xUnit tests in `PCTP.QC.Tests/` for behavior changes. Use isolated SQL fixtures and the documented QC harness for database-dependent behavior; do not claim runtime coverage from source-only checks. UI journeys and scripts are under `PCTP.QC.UI/`.

## Commit & Pull Request Guidelines

Recent history includes Conventional Commit forms such as `test(mes): ...`, `docs(mes): ...`, and `fix(mes): ...`; use `type(scope): concise summary`. Pull requests should describe the user-visible or schema impact, list validation commands and results, link related work where available, and include screenshots for UI changes. Call out migration order and deployment prerequisites for SQL changes.

## Security & Configuration

Do not commit credentials, connection strings containing secrets, or production data. Keep local configuration in the documented example/runtime setup. Treat SQL scripts as environment-specific changes and review their target, prerequisites, and safety checks before execution.
