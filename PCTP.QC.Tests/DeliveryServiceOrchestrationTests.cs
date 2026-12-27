using System;
using System.IO;
using Xunit;

namespace PCTP.QC.Tests;

/// <summary>
/// Source-contract regression guards for delivery-service FIFO orchestration.
/// These complement, but do not replace, SQL Server and WinForms end-to-end tests.
/// </summary>
public sealed class DeliveryServiceOrchestrationTests
{
    private static string Source()
    {
        var path = Path.Combine(AppContext.BaseDirectory, "PhieuKhoService.source.cs");
        Assert.True(File.Exists(path), "Linked PhieuKhoService source fixture missing: " + path);
        return File.ReadAllText(path).Replace("\r\n", "\n").Replace("\r", "\n");
    }

    [Fact]
    public void Delivery_FifoMustBeEvaluatedBeforeAnyStockUpdateRoute()
    {
        var source = Source();
        // Đường trừ tồn duy nhất là MES: không còn route legacy, không tự cho phép ngoại lệ FIFO.
        Assert.DoesNotContain("_phieuRepo.CapNhapKho(", source);
        Assert.DoesNotContain("_phieuRepo.CapNhapKhoHTN(", source);
        Assert.Contains("deliveryKind, _cfg.CustomerNo, qrStream, session.ActorCode);", source);
        Assert.Contains("bool allowFifoException = false", Read("PhieuKhoRepository.source.cs"));

        // Chốt FIFO nằm trong SP và phải chạy trước lần ghi đầu tiên.
        var sql = Read("119_MES_DeliveryConfirmStock.source.sql");
        var gate = sql.IndexOf("IF @AllowFifoException=0 AND EXISTS", StringComparison.Ordinal);
        var ledger = sql.IndexOf("INSERT #Led EXEC", StringComparison.Ordinal);
        var delivery = sql.IndexOf("MERGE dbo.FVN_LUUPHIEUGIAOHANG", StringComparison.Ordinal);
        Assert.True(gate >= 0 && ledger > gate && delivery > gate, "FIFO gate must precede every stock write.");
    }

    private static string Read(string file) => File.ReadAllText(Path.Combine(AppContext.BaseDirectory, file));

    [Fact]
    public void Delivery_FifoDecisionMustFailClosedAndReevaluateAfterRelease()
    {
        var source = Source();
        var synchronousPublish = source.IndexOf("_bus.PublishSynchronous(confirmation)", StringComparison.Ordinal);
        var decision = source.IndexOf("if (!confirmation.IsCompleted || !confirmation.WaitForDecision())", StringComparison.Ordinal);
        var release = source.IndexOf("_phieuRepo.ReleaseFifoViolations", StringComparison.Ordinal);
        var reevaluation = source.IndexOf("remainingViolations", release, StringComparison.Ordinal);
        var stockUpdate = source.IndexOf("_phieuRepo.CapNhapKho(", StringComparison.Ordinal);

        Assert.True(synchronousPublish >= 0 && decision > synchronousPublish &&
                    release > decision && reevaluation > release && stockUpdate > reevaluation,
            "FIFO release must require a completed positive decision, release only after approval, re-evaluate, then allow stock update.");
        Assert.Contains("if (remainingViolations.Count > 0)", source);
        Assert.Contains("if (!confirmation.IsCompleted || !confirmation.WaitForDecision())", source);
    }

    [Fact]
    public void Delivery_MustNotPublishStockUpdatedEventBeforeRepositoryReturns()
    {
        var source = Source();
        var confirm = source.IndexOf("DeliveryStockCommandResult result = _phieuRepo.ConfirmStockMes(", StringComparison.Ordinal);
        var reject = source.IndexOf("if (result == null || !result.Success)", StringComparison.Ordinal);
        var publish = source.IndexOf("_bus.Publish(new KhoUpdatedEvent(result.CommittedQuantity", StringComparison.Ordinal);

        Assert.True(confirm >= 0 && reject > confirm && publish > reject,
            "Stock-updated notification must be published only after a successful MES confirmation.");
    }
}
