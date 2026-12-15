using System;

namespace PCTP.Modules.NhapKho.Repository
{
    /// <summary>
    /// Chống nhập trùng tem TỔNG. Thay thế logic Case cũ dựa trên bảng NHAP_TP_HIS.
    /// Nguồn sự thật: SlotLot.QrData (tồn hiện tại, kiểm tra qua IPhieuTrackingRepository.ExistsQrData)
    /// + StockHistory(ActionType='IMPORT').QrData (nhật ký bất biến, còn nguyên khi hàng đã xuất khỏi SlotLot).
    /// </summary>
    public interface IStockTpImportGuardRepository
    {
        /// <summary>
        /// Tem này đã từng được nhập (ghi trong StockHistory) hay chưa — kể cả khi dòng SlotLot đã bị xoá do xuất hết.
        /// </summary>
        bool ExistsImportedInHistory(string itemCode, string qrData);

        /// <summary>
        /// Tem tổng đã được ghi nhận nhập trên MES ledger (PROD_RECEIPT / NHAP_TP) theo khoá tham chiếu
        /// MaPhieu:SoPhieuTong chưa. Bền hơn SlotLot/StockHistory vì sổ cái là bất biến.
        /// </summary>
        bool ExistsReceiptInLedger(string receiveReferenceId);

        /// <summary>
        /// Khoá ứng dụng (sp_getapplock, owner = Transaction) theo QR để 2 máy quét cùng 1 tem
        /// bị xếp hàng; máy đến sau sẽ thấy dữ liệu đã commit khi kiểm tra trùng.
        /// BẮT BUỘC gọi sau IUnitOfWork.Begin() và TRƯỚC khi kiểm tra trùng.
        /// </summary>
        void AcquireImportLock(string qrData);

        /// <summary>
        /// Serializes receiving updates for the same LOT so cumulative received quantity
        /// and completion status are calculated from the latest committed value.
        /// Must be called inside the receiving UnitOfWork, after the QR lock.
        /// </summary>
        void AcquireLotImportLock(string lotNo);
    }
}
