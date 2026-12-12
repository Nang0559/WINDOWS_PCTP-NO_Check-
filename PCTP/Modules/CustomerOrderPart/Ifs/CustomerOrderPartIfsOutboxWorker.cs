using System;
using System.Collections.Generic;
using System.Threading;

namespace PCTP.Modules.CustomerOrderPart.Ifs
{
    public sealed class IfsMoveEvent
    {
        public long OutboxId;
        public Guid EventUid;
        public string EventKey = string.Empty;
        public long InventoryTransactionId;
        public string SiteCode = string.Empty;
        public string PartNo = string.Empty;
        public string LotNo = string.Empty;
        public decimal Quantity;
        public string UomCode = string.Empty;
        public string FromLocationNo = string.Empty;
        public string ToLocationNo = string.Empty;
        public int AttemptCount;
        public Guid LeaseToken;
    }

    public sealed class IfsMoveResult
    {
        public bool Success;
        public bool Retryable;
        public string ExternalTransactionId;
        public string Error;
        public static IfsMoveResult Ok(string externalId) { return new IfsMoveResult { Success = true, ExternalTransactionId = externalId }; }
        public static IfsMoveResult Fail(string error, bool retryable) { return new IfsMoveResult { Success = false, Retryable = retryable, Error = error }; }
    }

    /// <summary>Gửi một MOVE sang IFS. Phải idempotent theo <see cref="IfsMoveEvent.EventKey"/>.</summary>
    public interface IIfsMoveClient { IfsMoveResult Move(IfsMoveEvent evt); }

    /// <summary>Cổng vào outbox (SQL). Tách interface để worker kiểm thử được mà không cần SQL Server.</summary>
    public interface IIfsMoveOutbox
    {
        IList<IfsMoveEvent> Claim(int batchSize, Guid leaseToken);
        void Acknowledge(long outboxId, Guid leaseToken, string externalTransactionId);
        void Fail(long outboxId, Guid leaseToken, string error, bool retryable);
    }

    /// <summary>
    /// Worker: claim (lease 5 phút) → gọi IFS → Acknowledge hoặc Fail. Không tự ý quyết định "đã gửi" khi không có
    /// mã giao dịch IFS (client phải trả ExternalTransactionId, nếu không thì sự kiện bị đánh DEAD để người kiểm tra).
    /// Một event lỗi không chặn các event còn lại. Ngoại lệ không lường trước được tính là retryable.
    /// </summary>
    public sealed class CustomerOrderPartIfsOutboxWorker
    {
        private readonly IIfsMoveOutbox _outbox;
        private readonly IIfsMoveClient _client;
        private readonly Action<string> _log;

        public CustomerOrderPartIfsOutboxWorker(IIfsMoveOutbox outbox, IIfsMoveClient client, Action<string> log = null)
        {
            if (outbox == null) throw new ArgumentNullException("outbox");
            if (client == null) throw new ArgumentNullException("client");
            _outbox = outbox; _client = client; _log = log ?? (s => { });
        }

        /// <returns>Số event đã xử lý (ack + fail).</returns>
        public int RunOnce(int batchSize = 20)
        {
            Guid lease = Guid.NewGuid();
            IList<IfsMoveEvent> batch = _outbox.Claim(batchSize, lease);
            int done = 0;
            foreach (IfsMoveEvent evt in batch)
            {
                IfsMoveResult result;
                try { result = _client.Move(evt); }
                catch (Exception ex) { result = IfsMoveResult.Fail(ex.GetType().Name + ": " + ex.Message, true); }
                if (result == null) result = IfsMoveResult.Fail("IFS client trả về null.", true);

                try
                {
                    if (result.Success && !string.IsNullOrWhiteSpace(result.ExternalTransactionId))
                    {
                        _outbox.Acknowledge(evt.OutboxId, evt.LeaseToken, result.ExternalTransactionId.Trim());
                        _log("ACK " + evt.EventKey + " -> " + result.ExternalTransactionId);
                    }
                    else if (result.Success)
                    {
                        _outbox.Fail(evt.OutboxId, evt.LeaseToken,
                            "IFS chấp nhận nhưng không trả mã giao dịch; kiểm tra trong IFS trước khi gửi lại.", false);
                        _log("DEAD(no id) " + evt.EventKey);
                    }
                    else
                    {
                        _outbox.Fail(evt.OutboxId, evt.LeaseToken, result.Error ?? "IFS lỗi không rõ.", result.Retryable);
                        _log("FAIL " + evt.EventKey + " retryable=" + result.Retryable + ": " + result.Error);
                    }
                    done++;
                }
                catch (Exception ex)
                {
                    // Lease hết hạn / mất kết nối SQL: event sẽ được claim lại sau khi lease hết hạn; IFS phải idempotent theo EventKey.
                    _log("OUTBOX-UPDATE-ERROR " + evt.EventKey + ": " + ex.Message);
                }
            }
            return done;
        }

        public void Run(CancellationToken token, TimeSpan idleDelay)
        {
            while (!token.IsCancellationRequested)
            {
                int n = 0;
                try { n = RunOnce(); }
                catch (Exception ex) { _log("CLAIM-ERROR " + ex.Message); }
                if (n == 0) token.WaitHandle.WaitOne(idleDelay);
            }
        }
    }
}
