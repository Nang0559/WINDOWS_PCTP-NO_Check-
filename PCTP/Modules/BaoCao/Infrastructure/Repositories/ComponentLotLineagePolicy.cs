namespace PCTP.Modules.BaoCao.Infrastructure.Repositories
{
    /// <summary>Pure rules shared by component LOT reconciliation and its timeline.</summary>
    public static class ComponentLotLineagePolicy
    {
        public const string Exact = "EXACT";
        public const string TicketLevelAmbiguous = "TICKET_LEVEL_AMBIGUOUS";
        public const string Unlinked = "UNLINKED";

        /// <summary>
        /// Ticket-level association is exact only when one side has exactly one LOT.
        /// This does not create per-LOT edges when the other side contains several LOTs.
        /// </summary>
        public static string ReplacementConfidence(int originalLotCount, int replacementLotCount)
        {
            if (originalLotCount <= 0 || replacementLotCount <= 0) return Unlinked;
            return originalLotCount == 1 || replacementLotCount == 1
                ? Exact
                : TicketLevelAmbiguous;
        }

        /// <summary>Attach a consumed-NG fact only to the exact production LOT it references.</summary>
        public static bool ShouldAttachConsumedNg(long? affectedParentMaterialLotId, long expectedParentMaterialLotId)
        {
            return affectedParentMaterialLotId.HasValue
                && expectedParentMaterialLotId > 0
                && affectedParentMaterialLotId.Value == expectedParentMaterialLotId;
        }
    }
}
