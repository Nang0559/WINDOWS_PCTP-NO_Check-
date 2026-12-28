using DevExpress.XtraRichEdit.Import.Html;
using PCTP.Common;
using PCTP.Domain.Entities;
using PCTP.Domain.Events;
using PCTP.Domain.Interfaces;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Fuction;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Core QR parsing and scan business rules.
    /// This class intentionally preserves the existing QR behavior; the facade
    /// only owns the public service boundary and session state.
    /// </summary>
    public sealed class DocQRScanEngine
    {
        private readonly IDocQRRepository _repo;
        private readonly IEventBus _bus;
        private readonly CustomerConfig _cfg;
        private readonly DocQRSessionState _session;

        /// <summary>Kiểm FIFO trước khi ghi tem FCC; null = cho phép.</summary>
        internal Func<DocQRCode, ScanResult> FifoGate { get; set; }

        private string DocQRTable => _session.DocQrTable;
        private string TmpTable => _session.TmpTable;
        private bool IsBanSP => _session.IsBanSP;
        private bool IsBanOType => _session.IsBanOType;

        public DocQRScanEngine(
            IDocQRRepository repo,
            IEventBus bus,
            CustomerConfig cfg,
            DocQRSessionState session)
        {
            _repo = repo ?? throw new ArgumentNullException(nameof(repo));
            _bus = bus ?? throw new ArgumentNullException(nameof(bus));
            _cfg = cfg ?? throw new ArgumentNullException(nameof(cfg));
            _session = session ?? throw new ArgumentNullException(nameof(session));
        }

        public void SetCategory(bool isSp, bool isOType)
        {
            _session.SetCategory(isSp, isOType);
        }

        public int CountChuaDG() => _repo.CountChuaDG(DocQRTable);
        public bool CoDocQRNao() => _repo.Count(DocQRTable) > 0;
        public DataTable LoadAll() => _repo.GetAllAsTable(DocQRTable);
        public void XoaDong(int stt) => _repo.Delete(stt, DocQRTable);
        public void XoaToanBo() => _repo.DeleteAll(DocQRTable);
        public void CapNhapSlHvn(int stt, int slMoi) => _repo.UpdateSlHvn(stt, slMoi, DocQRTable);

        public ScanResult ProcessScan(string rawQr, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            string labelError = DeliveryScanLabelPolicy.LegacyDocQrError(rawQr);   // trước ToUpper: không làm hỏng payload FVN v3
            if (labelError != null) return ScanResult.Fail(labelError);
            rawQr = rawQr.Trim().ToUpper();
            if (HasConfiguredLabels)
                return ProcessConfiguredScan(rawQr, null, kiemTraMaTrongPhieu, kiemTraSlDaBan);
            string[] parts = rawQr.Split(':');
            if (parts.Length == 6 && !_cfg.Delivery.CoNhieuNhaMay && !_cfg.Delivery.CoGear)
                return ScanFCC_TongTem(parts, kiemTraMaTrongPhieu, kiemTraSlDaBan);
            if (parts.Length == 4 && _cfg.Delivery.CoGear)
                return ScanFCC_YMVN(parts, kiemTraMaTrongPhieu, kiemTraSlDaBan);
            if (_cfg.Delivery.CoGear)
                return ScanYMVN(rawQr, kiemTraMaTrongPhieu, kiemTraSlDaBan);
            if (parts.Length == 4)
            {
                if (IsBanSP)
                    return ScanFCC_SP(parts, kiemTraMaTrongPhieu, kiemTraSlDaBan);
                return ScanFCC(parts, kiemTraMaTrongPhieu, kiemTraSlDaBan);
            }
            return ScanHVN(parts);
        }

        /// <summary>
        /// true khi khách đã khai báo cấu trúc tem trong DeliveryConfigJson (Delivery.Labels).
        /// Khi đó tem được tách theo cấu hình; khi chưa khai báo vẫn dùng cách tách cứng bên dưới.
        /// </summary>
        private bool HasConfiguredLabels
        {
            get { return _cfg.Delivery != null && _cfg.Delivery.Labels != null && _cfg.Delivery.Labels.HasFormats; }
        }

        /// <summary>
        /// Tách tem theo cấu hình rồi chuyển vào đúng các luồng quét hiện có (ScanFCC*, ScanHVN, ScanTemYamaha).
        /// Cấu hình chỉ thay phần TÁCH CHUỖI; mọi kiểm tra nghiệp vụ (mapping 3 lớp mã, LOT, FIFO, số lượng...) giữ nguyên.
        /// </summary>
        private ScanResult ProcessConfiguredScan(string rawQr, ParsedLabel parsedLabel, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            if (string.IsNullOrWhiteSpace(rawQr)) return ScanResult.Fail("Mã QR rỗng!");

            ParsedLabel label = parsedLabel;
            if (label == null)
            {
                string error;
                if (!_cfg.Delivery.Labels.TryParse(rawQr, out label, out error))
                    return ScanResult.Fail(error);
            }

            if (label.IsRole(LabelRole.Fcc))
            {
                string[] fccParts = new[]
                {
                    label.Get(LabelKey.LotNo), label.Get(LabelKey.PartNo),
                    label.Get(LabelKey.Date), label.Get(LabelKey.Qty),
                    label.Get(LabelKey.Counter), label.Get(LabelKey.TemCode)
                };
                bool hasTotalFields = label.Has(LabelKey.Counter) && label.Has(LabelKey.TemCode);
                if (_cfg.Delivery.CoGear)
                {
                    if (hasTotalFields)
                        return ScanYMVN_SixParts(label, kiemTraMaTrongPhieu, kiemTraSlDaBan);
                    return ScanFCC_YMVN(fccParts, kiemTraMaTrongPhieu, kiemTraSlDaBan, label.Get(LabelKey.Gear));
                }
                if (hasTotalFields && !_cfg.Delivery.CoNhieuNhaMay)
                    return ScanFCC_TongTem(fccParts, kiemTraMaTrongPhieu, kiemTraSlDaBan);
                if (IsBanSP)
                    return ScanFCC_SP(fccParts, kiemTraMaTrongPhieu, kiemTraSlDaBan);
                return ScanFCC(fccParts, kiemTraMaTrongPhieu, kiemTraSlDaBan);
            }

            // Pairing is declared by the profile. AUTO only preserves old saved profiles.
            string pairing = label.EffectivePairing;
            if (pairing == LabelPairing.PoPart)
            {
                if (!label.Has(LabelKey.OrderNo))
                    return ScanResult.Fail("Pairing=PO_PART nhưng tem thiếu OrderNo.");
                int qty;
                if (!label.TryGetInt(LabelKey.Qty, out qty) || qty <= 0)
                    return ScanResult.Fail("Số lượng trên tem khách không hợp lệ.");
                return ScanTemYamaha(label.Get(LabelKey.PartNo), label.Get(LabelKey.OrderNo), qty);
            }
            if (pairing == LabelPairing.Lot)
            {
                if (!label.Has(LabelKey.LotNo))
                    return ScanResult.Fail("Pairing=LOT nhưng tem thiếu LotNo.");
                return ScanHVN(new[] { label.Get(LabelKey.LotNo), label.Get(LabelKey.PartNo), label.Get(LabelKey.Date), label.Get(LabelKey.Qty) });
            }
            return ScanResult.Fail("Pairing khách hàng không được hỗ trợ: " + pairing);
        }

        private ScanResult ScanFCC_SP(string[] parts, Func<string, bool> kiemTraMa, Func<string, int, bool> kiemTraSl)
        {
            // Giữ nguyên mã Inventory Part trên tem FCC để kiểm tra tồn/LOT.
            // CustomerPartNo được resolve riêng từ dòng đơn; không gán nhầm mã nhà máy vào mã khách.
            string maHangThuc = parts[1].Trim();
            if (!int.TryParse(parts[3], out int slTem))
                return ScanResult.Fail("Số lượng tem không hợp lệ.");
            string lotFcc = NormalizeLotFCC(parts[0], maHangThuc);
            if (!kiemTraMa(maHangThuc))
                return ScanResult.Fail("Mã nhà máy FCC không thuộc tập mã hợp lệ của mã khách trên đơn (IFS Cross Reference → Sales Part → Inventory Part + biến thể MES), hoặc hệ số quy đổi chưa được xác nhận. Kiểm tra mapping IFS/MES.");
            string lotError = ValidateFactoryPartLot(maHangThuc, lotFcc);
            if (!string.IsNullOrEmpty(lotError)) return ScanResult.Fail(lotError);
            if (!kiemTraSl(maHangThuc, slTem))
                return ScanResult.Fail("Tổng số lượng đã bắn vượt quá số lượng giao!\nHãy kiểm tra lại phiếu.");
            string customerPartNo = _repo.ResolveCustomerPartForFactoryPart(maHangThuc, TmpTable);
            if (string.IsNullOrWhiteSpace(customerPartNo))
                return ScanResult.Fail($"Mã nhà máy FCC [{maHangThuc}] không ánh xạ duy nhất tới CustomerPartNo trên đơn. Không tự đoán mã khách.");
            if (!_repo.KiemTraCustomerPartQuantity(customerPartNo, slTem, DocQRTable, TmpTable))
                return ScanResult.Fail($"Tổng số lượng mã khách [{customerPartNo}] vượt số lượng trên đơn.");
            int sttBan = _repo.GetMaxStt(DocQRTable) + 1;
            var item = new DocQRCode { STT = sttBan, LotFCC = lotFcc, MaHangFCC = maHangThuc, MaFCC = maHangThuc, SlTemFCC = slTem, LotHVN = lotFcc, MaHangHVN = customerPartNo, SlTemHVN = slTem, KetQua = "OK", Gio = "" };
            ScanResult fifoRejected = FifoGate?.Invoke(item);
            if (fifoRejected != null) return fifoRejected;
            _repo.InsertFCC(item, DocQRTable);
            _repo.UpdateHVN(item, DocQRTable);
            _bus.Publish(new QRScannedEvent(item, "FCC_SP"));
            return ScanResult.OK(item);
        }

        private ScanResult ScanFCC(string[] parts, Func<string, bool> kiemTraMa, Func<string, int, bool> kiemTraSl)
        {
            if (!KiemTraThuTuFCC()) return ScanResult.Fail("Sai Thứ tự bắn!");
            // Dùng nguyên mã FCC trên tem để so với mã yêu cầu của phiếu.
            // Không ánh xạ PartNo -> PartNoCompare ở chiều FCC.
            string maHangThuc = parts[1].Trim();
            if (!int.TryParse(parts[3], out int slTem))
                return ScanResult.Fail("Số lượng tem không hợp lệ.");
            string lotFcc = NormalizeLotFCC(parts[0], maHangThuc);
            if (!kiemTraMa(maHangThuc)) return ScanResult.Fail("Mã nhà máy FCC không thuộc tập mã hợp lệ của mã khách trên đơn (IFS Cross Reference → Sales Part → Inventory Part + biến thể MES), hoặc hệ số quy đổi chưa được xác nhận. Kiểm tra mapping IFS/MES.");
            string lotError = ValidateFactoryPartLot(maHangThuc, lotFcc);
            if (!string.IsNullOrEmpty(lotError)) return ScanResult.Fail(lotError);
            if (!kiemTraSl(maHangThuc, slTem)) return ScanResult.Fail("Số lượng bắn đang vượt quá số lượng giao!");
            int sttBan = _repo.GetMaxStt(DocQRTable) + 1;
            var item = new DocQRCode { STT = sttBan, LotFCC = lotFcc, MaHangFCC = maHangThuc, MaFCC = maHangThuc, SlTemFCC = slTem, Gio = "" };
            ScanResult fifoRejected = FifoGate?.Invoke(item);
            if (fifoRejected != null) return fifoRejected;
            _repo.InsertFCC(item, DocQRTable);
            _bus.Publish(new QRScannedEvent(item, "FCC"));
            return ScanResult.OK(item);
        }

        public string GetGearName(int gearCode) => _repo.GetGearName(gearCode);

        /// <summary>
        /// YMVN scan router. Real YMVN labels are:
        ///  - FCC tem, 4 ':' parts  (lot:part:date:qty)            -> ScanFCC_YMVN
        ///  - Yamaha item card PDF417 (P..K..Q.., no ':')           -> ScanTemYamaha (pairs with the last FCC row)
        ///  - 6+ ':' parts customer tem (legacy Phase-B format)     -> ScanYMVN_SixParts (unchanged)
        /// </summary>
        public ScanResult ProcessScanYMVN(string rawQr, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            return ProcessScanYMVN(rawQr, null, kiemTraMaTrongPhieu, kiemTraSlDaBan);
        }

        public ScanResult ProcessScanYMVN(string rawQr, ParsedLabel parsedLabel, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            string labelError = DeliveryScanLabelPolicy.LegacyDocQrError(rawQr);
            if (labelError != null) return ScanResult.Fail(labelError);
            if (string.IsNullOrWhiteSpace(rawQr)) return ScanResult.Fail("Mã QR rỗng!");
            string normalized = rawQr.Trim().ToUpperInvariant();
            if (HasConfiguredLabels)
                return ProcessConfiguredScan(normalized, parsedLabel, kiemTraMaTrongPhieu, kiemTraSlDaBan);

            var fccParts = normalized.Split(':');
            if (fccParts.Length == 4) return ScanFCC_YMVN(fccParts, kiemTraMaTrongPhieu, kiemTraSlDaBan);

            if (YmvnTemParser.TryParse(normalized, out string temPart, out string temOrder, out int temQty))
                return ScanTemYamaha(temPart, temOrder, temQty);

            return ScanYMVN_SixParts(rawQr, kiemTraMaTrongPhieu, kiemTraSlDaBan);
        }

        private ScanResult ScanYMVN_SixParts(string rawQr, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            var parts = rawQr.Split(':');
            if (parts.Length < 6) return ScanResult.Fail("Mã QR không đúng định dạng YMVN!");
            return ScanYMVN_SixParts(parts, parts.Length > 6 ? parts[6].Trim() : string.Empty,
                kiemTraMaTrongPhieu, kiemTraSlDaBan);
        }

        private ScanResult ScanYMVN_SixParts(ParsedLabel label, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            string[] parts =
            {
                label.Get(LabelKey.LotNo), label.Get(LabelKey.PartNo), label.Get(LabelKey.Date),
                label.Get(LabelKey.Qty), label.Get(LabelKey.Counter), label.Get(LabelKey.TemCode)
            };
            return ScanYMVN_SixParts(parts, label.Get(LabelKey.Gear), kiemTraMaTrongPhieu, kiemTraSlDaBan);
        }

        private ScanResult ScanYMVN_SixParts(string[] parts, string gearRaw, Func<string, bool> kiemTraMaTrongPhieu, Func<string, int, bool> kiemTraSlDaBan)
        {
            if (parts == null || parts.Length < 6) return ScanResult.Fail("Mã QR không đúng định dạng YMVN!");
            string lotFcc = parts[0].Trim();
            string maHang = parts[1].Trim();
            string slStr = parts[3].Trim();
            string soTT = parts[4].Trim();
            string temCode = parts[5].Trim();
            if (!int.TryParse(slStr, out int slTem)) return ScanResult.Fail("Số lượng TEM không hợp lệ!");
            if (!kiemTraMaTrongPhieu(maHang)) return ScanResult.Fail($"Mã hàng [{maHang}] không có trong phiếu!");
            string lotError = ValidateFactoryPartLot(maHang, lotFcc);
            if (!string.IsNullOrEmpty(lotError)) return ScanResult.Fail(lotError);
            string gearName = string.IsNullOrWhiteSpace(gearRaw) ? "" :
                (int.TryParse(gearRaw.Trim(), out int gearCode) ? _repo.GetGearName(gearCode) : _repo.GetGearName(gearRaw.Trim()));
            string docQRTable = DocQRTable;
            bool trung = _repo.KiemTraTrungTemTong(lotFcc, soTT, docQRTable);
            if (trung) return ScanResult.Fail($"TEM [{temCode}] đã được quét!");
            int maxStt = _repo.GetMaxStt(docQRTable);
            var item = new DocQRCode { STT = maxStt + 1, LotFCC = lotFcc, MaHangFCC = maHang, MaFCC = temCode, SlTemFCC = slTem, Gio = soTT, Gear = gearName, SoPhieu = soTT };
            if (!kiemTraSlDaBan(maHang, slTem)) return ScanResult.SlKhongKhop(item);
            ScanResult fifoRejected = FifoGate?.Invoke(item);
            if (fifoRejected != null) return fifoRejected;
            _repo.InsertFCC(item, docQRTable, _cfg.Delivery.CoGear);
            _bus.Publish(new QRScannedEvent(item, _cfg.CustomerNo));
            return ScanResult.OK(item);
        }

        private DocQRCode BuildItemYMVN(string lotFcc, string maHang, int slTem, string temCode, string gear)
        {
            return new DocQRCode { LotFCC = lotFcc, MaHangFCC = maHang, SlTemFCC = slTem, MaFCC = temCode, Gear = gear };
        }

        private ScanResult ScanHVN(string[] parts)
        {
            if (!KiemTraThuTuHVN()) return ScanResult.Fail("Sai Thứ tự bắn!");
            if (parts.Length < 4) return ScanResult.Fail("Dữ liệu QR HVN không hợp lệ.");
            string lotHvn = parts[0];
            string maHvn = parts[1].Replace(" ", "");
            if (!int.TryParse(parts[3], out int slTem)) return ScanResult.Fail("Số lượng tem không hợp lệ.");
            if (!KiemTraTrungTem(lotHvn)) return ScanResult.Fail("Trùng Tem!");
            int sttBan = _repo.GetMaxStt(DocQRTable);
            DocQRCode pendingFcc = _repo.GetAll(DocQRTable)
                .FirstOrDefault(x => x.STT == sttBan && string.IsNullOrWhiteSpace(x.LotHVN));
            if (pendingFcc == null || string.IsNullOrWhiteSpace(pendingFcc.MaHangFCC))
                return ScanResult.Fail("Không tìm thấy tem FCC đang chờ ghép với tem khách.");

            string partCheckStatus = _repo.GetDeliveryPartCheckStatus(maHvn, pendingFcc.MaHangFCC);
            if (!string.Equals(partCheckStatus, "MATCH", StringComparison.OrdinalIgnoreCase))
                return ScanResult.Fail(DeliveryPartCheckMessage(partCheckStatus, maHvn, pendingFcc.MaHangFCC));

            if (!_repo.KiemTraTemSoLuong(maHvn, slTem, DocQRTable))
                return ScanResult.SlKhongKhop(new DocQRCode { STT = sttBan, LotHVN = lotHvn, MaHangHVN = maHvn, SlTemHVN = slTem });
            if (!_repo.KiemTraCustomerPartQuantity(maHvn, slTem, DocQRTable, TmpTable))
                return ScanResult.Fail($"Tổng số lượng mã khách [{maHvn}] vượt số lượng trên đơn hoặc mã khách không có trên đơn.");
            var item = new DocQRCode { STT = sttBan, LotHVN = lotHvn, MaHangHVN = maHvn, SlTemHVN = slTem, KetQua = "OK" };
            _repo.UpdateHVN(item, DocQRTable);
            _bus.Publish(new QRScannedEvent(item, "HVN"));
            return ScanResult.OK(item);
        }

        private ScanResult ScanFCC_YMVN(string[] parts, Func<string, bool> kiemTraMa, Func<string, int, bool> kiemTraSl, string configuredGear = null)
        {
            string lotSl = parts[0].Trim();
            // MAHANGFCC giữ nguyên Inventory Part trên tem FCC.
            // Callback kiểm tra mã này thuộc tập factory part hợp lệ của CustomerPartNo trên đơn theo IFS/MES.
            string maHang = parts[1].Trim();
            if (!int.TryParse(parts[3].Trim(), out int slTem)) return ScanResult.Fail("Số lượng tem không hợp lệ.");

            // A new FCC tem is only allowed once the previous FCC tem has its Yamaha tem (legacy KIEMTRATHUTUBANFCC).
            var existing = _repo.GetAll(DocQRTable);
            if (existing.Count > 0 && string.IsNullOrWhiteSpace(existing[existing.Count - 1].LotHVN))
                return ScanResult.Fail("Sai Thứ tự bắn!");

            string lotFcc = NormalizeLotFCC_YMVN(lotSl, out string gear, configuredGear);

            // Duplicate-tem guard: counter part of the full lot is stored in SOPHIEU.
            string counter = (lotSl.IndexOf(',') < 0 && lotSl.Length >= LotCodeHelper.MIN_TOTAL_LEN) ? LotCodeHelper.GetCounterPart(lotSl) : "";
            if (!string.IsNullOrEmpty(counter) && _repo.KiemTraTrungTemTong(lotFcc, counter, DocQRTable))
                return ScanResult.Fail("Trùng Tem!");

            if (!kiemTraMa(maHang)) return ScanResult.Fail("Mã nhà máy FCC không thuộc tập mã hợp lệ của mã khách trên đơn (IFS Cross Reference → Sales Part → Inventory Part + biến thể MES), hoặc hệ số quy đổi chưa được xác nhận. Kiểm tra mapping IFS/MES.");
            string lotError = ValidateFactoryPartLot(maHang, lotFcc);
            if (!string.IsNullOrEmpty(lotError)) return ScanResult.Fail(lotError);
            if (!kiemTraSl(maHang, slTem)) return ScanResult.Fail("Số lượng bắn vượt quá số lượng giao!");
            int sttBan = _repo.GetMaxStt(DocQRTable) + 1;
            var item = new DocQRCode { STT = sttBan, LotFCC = lotFcc, MaHangFCC = maHang, MaFCC = maHang.Replace("-", ""), SlTemFCC = slTem, Gear = gear, Gio = "", SoPhieu = counter };
            ScanResult fifoRejected = FifoGate?.Invoke(item);
            if (fifoRejected != null) return fifoRejected;
            _repo.InsertFCC(item, DocQRTable, _cfg.Delivery.CoGear);
            _bus.Publish(new QRScannedEvent(item, "FCC_YMVN"));
            return ScanResult.OK(item);
        }

        private ScanResult ScanYMVN(string rawQr, Func<string, bool> kiemTraMa, Func<string, int, bool> kiemTraSl)
        {
            if (string.IsNullOrWhiteSpace(rawQr)) return ScanResult.Fail("Dữ liệu QR YMVN trống.");
            string partNo = string.Empty, orderNo = string.Empty;
            int slTem = 0, vtp = 0, vtor = 0;
            for (int i = 0; i < rawQr.Length; i++)
                if (rawQr[i] == 'P') { if (i + 15 > rawQr.Length) return ScanResult.Fail("Mã QR YMVN thiếu CustomerPartNo."); partNo = rawQr.Substring(i + 1, 14).Trim(); vtp = i + 15; break; }
            for (int j = vtp; j < rawQr.Length; j++)
                if (rawQr[j] == 'K') { if (j + 6 > rawQr.Length) return ScanResult.Fail("Mã QR YMVN thiếu PO."); orderNo = rawQr.Substring(j + 1, 5).Trim(); vtor = j + 6; break; }
            for (int j = vtor; j < rawQr.Length; j++)
                if (rawQr[j] == 'Q')
                {
                    if (j + 7 > rawQr.Length) return ScanResult.Fail("Mã QR YMVN thiếu số lượng.");
                    if (!int.TryParse(rawQr.Substring(j + 1, 6), out slTem))
                        return ScanResult.Fail("Số lượng trên tem YMVN không hợp lệ.");
                    break;
                }

            if (string.IsNullOrWhiteSpace(partNo) || string.IsNullOrWhiteSpace(orderNo) || slTem <= 0)
                return ScanResult.Fail("Dữ liệu QR YMVN thiếu CustomerPartNo, PO hoặc số lượng.");

            return ScanTemYamaha(partNo, orderNo, slTem);
        }

        /// <summary>
        /// Shared business route for legacy Yamaha raw cards and configured ParsedLabel cards.
        /// The caller supplies canonical fields, so this method never re-parses a QR string.
        /// </summary>
        private ScanResult ScanTemYamaha(string partNo, string orderNo, int slTem)
        {
            partNo = (partNo ?? string.Empty).Trim().ToUpperInvariant();
            orderNo = (orderNo ?? string.Empty).Trim().ToUpperInvariant();
            if (string.IsNullOrWhiteSpace(partNo) || string.IsNullOrWhiteSpace(orderNo) || slTem <= 0)
                return ScanResult.Fail("Dữ liệu QR YMVN thiếu CustomerPartNo, PO hoặc số lượng.");

            if (!_repo.KiemTraOrderTrongPhieu(orderNo, TmpTable))
                return ScanResult.Fail($"Không tồn tại PO [{orderNo}] trên phiếu đã chọn.");

            int sttBan = _repo.GetMaxStt(DocQRTable);
            DocQRCode pendingFcc = _repo.GetAll(DocQRTable)
                .FirstOrDefault(x => x.STT == sttBan && string.IsNullOrWhiteSpace(x.LotHVN));
            if (pendingFcc == null || string.IsNullOrWhiteSpace(pendingFcc.MaHangFCC))
                return ScanResult.Fail("Không tìm thấy tem FCC đang chờ ghép với tem YMVN.");

            string partStatus = _repo.GetDeliveryPartCheckStatus(partNo, pendingFcc.MaHangFCC);
            if (!string.Equals(partStatus, "MATCH", StringComparison.OrdinalIgnoreCase))
                return ScanResult.Fail(DeliveryPartCheckMessage(partStatus, partNo, pendingFcc.MaHangFCC));

            if (!_repo.KiemTraCustomerPartInOrder(partNo, orderNo, TmpTable))
                return ScanResult.Fail($"CustomerPartNo [{partNo}] không thuộc PO [{orderNo}] trên phiếu giao.");
            if (!_repo.KiemTraCustomerPartOrderQuantity(partNo, orderNo, slTem, TmpTable))
                return ScanResult.Fail($"Số lượng Q trên tem YMVN [{slTem}] không khớp tổng số lượng đơn của CustomerPartNo [{partNo}] trên PO [{orderNo}].");
            if (!_repo.KiemTraCustomerPartFccQuantity(partNo, pendingFcc.SlTemFCC, DocQRTable, TmpTable))
                return ScanResult.Fail($"Tổng lượng FCC đã giao của CustomerPartNo [{partNo}] vượt số lượng trên đơn.");

            // Q on the YMVN card is the ordered quantity, not the current FCC box quantity.
            var item = new DocQRCode
            {
                STT = sttBan,
                LotHVN = orderNo,
                MaHangHVN = partNo,
                SlTemHVN = slTem,
                KetQua = "OK"
            };
            _repo.UpdateHVN(item, DocQRTable);
            _bus.Publish(new QRScannedEvent(item, "YMVN"));
            return ScanResult.OK(item);
        }

        private ScanResult ScanFCC_TongTem(string[] parts, Func<string, bool> kiemTraMa, Func<string, int, bool> kiemTraSl)
        {
            if (parts.Length < 6) return ScanResult.Fail("Mã vạch không đúng định dạng (cần 6 phần).");
            string lotRaw = parts[0];
            string maHang = parts[1].Replace(" ", "");
            string soPhieu = parts[4];
            if (!int.TryParse(parts[3], out int slTem)) return ScanResult.Fail("Số lượng tem không hợp lệ.");
            string lotFcc = (_cfg.Delivery.LoadTuBangRieng && !_cfg.Delivery.CoGear) ? NormalizeLotFCC_HTN(lotRaw) : lotRaw;
            if (!kiemTraMa(maHang)) return ScanResult.Fail("Mã nhà máy FCC không thuộc tập mã hợp lệ của mã khách trên đơn (IFS Cross Reference → Sales Part → Inventory Part + biến thể MES), hoặc hệ số quy đổi chưa được xác nhận. Kiểm tra mapping IFS/MES.");
            string lotError = ValidateFactoryPartLot(maHang, lotFcc);
            if (!string.IsNullOrEmpty(lotError)) return ScanResult.Fail(lotError);
            if (KiemTraTrungTemTong(lotFcc, soPhieu)) return ScanResult.Fail($"Trùng phiếu!\nLot: [{lotFcc}]\nSố phiếu: [{soPhieu}]");
            if (!kiemTraSl(maHang, slTem)) return ScanResult.Fail("Tổng số lượng đã bắn vượt quá số lượng giao!");
            string customerPartNo = _repo.ResolveCustomerPartForFactoryPart(maHang, TmpTable);
            if (string.IsNullOrWhiteSpace(customerPartNo))
                return ScanResult.Fail($"Mã nhà máy FCC [{maHang}] không ánh xạ duy nhất tới CustomerPartNo trên đơn. Không tự đoán mã khách.");
            if (!_repo.KiemTraCustomerPartQuantity(customerPartNo, slTem, DocQRTable, TmpTable))
                return ScanResult.Fail($"Tổng số lượng mã khách [{customerPartNo}] vượt số lượng trên đơn.");
            int sttBan = _repo.GetMaxStt(DocQRTable) + 1;
            var item = new DocQRCode { STT = sttBan, LotFCC = lotFcc, MaHangFCC = maHang, MaFCC = maHang, SlTemFCC = slTem, LotHVN = lotFcc, MaHangHVN = customerPartNo, SlTemHVN = slTem, KetQua = "OK", Gio = "", SoPhieu = soPhieu };
            ScanResult fifoRejected = FifoGate?.Invoke(item);
            if (fifoRejected != null) return fifoRejected;
            _repo.InsertFCC(item, DocQRTable);
            _repo.UpdateHVN(item, DocQRTable);
            _bus.Publish(new QRScannedEvent(item, "FCC_TONG"));
            return ScanResult.OK(item);
        }

        private static string DeliveryPartCheckMessage(string status, string customerPartNo, string factoryPartNo)
        {
            switch ((status ?? string.Empty).Trim().ToUpperInvariant())
            {
                case "NOT_FOUND":
                    return $"CustomerPartNo [{customerPartNo}] chưa có IFS Cross Reference/Sales Part cho khách hàng này.";
                case "NO_SALES_PART":
                    return $"CustomerPartNo [{customerPartNo}] chưa có Sales Part/CatalogNo. Không dùng trực tiếp Inventory Part làm mã khách.";
                case "CATALOG_AMBIGUOUS":
                    return $"CustomerPartNo [{customerPartNo}] không resolve được một CatalogNo duy nhất. Kiểm tra IFS Cross Reference/Sales Part.";
                case "MATCH_CONVERSION":
                    return $"CustomerPartNo [{customerPartNo}] cần quy đổi đơn vị sang Inventory Part [{factoryPartNo}]. Chưa xác nhận hệ số nên dừng giao.";
                case "MISMATCH":
                    return $"Inventory Part [{factoryPartNo}] trên tem FCC không thuộc mapping IFS/MES của CustomerPartNo [{customerPartNo}].";
                default:
                    return $"Không kiểm tra được mapping IFS cho CustomerPartNo [{customerPartNo}] và Inventory Part [{factoryPartNo}]. Không giao khi IFS lỗi.";
            }
        }

        /// <summary>Fail closed unless the scanned factory PartNo and every LOT token agree with MES genealogy.</summary>
        private string ValidateFactoryPartLot(string factoryPartNo, string lotNo)
        {
            if (string.IsNullOrWhiteSpace(factoryPartNo) || string.IsNullOrWhiteSpace(lotNo))
                return "Tem FCC thiếu mã nhà máy hoặc LOT.";

            if (_repo.CheckFactoryPartLot(factoryPartNo, lotNo))
                return null;

            return $"Mã nhà máy FCC [{factoryPartNo}] không khớp PART của LOT [{lotNo}] trong StockTP, hoặc LOT không tồn tại/không duy nhất/hết tồn tại tại Site. Nếu LOT có liên kết MES, PartNo MES cũng phải khớp.";
        }

        public ScanResult ConfirmSlKhacBiet(DocQRCode pending)
        {
            if (pending == null) return ScanResult.Fail("Không có tem đang chờ xác nhận.");
            // Trạm khác có thể đã ghép/xóa dòng này trong lúc chờ người dùng xác nhận.
            DocQRCode row = _repo.GetAll(DocQRTable).FirstOrDefault(x => x.STT == pending.STT);
            if (row == null || !string.IsNullOrWhiteSpace(row.LotHVN) ||
                !string.Equals(_repo.GetDeliveryPartCheckStatus(pending.MaHangHVN, row.MaHangFCC), "MATCH", StringComparison.OrdinalIgnoreCase))
                return ScanResult.Fail("Tem FCC đang chờ đã thay đổi. Hãy quét lại.");
            if (!_repo.KiemTraCustomerPartQuantity(pending.MaHangHVN, pending.SlTemHVN, DocQRTable, TmpTable))
                return ScanResult.Fail($"Tổng số lượng mã khách [{pending.MaHangHVN}] vượt số lượng trên đơn.");
            var item = new DocQRCode { STT = pending.STT, LotHVN = pending.LotHVN, MaHangHVN = pending.MaHangHVN, SlTemHVN = pending.SlTemHVN, KetQua = "KHAC SLTEM" };
            _repo.UpdateHVN(item, DocQRTable);
            _bus.Publish(new QRScannedEvent(item, "HVN"));
            return ScanResult.OK(item);
        }

        public bool KiemTraSlDaBan(string maHang, int slBan)
        {
            int ttSlDaBan = _repo.GetTongSlDaBan(maHang, DocQRTable);
            int slGiao = _repo.GetSoLuongGiaoTheoMa(maHang, TmpTable);
            return ttSlDaBan + slBan <= slGiao;
        }

        private bool KiemTraThuTuFCC()
        {
            if (!_cfg.Delivery.CoNhieuNhaMay || IsBanSP || IsBanOType) return true;
            var all = _repo.GetAll(DocQRTable);
            if (all.Count == 0) return true;
            foreach (var item in all) if (string.IsNullOrEmpty(item.LotHVN)) return false;
            return true;
        }

        private bool KiemTraThuTuHVN()
        {
            var all = _repo.GetAll(DocQRTable);
            if (all.Count == 0) return false;
            return !string.IsNullOrEmpty(all[all.Count - 1].LotFCC);
        }

        private bool KiemTraTrungTem(string lotHvn)
        {
            var all = _repo.GetAll(DocQRTable);
            foreach (var item in all)
                if (!string.IsNullOrEmpty(item.LotHVN) && item.LotHVN.Trim() == lotHvn.Trim()) return false;
            return true;
        }

        private bool KiemTraTrungTemTong(string lotFcc, string soPhieu)
            => _repo.KiemTraTrungTemTong(lotFcc, soPhieu, DocQRTable);

        private string NormalizeLotFCC(string lotSl, string maHang)
        {
            string idPadded = _repo.GetIdMaHangPadded(maHang);
            bool layoutConfigured = LotNoLayoutAmbient.Current != null && LotNoLayoutAmbient.Current.Count > 0;
            string[] ghep = lotSl.Split(',');
            if (ghep.Length > 1)
            {
                var resultParts = new List<string>();
                foreach (var g in ghep)
                {
                    string[] lotSlPart = g.Split('-');
                    string lot = lotSlPart[0].Trim();
                    string sl = lotSlPart.Length > 1 ? lotSlPart[1] : "0";
                    if (layoutConfigured)
                    {
                        LotScanResolution resolved;
                        if (!LotNoLayoutAmbient.TryResolve(lot, out resolved))
                            throw new FormatException("LOT ghép không khớp Layout LOT đang hiệu lực: " + lot);
                        resultParts.Add(resolved.LotNo + "-" + sl);
                    }
                    else if (lot.Length < LotCodeHelper.LEN_HEAD_FIXED)
                    {
                        if (lot.Length == 12) { resultParts.Add(lot + "-" + sl); continue; }
                        lot = LotCodeHelper.BuildLegacyShortLot(lot, idPadded);
                        resultParts.Add(lot + "-" + sl);
                    }
                    else resultParts.Add(LotCodeHelper.StripCounterAndQty(lot) + "-" + sl);
                }
                return string.Join(",", resultParts);
            }
            if (layoutConfigured)
            {
                LotScanResolution resolved;
                if (!LotNoLayoutAmbient.TryResolve(lotSl, out resolved))
                    throw new FormatException("LOT không khớp Layout LOT đang hiệu lực: " + lotSl);
                return resolved.LotNo;
            }
            if (lotSl.Length < LotCodeHelper.LEN_HEAD_FIXED) return LotCodeHelper.BuildLegacyShortLot(lotSl, idPadded);
            return LotCodeHelper.StripCounterAndQty(lotSl);
        }

        private string NormalizeLotFCC_YMVN(string lotSl, out string gear)
        {
            return NormalizeLotFCC_YMVN(lotSl, out gear, null);
        }

        private string NormalizeLotFCC_YMVN(string lotSl, out string gear, string configuredGear)
        {
            gear = "";
            if (string.IsNullOrWhiteSpace(lotSl)) return lotSl;
            string[] ghep = lotSl.Split(',');
            if (ghep.Length > 1) return lotSl;
            string gearRaw = configuredGear;
            if (gearRaw == null) gearRaw = LotNoLayoutAmbient.GetGearCode(lotSl);
            if (!string.IsNullOrEmpty(gearRaw))
                gear = int.TryParse(gearRaw, out int gearCode) ? _repo.GetGearName(gearCode) : _repo.GetGearName(gearRaw);
            return lotSl.Length >= LotCodeHelper.LEN_HEAD_FIXED ? LotCodeHelper.StripCounterAndQty(lotSl) : lotSl;
        }

        private string NormalizeLotFCC_HTN(string lotRaw)
        {
            return LotCodeHelper.StripCounterAndQty(lotRaw);
        }
    }
}