
using System.Data;


namespace PCTP.Modules.NhapKho
{
    public interface INhapKhoDashboardRepository
    {
        int DemPhieuChoNhap();       // vNhapTP: SlDaNhap < SlSanXuat, chưa KetThucLot
        int DemDaNhapHomNay();       // SlotLot.CreatedDate >= hôm nay
        int DemLechDoiChieu();       // STOCKTP.SLCONLAI != SUM(SlotLot Active theo LOT)

        DataTable GetGridChoNhap();
        DataTable GetGridDaNhapHomNay();
        DataTable GetGridLechDoiChieu();
        // Canonical FG inventory dashboard reads (MES ledger only; no STOCKTP / SlotLot reconciliation).
        decimal GetMesAvailableQuantity();
        decimal GetMesReservedQuantity();
        DataTable GetGridMesInventory();
        DataTable GetMesInventoryByLocation();
        // Canonical component PART inventory for MES home widgets.
        decimal GetMesComponentAvailableQuantity();
        DataTable GetMesComponentInventoryByWarehouse();
        // Canonical component PART stock for role-scoped MES home widgets.
        decimal GetMesComponentAvailableQuantity();
        DataTable GetMesComponentInventoryByWarehouse();
        // ── THÊM cho Dashboard bar của MainStockSV ──
        int GetTongTonStockTp();
        int GetTongTonRackThat();
        int GetTongTonKhoTam();
        int GetTongTonRackThat(string areaCode);
        int GetTongTonKhoTam(string areaCode);
    }
}
