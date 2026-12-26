using PCTP.Modules.KhoVatLy.Application.Interfaces;
using PCTP.Modules.KhoVatLy.Kho.Models;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Fuction;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;


namespace PCTP.Shared.Services
{
    public sealed class PrintService : IPrintService
    {
        private readonly ISlotService _slotService;
        private readonly IWarehouseService _warehouseService;

        public PrintService(ISlotService slotService, IWarehouseService warehouseService)
        {
            _slotService = slotService ?? throw new ArgumentNullException(nameof(slotService));
            _warehouseService = warehouseService ?? throw new ArgumentNullException(nameof(warehouseService));
        }

        public PrintLotResult CreatePrintData(List<LotInfo> lots)
            => LotNoHelper.CreatePrintData(lots);

        public List<PXuatINModel> BuildExportPreview(
            int slotId,
            int slotNumber,
            int exportQty,
            string itemCode,
            string nguoiThucHien = "")
        {
            if (slotId <= 0)
                throw new ArgumentException("SlotId không hợp lệ.", nameof(slotId));
            if (exportQty <= 0)
                throw new ArgumentException("Số lượng xuất phải lớn hơn 0.", nameof(exportQty));

            var lots = _slotService.GetLots(slotId);
            int tongSoLuong = LotNoHelper.GetTotalQuantity(lots);

            if (exportQty > tongSoLuong)
                throw new InvalidOperationException("Số lượng xuất lớn hơn tồn kho.");

            // LOT tồn cũ: QR không đạt FVN v3 chỉ ghi log + cảnh báo, không chặn in, không đổi mã vạch.
            var lotQrLoi = new List<string>();
            for (int i = 0; i < lots.Count; i++)
            {
                try { PCTP.Shared.Labels.FvnLabelCatalog.RequireV3(lots[i].RawQr, i + 1); }
                catch (InvalidOperationException ex)
                {
                    lotQrLoi.Add(lots[i].LotNo);
                    GhiCanhBao("SlotId=" + slotId + ", ItemCode=" + itemCode + ", LotNo=" + lots[i].LotNo + ": " +
                        (string.IsNullOrWhiteSpace(lots[i].RawQr) ? "thiếu RawQr" : ex.Message));
                }
            }

            var split = LotNoHelper.SubtractLots(lots, exportQty);
            var exportPrint = LotNoHelper.CreatePrintData(split.ExportLots);
            var remainPrint = LotNoHelper.CreatePrintData(split.RemainingLots);

            string productName = GetProductNameByCode(itemCode);

            var dataSource = new List<PXuatINModel>
            {
                PrintHelper.CreatePrintModel(
                    printData: exportPrint,
                    loaiPhieu: "PHIẾU XUẤT",
                    productName: productName,
                    slotNumber: slotNumber,
                    soLuongXuat: exportPrint.Quantity,
                    soLuongTon: remainPrint.Quantity,
                    nguoiThucHien: nguoiThucHien)
            };

            if (remainPrint.Quantity > 0)
            {
                dataSource.Add(PrintHelper.CreatePrintModel(
                    printData: remainPrint,
                    loaiPhieu: "PHIẾU NHẬP LẠI KHO",
                    productName: productName,
                    slotNumber: slotNumber,
                    // Giữ đúng hành vi gốc: dòng "nhập lại kho" vẫn hiển thị SoLuongXuat = SL đã xuất
                    soLuongXuat: exportPrint.Quantity,
                    soLuongTon: remainPrint.Quantity,
                    nguoiThucHien: nguoiThucHien));
            }

            if (lotQrLoi.Count > 0)
                dataSource[0].CanhBao = "Cảnh báo: LOT tồn thiếu QR hoặc QR không đạt chuẩn FVN v3: " +
                    string.Join(", ", lotQrLoi) + ". Phiếu vẫn được in.";

            return dataSource;
        }

        // Cùng thư mục log với AiAuditWriter; lỗi ghi log không được chặn việc in.
        private static void GhiCanhBao(string message)
        {
            try
            {
                string folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "PCTP", "Logs");
                Directory.CreateDirectory(folder);
                string user = PCTP.Security.UserSession.Current == null ? "unknown" : PCTP.Security.UserSession.Current.UserName;
                string line = DateTime.UtcNow.ToString("O") + "\t" + user + "\t" + message.Replace("\r", " ").Replace("\n", " ") + Environment.NewLine;
                File.AppendAllText(Path.Combine(folder, "print-warning.log"), line, Encoding.UTF8);
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException)
            {
                System.Diagnostics.Trace.TraceWarning("Không ghi được print-warning.log: " + ex.Message);
            }
        }

        public string GetProductNameByCode(string itemCode)
            => _warehouseService.GetProductName(itemCode);
    }
}
