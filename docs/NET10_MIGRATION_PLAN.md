# PCTP .NET 10 Migration

## Working baseline

- Source branch: `work/fg-receiving-warehouse-scope`
- Source commit at migration start: `fdd906326f5b1692eb397128fea371f4ffda7fe7`
- Migration branch: `feature/net10-migration-bom-refresh`
- Desktop target: `.NET 10 / net10.0-windows`
- UI stack: DevExpress WinForms **25.2**, repository references currently identify assembly version **25.2.4.0**.
- Main application remains a legacy, non-SDK WinForms project targeting .NET Framework 4.7.2 until the side-by-side .NET 10 project passes acceptance. Do not retarget the old project in place.

## Confirmed DevExpress compatibility

DevExpress documentation lists v25.2 as supporting .NET 10 WinForms. DevExpress support further identifies v25.2.3+ as the minimum build for .NET 10 support. The repository references are 25.2.4.0, so the migration baseline is compatible; keep the DevExpress version fixed at 25.2.4 during the first migration pass.

For the SDK-style .NET WinForms project, use `Microsoft.NET.Sdk`, `TargetFramework=net10.0-windows`, and `UseWindowsForms=true`. Use the DevExpress unified WinForms NuGet package with design-time support (`DevExpress.Win` / `DevExpress.Win.Design`) at the matching 25.2.4 release where available through the licensed DevExpress/NuGet feed. Do not commit license credentials, feed tokens, or license keys.

## Baseline inventory and migration risks

The current `PCTP/PCTP.csproj` is an old-style MSBuild project with explicit Compile/EmbeddedResource/Reference items and ClickOnce publishing configuration. It is not safe to change only `TargetFrameworkVersion`.

Observed dependencies and framework coupling include:

- DevExpress WinForms, Reports, Spreadsheet, Scheduler, Charts, Grid, TreeList, Ribbon/Bars and related assemblies at 25.2.4.0.
- Entity Framework 6.6.0-preview1-final (legacy direct assembly references).
- EPPlus 8.7.0 and supporting assemblies.
- Oracle.ManagedDataAccess 23.26.301, currently referenced from a `net472` asset path.
- Microsoft WebView2 1.0.4255-prerelease, including Core/WinForms/WPF references.
- ASP.NET MVC 5 / Razor / WebPages assemblies referenced by the desktop project.
- Legacy framework references including System.Data.OracleClient, System.Runtime.Remoting, System.Deployment, System.Web and WPF assemblies.
- ClickOnce signing, manifest certificate thumbprint, UNC publish path, update policy and bootstrapper settings.
- `PCTP/Directory.Build.props` and `PCTP/Directory.Build.targets` deliberately pin C# 7.3 and enforce the .NET Framework 4.7.2 baseline.

The dependency list must be classified by actual source usage before replacing packages or removing references. In particular, framework-only APIs and ASP.NET MVC references need source-level investigation; do not blindly carry obsolete references into the new target.

## Migration safety rules

1. Preserve the latest BOM/manual-structure updates from the source commit above.
2. Do not modify SQL schema, stored procedures, warehouse rules, BOM calculations, inventory movements, delivery logic, LOT genealogy, QR handling, IFS synchronization, or business behavior as part of framework conversion.
3. Keep the existing .NET Framework project buildable as the fallback until the new .NET 10 application passes the full acceptance suite.
4. Preserve WinForms forms, Designer files, .resx resources, startup behavior, DevExpress controls, report layouts, grid layouts, images, icons and localization resources.
5. Do not upgrade DevExpress beyond 25.2.4 in the same change set. Do not replace DevExpress with another UI library.
6. Replace ClickOnce only after documenting current install/update behavior and selecting an equivalent deployment/update approach. Do not silently drop mandatory update behavior.
7. Keep secrets and DevExpress feed credentials out of source control.

## Execution phases

### Phase 0 — Baseline and guardrails

- [x] Create migration branch from the latest updated BOM branch head.
- [x] Confirm DevExpress 25.2 / .NET 10 compatibility against vendor documentation.
- [x] Inventory legacy project format, framework references, package references and deployment settings.
- [ ] Capture a reproducible Windows build/test baseline for the source branch.

### Phase 1 — Side-by-side SDK project

- Create a separate SDK-style WinForms project targeting `net10.0-windows`; do not overwrite the old project.
- Migrate source/resource inclusion and application metadata in controlled groups.
- Add the DevExpress 25.2.4 package references using the licensed feed configuration on the build machine.
- Resolve compile blockers one category at a time: framework-only APIs, package assets, WPF interop, WebView2, Oracle, Excel, EF6, and ASP.NET MVC dependencies.
- Keep designer/resource metadata and verify representative forms in Visual Studio.

### Phase 2 — Runtime and integration validation

- Build Debug and Release on Windows with the .NET 10 SDK and licensed DevExpress assemblies.
- Run existing QC and SQL integration suites.
- Smoke-test startup, authentication/configuration, SQL Server, IFS/Oracle connectivity, WebView2, Excel import/export, QR/barcode, printing and DevExpress reports.
- Run regression scenarios for component receiving, BOM/manual BOM, FG receiving, warehouse movements, LOT traceability and customer delivery.

### Phase 3 — Deployment cutover

- Implement and test a modern Windows deployment/update mechanism equivalent to the current ClickOnce/UNC update requirements.
- Pilot on a test workstation before production rollout.
- Keep rollback to the previous .NET Framework release until the pilot is accepted.

## Acceptance gate

The migration is not complete merely because the project compiles. Completion requires:
- zero unintended changes to business logic and SQL behavior;
- all forms/resources/designer files load and render;
- Debug and Release builds pass on Windows;
- automated QC/SQL tests pass;
- critical warehouse, BOM, FG receiving, LOT, QR, IFS and delivery scenarios pass;
- deployment, update and rollback are demonstrated on a clean workstation.
