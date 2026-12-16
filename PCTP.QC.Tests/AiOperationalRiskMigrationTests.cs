using System;
using System.IO;
using System.Text.RegularExpressions;
using Xunit;

namespace PCTP.QC.Tests
{
    public sealed class AiOperationalRiskMigrationTests
    {
        private static string Read(string file)
        {
            string path = Path.Combine(AppContext.BaseDirectory, file);
            Assert.True(File.Exists(path), file + " must be copied to test output.");
            return File.ReadAllText(path);
        }

        [Fact]
        public void Delivery_lateness_uses_confirmed_close_timestamp_against_due_timestamp()
        {
            string sql = Read("344_MES_AiOperationalRiskOutcomeScoring.sql");
            Assert.Contains("s.ClosedAtUtc>l.DueAt", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("MES.FVN_DeliverySession.ClosedAtUtc vs FVN_DeliverySessionLine.DueAt", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("p.PredictedAtUtc<l.DueAt", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("s.SessionStatus NOT IN('CANCELLED')", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Ng_negative_outcome_requires_completed_order_and_actual_lot_data()
        {
            string sql = Read("345_MES_AiNgAndInboundRiskScoring.sql");
            Assert.Contains("o.WorkflowStatusCode>=40", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("COALESCE(l.FinalNgQty,l.NgQty)", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("a.NgQty>0 THEN 1 ELSE 0", sql, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("SampleLots>=5", sql, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Inbound_reversal_is_linked_by_original_transaction_id()
        {
            string sql344 = Read("344_MES_AiOperationalRiskOutcomeScoring.sql");
            string sql345 = Read("345_MES_AiNgAndInboundRiskScoring.sql");
            Assert.Contains("x.ReversalOfTransactionId=t.InventoryTransactionId", sql344, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("r.ReversalOfTransactionId=f.InventoryTransactionId", sql345, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("p.PredictedAtUtc<COALESCE(o.ReversalAtUtc", sql344, StringComparison.OrdinalIgnoreCase);
            Assert.Contains("@InboundMatureDays", sql344, StringComparison.OrdinalIgnoreCase);
        }

        [Fact]
        public void Vietnamese_question_bank_contains_exactly_forty_scenarios()
        {
            string text = Read("AI_QuestionBank_40_VN.md");
            Assert.Equal(40, Regex.Matches(text, @"\| Q\d{2} \|").Count);
        }
    }
}
