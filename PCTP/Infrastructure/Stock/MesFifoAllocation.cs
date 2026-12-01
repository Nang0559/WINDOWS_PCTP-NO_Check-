using System;

namespace PCTP.Infrastructure.Stock
{
    /// <summary>
    /// One planned pick row from the canonical MES FIFO allocator.
    /// PickQty is a preview quantity; it is not reserved until a movement is posted.
    /// </summary>
    public sealed class MesFifoAllocation
    {
        public string SiteCode { get; set; }
        public string PartNo { get; set; }
        public string LotNo { get; set; }
        public long MaterialLotId { get; set; }
        public string LocationNo { get; set; }
        public string StockState { get; set; }
        public DateTime FifoAtUtc { get; set; }
        public decimal AvailableQty { get; set; }
        public decimal LotAvailableQty { get; set; }
        public decimal LotPickQty { get; set; }
        public decimal PickQty { get; set; }
        public decimal RequestedQty { get; set; }
        public bool IsFullyAllocated { get; set; }
    }
}
