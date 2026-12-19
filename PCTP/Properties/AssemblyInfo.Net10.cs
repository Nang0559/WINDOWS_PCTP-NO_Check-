using System.Runtime.Versioning;

// PCTP.Net10 đặt GenerateAssemblyInfo=false nên SDK không tự phát [SupportedOSPlatform("windows")].
// Thiếu thuộc tính này, trình phân tích CA1416 coi mọi lời gọi WinForms/DevExpress là "reachable on all platforms".
// Chỉ dùng trong PCTP.Net10 (net10.0-windows); không thêm vào PCTP.csproj (.NET Framework 4.7.2).
[assembly: SupportedOSPlatform("windows")]
