using System.Data;
namespace PCTP.Modules.NhapKho.ComponentReceiving
{
    public interface IComponentSlotLookupRepository
    {
        DataTable GetActiveSlots(string siteCode);
        /// <summary>Slot PART cho màn nhận hàng: Slot sẵn sàng (có Location IFS) + Slot A0 của KHO_AO_PART luôn hiện, kèm cột IsReady.</summary>
        DataTable GetReceivingSlots(string siteCode);
    }
}