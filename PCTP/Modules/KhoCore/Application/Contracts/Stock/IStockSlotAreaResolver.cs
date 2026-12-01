namespace PCTP.Modules.KhoCore.Application.Contracts.Stock
{
    /// <summary>
    /// Xác định khu vực (PART / WIP / FG) của một Slot theo cấu trúc Site → Area → Warehouse → Rack (migration 127).
    /// Tách khỏi <see cref="IStockSlotRepository"/> để các adapter/fake hiện có không phải đổi.
    /// Trả về null khi Slot không tồn tại hoặc Kho chưa gán khu vực (AreaCode NULL). Người gọi coi null là LỖI cấu hình và chặn
    /// (StockMovementService.DemandSlotScope); không còn bỏ qua kiểm tra Area.
    /// Kho A0 (KHO_AO_*) luôn thuộc đúng khu vực của nó.
    /// </summary>
    public interface IStockSlotAreaResolver
    {
        string GetAreaCodeBySlotId(int slotId);
    }
}
