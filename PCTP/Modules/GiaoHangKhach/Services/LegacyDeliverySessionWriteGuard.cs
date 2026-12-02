using System;
using PCTP.Modules.GiaoHangKhach.Models;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Runtime safety boundary shared by legacy delivery writers.
    /// SQL remains the authoritative cross-machine fence; this guard provides
    /// immediate service-layer feedback for a session loaded in this process.
    /// </summary>
    public static class LegacyDeliverySessionWriteGuard
    {
        public static void DemandAllowed(DeliverySessionContext session, string operation)
        {
            if (session == null) return;
            string name = string.IsNullOrWhiteSpace(operation) ? "Legacy delivery write" : operation.Trim();
            throw new InvalidOperationException(
                name + " bị chặn: đơn đang gắn MES Delivery Session " +
                session.DeliverySessionId.ToString("D") +
                ". Hãy thực hiện scan/preflight/confirm qua MES Delivery Session.");
        }
    }
}
