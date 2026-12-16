# .NET 10 Migration — Current Blockers and Validation

## Implemented in this branch

- Added `PCTP/PCTP.Net10.csproj`, an SDK-style WinForms/WPF project targeting `net10.0-windows`.
- The new project reuses the **938 explicit Compile items** and **39 EmbeddedResource items** from the legacy project manifest. This avoids compiling files that the old project intentionally excluded and preserves designer/resource pairings.
- Preserved the application entry point, root namespace, assembly identity, icon, and explicit `PCTP.Database.config` output copy.
- Added DevExpress 25.2.4 package references for WinForms design support, Reporting, Spreadsheet, Scheduler, Charts, Map and Diagram.
- Kept `PCTP/PCTP.csproj` targeting .NET Framework 4.7.2 as a rollback project.
- Scoped the old framework/C# 7.3 build guard to the legacy project and separated the .NET 10 intermediate output directory.
- Added a Windows GitHub Actions build workflow for the new project.

## Must be resolved before declaring the migration complete

### 1. Build and package restore

The new project has not yet been built on a Windows machine with the .NET 10 SDK and the licensed DevExpress 25.2.4 package feed. A green build is a required gate, not an assumption. DevExpress NuGet credentials must be configured in the developer/CI environment; do not commit a feed token or license key.

### 2. Framework-only APIs and legacy dependencies

The old project has direct references to APIs/packages that do not belong in a .NET 10 WinForms application without replacement or proof that they are unused:

- `System.Data.OracleClient`
- `System.Runtime.Remoting`
- `System.Runtime.Serialization.Formatters.Soap`
- `System.Web.Mvc`, `System.Web.Razor`, `System.Web.WebPages`, `Microsoft.Web.Infrastructure`
- `System.Deployment` (ClickOnce)
- `System.Design` and legacy design-time/charting references
- WPF assemblies and WebView2 WPF references (WPF is enabled in the new project; validate each actual use)

Do not add these old framework DLL references to the .NET 10 project merely to suppress compiler errors. Audit actual usages and replace only the required functionality. In particular, replace SOAP formatter/remoting usage with supported serialization/IPC, replace Oracle legacy provider references with ODP.NET Managed/Core, and isolate any ASP.NET MVC/Razor code if it is not part of the desktop runtime.

### 3. Configuration

The existing `App.config` includes .NET Framework startup declarations, binding redirects, Entity Framework provider declarations and an Oracle provider section. .NET 10 does not use .NET Framework binding redirects. Validate configuration loading under `System.Configuration.ConfigurationManager`, connection-string externalization, EF6 provider registration, Oracle provider registration and the DevExpress XPO connection alias before runtime sign-off.

### 4. Deployment and updates

The old project uses ClickOnce with UNC publishing, required foreground updates, a desktop shortcut and a minimum required version. The new project deliberately does not claim deployment parity. Implement and test a modern Windows installer/updater that preserves the required update and rollback behavior before production cutover.

### 5. Business regression

No business SQL or warehouse behavior was intentionally changed. Run regression for:
- manual BOM and IFS BOM consumption/where-used;
- component receiving, issue/return and stock ledger;
- FG receiving and production output;
- LOT genealogy, QR scans and label printing;
- customer delivery and delivery quantity/package calculations;
- SQL Server and Oracle/IFS integration;
- DevExpress reports, grids, scheduler, spreadsheet, charts and maps.

## Local Windows validation

From the repository root, in a Visual Studio Developer PowerShell with .NET 10 SDK and DevExpress 25.2.4 feed configured:

```powershell
dotnet restore .\PCTP\PCTP.Net10.csproj
dotnet build .\PCTP\PCTP.Net10.csproj -c Debug --no-restore
dotnet build .\PCTP\PCTP.Net10.csproj -c Release --no-restore
```

Capture the complete first build output. Resolve compiler errors by category; do not weaken the legacy project guard or remove source/resource items to force a superficial build.
