using DevExpress.DataAccess.DataFederation;
using DevExpress.Office;
using DevExpress.Pdf.Native;
using PCTP.Domain.Entities;
using PCTP.ClassSQL;
using PCTP.Domain.Events;
using PCTP.Domain.Interfaces;
using PCTP.FuctionMain;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Repositories;
using PCTP.Modules.GiaoHangKhach.Contracts.Delivery;
using PCTP.Modules.GiaoHangKhach.OrderLoading;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Modules.GiaoHangKhach.OrderLoading.WorkingState;
using PCTP.Modules.GiaoHangKhach.WorkingState;
using PCTP.Shared.Common;
using PCTP.Common;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Infrastructure.Security;
using PCTP.Shared.Enums;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public class PhieuService : IPhieuService
    {
        private readonly IPhieuRepository _phieuRepo;
        private readonly IIFSRepository _ifsRepo;
        private readonly IGioXuatRepository _gioXuatRepo;
        private readonly IEventBus _bus;
        private readonly string _tenBan;
        private readonly bool _isMayBanQR;
        private readonly CustomerConfig _cfg;
        private readonly ITableOrderRepository _tableOrderRepo;
        private readonly IOrderSourceFactory _orderSourceFactory;
        private readonly IRowCategoryFilter _rowCategoryFilter;
        private readonly IDeliveryWorkingState _workingState;
        private readonly IPhieuLoadService _loadService;
        private readonly IPhieuKhoService _khoService;
        private readonly IPhieuGiaoDbService _giaoDbService;
        private readonly IPhieuYmvnService _ymvnService;
        private readonly IStockMovementService _stockMovement;
        private readonly DeliverySessionViewClient _deliverySessionViewClient;
        private readonly DeliverySessionLoadCoordinator _deliverySessionLoadCoordinator;
        private readonly DeliverySessionReadModelRepository _deliverySessionRepository;
        public DeliverySessionContext LatestLoadedDeliverySession { get; private set; }
        private bool _isBanQR;
        private bool _isLoaiSP;
        // Phiếu đang hiển thị là Giao DB (nạp từ TMPPHIEUGIAOHANGDB). LoadPhieu() (giao thường) xoá cờ này.
        private bool _isGiaoDb;
        private bool _suppressNextDeliverySessionCreation;
        private DataTable _ifsDataCache;
        private string _ifsLoadWarning;

        public PhieuService(IPhieuRepository phieuRepo, IIFSRepository ifsRepo, IEventBus bus, IGioXuatRepository gioXuatRepo, string tenBan, CustomerConfig cfg, bool isMayBanQR, ITableOrderRepository tableOrderRepo, IPhieuGiaoDBRepository giaoDbRepo, IOrderSourceFactory orderSourceFactory, IRowCategoryFilter rowCategoryFilter, IDeliveryWorkingState workingState = null, IPhieuLoadService loadService = null, IPhieuKhoService khoService = null, IPhieuGiaoDbService giaoDbService = null, IPhieuYmvnService ymvnService = null, IStockMovementService stockMovement = null, DeliverySessionViewClient deliverySessionViewClient = null, DeliverySessionLoadCoordinator deliverySessionLoadCoordinator = null, DeliverySessionReadModelRepository deliverySessionRepository = null)
        {
            _phieuRepo = phieuRepo ?? throw new ArgumentNullException(nameof(phieuRepo));
            _ifsRepo = ifsRepo ?? throw new ArgumentNullException(nameof(ifsRepo));
            _bus = bus ?? throw new ArgumentNullException(nameof(bus));
            _gioXuatRepo = gioXuatRepo ?? throw new ArgumentNullException(nameof(gioXuatRepo));
            _tenBan = tenBan;
            _cfg = cfg ?? throw new ArgumentNullException(nameof(cfg));
            _stockMovement = stockMovement;
            _deliverySessionViewClient = deliverySessionViewClient;
            _deliverySessionLoadCoordinator = deliverySessionLoadCoordinator;
            _deliverySessionRepository = deliverySessionRepository;
            _isMayBanQR = isMayBanQR;
            _tableOrderRepo = tableOrderRepo ?? throw new ArgumentNullException(nameof(tableOrderRepo));
            _orderSourceFactory = orderSourceFactory ?? throw new ArgumentNullException(nameof(orderSourceFactory));
            _rowCategoryFilter = rowCategoryFilter ?? throw new ArgumentNullException(nameof(rowCategoryFilter));
            _workingState = workingState ?? new DeliveryWorkingState(_phieuRepo, _phieuRepo);
            _loadService = loadService ?? new PhieuLoadService(_phieuRepo, _ifsRepo, _orderSourceFactory, _rowCategoryFilter, _workingState, _cfg, _tenBan, _deliverySessionLoadCoordinator, AppSettingsSiteContext.Default.SiteCode);
            _khoService = khoService ?? new PhieuKhoService(_phieuRepo, _bus, _cfg, stockMovement);
            _giaoDbService = new PhieuGiaoDbService(_phieuRepo, giaoDbRepo ?? throw new ArgumentNullException(nameof(giaoDbRepo)), _orderSourceFactory, _cfg, () => _isLoaiSP, stockMovement);
            _ymvnService = ymvnService ?? new PhieuYmvnService(_phieuRepo, _tableOrderRepo, _bus, _cfg, stockMovement);
        }

        public void SetTrangThaiBan(bool isBanQR, bool isLoaiSP) { _isBanQR = isBanQR; _isLoaiSP = isLoaiSP; }
        public void SuppressNextDeliverySessionCreation() { _suppressNextDeliverySessionCreation = true; }
        private string GetTenBan() => GetTenBan(_isLoaiSP);
        private string GetTenBan(bool isSP)
        {
            if (_isMayBanQR) return _cfg.Delivery.GetTmpTable(isSP, _isGiaoDb);
            ValidateMachineViewTable();
            return _tenBan;
        }

        // Legacy VIEW snapshots are compatibility-only and must be provisioned by an administrator.
        // Reading/opening a View form never creates or alters a table.
        private void ValidateMachineViewTable()
        {
            if (_isMayBanQR) return;
            if (string.IsNullOrWhiteSpace(_tenBan))
                throw new InvalidOperationException("Máy VIEW chưa có DeliverySessionId hoặc cấu hình snapshot hợp lệ.");
            _phieuRepo.ValidateViewTable(_tenBan, _cfg.Delivery.GetTmpTable(false));
        }

        /// <summary>
        /// Canonical read-only View entry point. Loads only the persisted session
        /// identified by DeliverySessionId; does not use hostname snapshots.
        /// </summary>
        public DataTable LoadDeliverySessionView(DeliverySessionContext session)
        {
            DemandShippingSite("VIEW");
            if (session == null) throw new ArgumentNullException(nameof(session));
            string currentSite = AppSettingsSiteContext.Default.SiteCode;
            if (!string.Equals(session.SiteCode, currentSite, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliverySession thuộc Site khác.");
            if (!string.Equals(session.CustomerNo, _cfg.CustomerNo, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliverySession thuộc khách hàng khác.");
            if (_deliverySessionViewClient == null)
                throw new InvalidOperationException("DeliverySessionViewClient chưa được cấu hình.");
            return _deliverySessionViewClient.Load(session);
        }

        public DataTable LoadDeliverySessionTimeline(DeliverySessionContext session)
        {
            DemandShippingSite("VIEW");
            if (session == null) throw new ArgumentNullException(nameof(session));
            string currentSite = AppSettingsSiteContext.Default.SiteCode;
            if (!string.Equals(session.SiteCode, currentSite, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliverySession thuộc Site khác.");
            if (!string.Equals(session.CustomerNo, _cfg.CustomerNo, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliverySession thuộc khách hàng khác.");
            if (_deliverySessionRepository == null)
                throw new InvalidOperationException("DeliverySessionRepository chưa được cấu hình.");
            return _deliverySessionRepository.LoadTimeline(session.DeliverySessionId);
        }

        public DataTable ListDeliverySessions(DateTime? sessionDate, string deliveryMode)
        {
            DemandShippingSite("VIEW");
            if (_deliverySessionRepository == null)
                throw new InvalidOperationException("DeliverySessionRepository chưa được cấu hình.");
            return _deliverySessionRepository.ListSessions(
                AppSettingsSiteContext.Default.SiteCode, _cfg.CustomerNo, sessionDate, deliveryMode);
        }

        public DataSet ScanDeliverySession(DeliverySessionContext session, long lineId, string qrPayload, decimal quantity, string actor, string stationCode = null)
        {
            DemandShippingSite("EDIT");
            ValidateDeliverySessionScope(session);
            if (_deliverySessionRepository == null) throw new InvalidOperationException("DeliverySessionRepository chưa được cấu hình.");
            ParsedLabel parsed = ValidateConfiguredSessionLabel(session, lineId, qrPayload, quantity);
            string partNo = parsed == null ? null : parsed.Get(LabelKey.PartNo);
            string pairing = null;
            string lotNo = null;
            string orderNo = null;
            if (parsed != null)
            {
                pairing = parsed.EffectivePairing;
                if (pairing == LabelPairing.PoPart) orderNo = parsed.Get(LabelKey.OrderNo);
                else
                {
                    string rawLot = parsed.Get(LabelKey.LotNo);
                    if (rawLot.IndexOf(',') >= 0)
                        throw new InvalidOperationException("MES Delivery Session Pairing=LOT chỉ nhận một LOT trên mỗi scan; LOT ghép phải được tách thành các lần scan.");
                    lotNo = LotCodeHelper.GetSearchKey(rawLot);
                    if (LotCodeHelper.ClassifyLotKey(lotNo) == LotKeyKind.Unknown)
                        throw new InvalidOperationException("LOT trên tem không có khóa 13/20 ký tự hợp lệ để allocation MES so khớp.");
                }
            }
            return _deliverySessionRepository.ScanAndAllocate(session, lineId, qrPayload, quantity, actor, stationCode,
                partNo, lotNo, orderNo, pairing);
        }

        public DeliveryScanClassification ClassifyDeliveryScan(string raw)
            => DeliveryScanRouter.Classify(ResolveLabelSpec(), raw);

        public DataSet ScanDeliverySessionPair(DeliverySessionContext session, long lineId, string fccPayload, string customerPayload,
            decimal? quantity, string actor, string stationCode = null)
        {
            DemandShippingSite("EDIT");
            ValidateDeliverySessionScope(session);
            if (_deliverySessionRepository == null) throw new InvalidOperationException("DeliverySessionRepository chưa được cấu hình.");
            if (string.IsNullOrWhiteSpace(fccPayload)) throw new InvalidOperationException("Chưa quét tem FCC.");
            if (string.IsNullOrWhiteSpace(customerPayload)) throw new InvalidOperationException("Chưa quét tem khách hàng.");
            fccPayload = fccPayload.Trim();
            customerPayload = customerPayload.Trim();

            // QR HU là định danh MES, không phải payload tem FCC động. Với HU nhiều LOT,
            // chỉ cho Pairing=PO_PART; SQL xác minh PartNo, tổng Qty và phân bổ từng LOT.
            bool isHandlingUnitQr = PCTP.Shared.QrKindRegistry.Is(fccPayload, PCTP.Shared.QrKind.FinishedGood);
            DeliveryLabelPairResult pair = null;
            ParsedLabel customer;
            decimal scanQty;
            string huLotNo = null;
            if (isHandlingUnitQr)
            {
                CustomerLabelSpec spec = ResolveLabelSpec();
                ParsedLabel customerLabel;
                string parseError = null;
                if (spec == null || !spec.HasFormats || !spec.TryParse(customerPayload, out customerLabel, out parseError))
                    throw new InvalidOperationException("Tem khách không khớp Delivery.Labels: " + (spec == null ? "chưa khai báo định dạng tem." : parseError));
                if (!customerLabel.IsRole(LabelRole.Customer))
                    throw new InvalidOperationException("QR FVN-HU phải ghép với tem có Role=CUSTOMER.");
                if (customerLabel.EffectivePairing == LabelPairing.PoPart)
                {
                    if (!customerLabel.Has(LabelKey.OrderNo))
                        throw new InvalidOperationException("Pairing=PO_PART nhưng tem khách thiếu OrderNo.");
                }
                else if (customerLabel.EffectivePairing == LabelPairing.Lot)
                {
                    if (!customerLabel.Has(LabelKey.LotNo))
                        throw new InvalidOperationException("Pairing=LOT nhưng tem khách thiếu LotNo.");
                    huLotNo = PCTP.Modules.MesPlanning.HandlingUnitOperationService.ResolveSingleLotNo(session.SiteCode, fccPayload);
                    if (string.IsNullOrWhiteSpace(huLotNo))
                        throw new InvalidOperationException("HU đang chứa nhiều LOT. Với Pairing=LOT, hãy tách thành HU riêng cho từng LOT trước khi giao.");
                    string customerLot = LotCodeHelper.GetSearchKey(customerLabel.Get(LabelKey.LotNo));
                    string resolvedHuLot = LotCodeHelper.GetSearchKey(huLotNo);
                    if (LotCodeHelper.ClassifyLotKey(customerLot) == LotKeyKind.Unknown
                        || !string.Equals(customerLot, resolvedHuLot, StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("LOT trên tem khách không khớp LOT duy nhất của HU.");
                }
                else
                    throw new InvalidOperationException("HU chỉ hỗ trợ tem CUSTOMER Pairing=PO_PART hoặc Pairing=LOT.");

                if (!quantity.HasValue || quantity.Value <= 0m)
                    throw new InvalidOperationException("QR FVN-HU cần nhập Scan Qty chính xác; SQL sẽ đối chiếu với tổng số lượng niêm phong của HU.");
                scanQty = quantity.Value;
                customer = ValidateConfiguredSessionLabel(session, lineId, customerPayload, scanQty, true);
            }
            else
            {
                // Tem FCC thông thường được đối chiếu theo Delivery.Labels của khách.
                string pairError;
                if (!DeliveryLabelPairComparer.TryCompare(ResolveLabelSpec(),
                        fccPayload, customerPayload, LotCodeHelper.GetSearchKey, out pair, out pairError))
                    throw new InvalidOperationException(pairError);
                scanQty = quantity ?? (pair.Qty.HasValue ? pair.Qty.Value : 0m);
                if (scanQty <= 0) throw new InvalidOperationException("Không xác định được số lượng: nhập Scan Qty hoặc dùng tem có Qty.");
                customer = ValidateConfiguredSessionLabel(session, lineId, customerPayload, scanQty, true);
            }

            // Dòng đơn luôn được kiểm tra. Với QR HU, PartNo thực tế được SQL đối chiếu trực tiếp
            // từ FVN_HandlingUnitContent; không suy diễn PartNo từ chuỗi QR.
            DataTable lines = _deliverySessionRepository.LoadLine(session.DeliverySessionId, lineId);
            if (lines == null || lines.Rows.Count == 0)
                throw new InvalidOperationException("Không tìm thấy dòng đơn đang hoạt động đã chọn trong Delivery Session.");
            if (!isHandlingUnitQr)
            {
                string fccPart = NormalizePartNo(pair.Fcc.Get(LabelKey.PartNo));
                bool fccPartMatches = false;
                foreach (string column in new[] { "FactoryPartNo", "PartNo" })
                {
                    if (!lines.Columns.Contains(column) || lines.Rows[0][column] == DBNull.Value) continue;
                    if (string.Equals(NormalizePartNo(Convert.ToString(lines.Rows[0][column], CultureInfo.InvariantCulture)), fccPart, StringComparison.OrdinalIgnoreCase))
                    {
                        fccPartMatches = true;
                        break;
                    }
                }
                if (!fccPartMatches)
                    throw new InvalidOperationException("Mã FCC trên tem [" + fccPart + "] không thuộc dòng đơn đã chọn.");
            }

            string pairing = customer.EffectivePairing;
            string lotNo = null;
            string orderNo = null;
            if (pairing == LabelPairing.PoPart)
            {
                // PO_PART: SQL xác minh HU PartNo/Qty rồi phân bổ từng LOT theo FIFO.
                orderNo = customer.Get(LabelKey.OrderNo);
            }
            else
            {
                lotNo = isHandlingUnitQr ? LotCodeHelper.GetSearchKey(huLotNo) : pair.LotNo;
                if (LotCodeHelper.ClassifyLotKey(lotNo) == LotKeyKind.Unknown)
                    throw new InvalidOperationException("LOT trên tem FCC / HU không có khóa 13/20 ký tự hợp lệ để allocation MES so khớp.");
            }

            // QR dùng để chống quét trùng là tem FCC (định danh thùng vật lý), không phải tem khách.
            DataSet allocated = _deliverySessionRepository.ScanAndAllocate(session, lineId, fccPayload, scanQty, actor, stationCode,
                customer.Get(LabelKey.PartNo), lotNo, orderNo, pairing);
            _deliverySessionRepository.TrySaveScanCustomerLabel(session, allocated, customerPayload);
            return allocated;
        }

        /// <summary>
        /// Màn hình đọc QR cũ không có bước chọn dòng đơn: suy dòng đơn của session từ cặp tem
        /// (mã FCC, mã khách, số lượng còn lại) rồi dùng đúng đường scan của session (ScanDeliverySessionPair).
        /// </summary>
        public DataSet ScanDeliverySessionPairAuto(DeliverySessionContext session, string fccPayload, string customerPayload,
            decimal? quantity, string actor, string stationCode = null)
        {
            ValidateDeliverySessionScope(session);
            if (string.IsNullOrWhiteSpace(fccPayload)) throw new InvalidOperationException("Chưa quét tem FCC.");
            if (string.IsNullOrWhiteSpace(customerPayload)) throw new InvalidOperationException("Chưa quét tem khách hàng.");
            fccPayload = fccPayload.Trim();
            customerPayload = customerPayload.Trim();

            if (PCTP.Shared.QrKindRegistry.Is(fccPayload, PCTP.Shared.QrKind.FinishedGood))
            {
                if (!quantity.HasValue || quantity.Value <= 0m)
                    throw new InvalidOperationException("QR FVN-HU cần nhập Scan Qty chính xác trước khi tự chọn dòng đơn.");
                CustomerLabelSpec huSpec = ResolveLabelSpec();
                ParsedLabel huCustomer;
                string huParseError = null;
                if (huSpec == null || !huSpec.HasFormats || !huSpec.TryParse(customerPayload, out huCustomer, out huParseError))
                    throw new InvalidOperationException("Tem khách không khớp Delivery.Labels: " + (huSpec == null ? "chưa khai báo định dạng tem." : huParseError));
                if (!huCustomer.IsRole(LabelRole.Customer))
                    throw new InvalidOperationException("QR FVN-HU phải ghép với tem có Role=CUSTOMER.");
                if (huCustomer.EffectivePairing == LabelPairing.PoPart)
                {
                    if (!huCustomer.Has(LabelKey.OrderNo))
                        throw new InvalidOperationException("Pairing=PO_PART nhưng tem khách thiếu OrderNo.");
                }
                else if (huCustomer.EffectivePairing == LabelPairing.Lot)
                {
                    if (!huCustomer.Has(LabelKey.LotNo))
                        throw new InvalidOperationException("Pairing=LOT nhưng tem khách thiếu LotNo.");
                    string huLot = PCTP.Modules.MesPlanning.HandlingUnitOperationService.ResolveSingleLotNo(session.SiteCode, fccPayload);
                    if (string.IsNullOrWhiteSpace(huLot))
                        throw new InvalidOperationException("HU đang chứa nhiều LOT. Với Pairing=LOT, hãy tách thành HU riêng cho từng LOT trước khi giao.");
                    string customerLot = LotCodeHelper.GetSearchKey(huCustomer.Get(LabelKey.LotNo));
                    if (LotCodeHelper.ClassifyLotKey(customerLot) == LotKeyKind.Unknown
                        || !string.Equals(customerLot, LotCodeHelper.GetSearchKey(huLot), StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("LOT trên tem khách không khớp LOT duy nhất của HU.");
                }
                else
                    throw new InvalidOperationException("HU chỉ hỗ trợ tem CUSTOMER Pairing=PO_PART hoặc Pairing=LOT.");
                string huPartNo = PCTP.Modules.MesPlanning.HandlingUnitOperationService.ResolvePartNo(session.SiteCode, fccPayload);
                string huCustomerPart = huCustomer.Get(LabelKey.PartNo);
                long huLineId;
                string huPickError;
                if (!DeliverySessionLineResolver.TryPick(LoadDeliverySessionView(session), huPartNo, huCustomerPart,
                        quantity.Value, out huLineId, out huPickError, CustomerPartMapper(session)))
                    throw new InvalidOperationException(huPickError);
                return ScanDeliverySessionPair(session, huLineId, fccPayload, customerPayload, quantity, actor, stationCode);
            }

            CustomerLabelSpec spec = ResolveLabelSpec();
            DeliveryLabelPairResult pair;
            string pairError;
            if (!DeliveryLabelPairComparer.TryCompare(spec, fccPayload, customerPayload, LotCodeHelper.GetSearchKey, out pair, out pairError))
                throw new InvalidOperationException(pairError);

            decimal scanQty = quantity ?? (pair.Qty.HasValue ? pair.Qty.Value : 0m);
            string customerPart = null;
            ParsedLabel customerLabel;
            string parseError;
            if (spec != null && spec.HasFormats && !PCTP.Shared.QrKindRegistry.Is(customerPayload, PCTP.Shared.QrKind.FinishedGood)
                && spec.TryParse(customerPayload, out customerLabel, out parseError))
                customerPart = customerLabel.Get(LabelKey.PartNo);

            long lineId;
            string pickError;
            if (!DeliverySessionLineResolver.TryPick(LoadDeliverySessionView(session), pair.Fcc.Get(LabelKey.PartNo), customerPart,
                    scanQty > 0 ? (decimal?)scanQty : null, out lineId, out pickError, CustomerPartMapper(session)))
                throw new InvalidOperationException(pickError + (customerPart == null ? string.Empty
                    : "\nTem khách đã đọc: " + customerPayload.Replace("\r", " ").Replace("\n", " ")));

            return ScanDeliverySessionPair(session, lineId, fccPayload, customerPayload, quantity, actor, stationCode);
        }

        /// <summary>Các cặp tem đã scan của session, đúng schema lưới màn hình đọc QR cũ (STT, LOTFCC, MAHANGFCC, SLTEMFCC, LOTHVN, MAHANGHVN, SLTEMHVN, GIO, SUALOTHVN, STATUS).</summary>
        public DataTable LoadDeliverySessionScanGrid(DeliverySessionContext session)
        {
            ValidateDeliverySessionScope(session);
            if (_deliverySessionRepository == null) throw new InvalidOperationException("DeliverySessionRepository chưa được cấu hình.");
            DataTable grid = _deliverySessionRepository.LoadScanGrid(session.DeliverySessionId);
            DeliveryScanGridEnricher.Apply(grid, ResolveLabelSpec());
            return grid;
        }

        public DataTable LoadDeliverySessionGhepLot(DeliverySessionContext session)
        {
            var result = new DataTable("MESDeliverySessionGhepLot");
            result.Columns.Add("MH", typeof(string));
            result.Columns.Add("GG", typeof(string));
            result.Columns.Add("LG", typeof(string));
            result.Columns.Add("NeedQty", typeof(decimal));
            result.Columns.Add("ReadyQty", typeof(decimal));
            result.Columns.Add("ShortQty", typeof(decimal));
            result.Columns.Add("SplitExpected", typeof(int));
            result.Columns.Add("PlanStatus", typeof(string));
            if (_deliverySessionRepository != null)
            {
                // Kế hoạch ghép (migration 291): allocation theo LOT + số thùng HU thực có => Cần / Đủ / Thiếu / số thùng dự kiến tách.
                DataTable plan = FgCartonService.GetCombinePlan(session.DeliverySessionId);
                foreach (DataRow src in plan.Rows)
                {
                    DataRow t = result.NewRow();
                    t["MH"] = Convert.ToString(src["MH"]);
                    t["GG"] = Convert.ToString(src["GG"]).Replace("'", string.Empty).Replace("H", string.Empty).Replace("h", string.Empty).Trim();
                    t["LG"] = Convert.ToString(src["LG"]);
                    t["NeedQty"] = Convert.ToDecimal(src["NeedQty"]);
                    t["ReadyQty"] = Convert.ToDecimal(src["ReadyQty"]);
                    t["ShortQty"] = Convert.ToDecimal(src["ShortQty"]);
                    int splits = Convert.ToInt32(src["SplitExpected"]);
                    t["SplitExpected"] = splits;
                    string status = Convert.ToString(src["PlanStatus"]);
                    t["PlanStatus"] = status == "RECORDED" ? "Đã ghi nhận " + Convert.ToString(src["CombineNo"])
                        : status == "SHORT" ? "THIẾU " + Convert.ToDecimal(src["ShortQty"]).ToString("N0") + " – " + Convert.ToString(src["ShortDetail"])
                        : "Đủ hàng" + (splits > 0 ? " – sẽ tách " + splits + " thùng" : string.Empty);
                    result.Rows.Add(t);
                }
                return result;
            }
            DataTable readModel = LoadDeliverySessionView(session);
            foreach (DataRow row in readModel.Rows)
            {
                if (!readModel.Columns.Contains("DeliverySessionLineId") || row.IsNull("DeliverySessionLineId")) continue;
                string lots = readModel.Columns.Contains("LotNo") && !row.IsNull("LotNo") ? Convert.ToString(row["LotNo"]) : string.Empty;
                if (lots.IndexOf(',') < 0) continue; // chỉ dòng ghép từ nhiều LOT
                DataRow r = result.NewRow();
                r["MH"] = readModel.Columns.Contains("CustomerPartNo") ? Convert.ToString(row["CustomerPartNo"]) : string.Empty;
                // "'06'" / "06H" -> "06": GetSelectedGhepLotRows đọc cột này bằng int.TryParse (lỗi => giờ 0 trên phiếu in ghép LOT).
                r["GG"] = readModel.Columns.Contains("DeliveryHour") && !row.IsNull("DeliveryHour")
                    ? Convert.ToString(row["DeliveryHour"]).Replace("'", string.Empty).Replace("H", string.Empty).Replace("h", string.Empty).Trim()
                    : string.Empty;
                r["LG"] = lots;
                result.Rows.Add(r);
            }
            return result;
        }

        /// <summary>Tầng 3 của đối chiếu mã khách: IFS Cross Reference → Sales Part → mã sản xuất của dòng đơn.</summary>
        private Func<string, string, bool> CustomerPartMapper(DeliverySessionContext session)
            => (customerPart, factoryPart) => _deliverySessionRepository.IsCustomerPartOfFactoryPart(session, customerPart, factoryPart);

        private static string NormalizePartNo(string value)
        {
            if (string.IsNullOrWhiteSpace(value)) return string.Empty;
            return value.Replace(" ", string.Empty).Replace("\t", string.Empty)
                .Replace("\r", string.Empty).Replace("\n", string.Empty).Replace("\u00A0", string.Empty)
                .ToUpperInvariant();
        }

        /// <summary>Định nghĩa tem của khách: cấu hình Delivery.Labels, hoặc mặc định tương đương parser cứng khi chưa khai báo.</summary>
        private CustomerLabelSpec ResolveLabelSpec()
        {
            return _cfg.Delivery == null ? null : _cfg.Delivery.GetEffectiveLabels();
        }

        /// <param name="lotFromFcc">true ở luồng cặp tem: LOT lấy từ tem FCC nên tem khách không bắt buộc có LotNo (tem HVN mang LOT riêng của khách).</param>
        private ParsedLabel ValidateConfiguredSessionLabel(DeliverySessionContext session, long lineId, string qrPayload, decimal scanQuantity, bool lotFromFcc = false)
        {
            CustomerLabelSpec spec = ResolveLabelSpec();
            if (spec == null || !spec.HasFormats) return null;

            // Registered handling-unit QR remains an MES-native identity and is validated by SQL.
            if (PCTP.Shared.QrKindRegistry.Is(qrPayload, PCTP.Shared.QrKind.FinishedGood)) return null;

            ParsedLabel label;
            string parseError;
            if (!spec.TryParse(qrPayload, out label, out parseError))
                throw new InvalidOperationException("Tem không khớp Delivery.Labels của khách hàng: " + parseError);
            if (!label.IsRole(LabelRole.Customer))
                throw new InvalidOperationException("MES Delivery Session chỉ nhận tem CUSTOMER hoặc QR Handling Unit FVN-HU.");

            string effectivePairing = label.EffectivePairing;
            if (effectivePairing != LabelPairing.PoPart && effectivePairing != LabelPairing.Lot)
                throw new InvalidOperationException("Pairing khách hàng không được hỗ trợ: " + effectivePairing);
            if (effectivePairing == LabelPairing.PoPart && !label.Has(LabelKey.OrderNo))
                throw new InvalidOperationException("Pairing=PO_PART nhưng tem thiếu OrderNo.");
            if (effectivePairing == LabelPairing.Lot && !lotFromFcc && !label.Has(LabelKey.LotNo))
                throw new InvalidOperationException("Pairing=LOT nhưng tem thiếu LotNo.");

            // Query only the selected line; loading the full session read model for every scan
            // scales poorly for large customer orders.
            DataTable lines = _deliverySessionRepository.LoadLine(session.DeliverySessionId, lineId);
            if (lines == null || lines.Rows.Count == 0)
                throw new InvalidOperationException("Không tìm thấy dòng đơn đang hoạt động đã chọn trong Delivery Session.");
            DataRow selected = lines.Rows[0];

            string labelPart = NormalizePartNo(label.Get(LabelKey.PartNo));
            if (!DeliverySessionLineResolver.IsCustomerCodeOfLine(lines, selected, labelPart, CustomerPartMapper(session)))
                throw new InvalidOperationException("CustomerPartNo trên tem [" + labelPart + "] không khớp mã của dòng đơn MES đã chọn.");

            // Q on PO_PART may be total ordered quantity, not carton quantity.
            // It still bounds the operator-entered scan quantity; SQL separately checks
            // the remaining delivery-line balance under transaction locks.
            if (label.Has(LabelKey.Qty))
            {
                int labelQuantity;
                if (!label.TryGetInt(LabelKey.Qty, out labelQuantity) || labelQuantity <= 0)
                    throw new InvalidOperationException("Qty trên tem CUSTOMER không hợp lệ.");
                if (effectivePairing == LabelPairing.Lot && scanQuantity != labelQuantity)
                    throw new InvalidOperationException("Scan Qty (" + scanQuantity.ToString(CultureInfo.InvariantCulture)
                        + ") phải bằng Qty trên tem (" + labelQuantity.ToString(CultureInfo.InvariantCulture) + ").");
                if (effectivePairing == LabelPairing.PoPart && scanQuantity > labelQuantity)
                    throw new InvalidOperationException("Scan Qty không được lớn hơn Qty PO trên tem (" + labelQuantity.ToString(CultureInfo.InvariantCulture) + ").");
            }

            if (scanQuantity <= 0)
                throw new InvalidOperationException("Scan Qty phải lớn hơn 0.");
            if (lines.Columns.Contains("RequiredQty") && lines.Columns.Contains("AllocatedQty") && lines.Columns.Contains("ShippedQty")
                && selected["RequiredQty"] != DBNull.Value && selected["AllocatedQty"] != DBNull.Value && selected["ShippedQty"] != DBNull.Value)
            {
                decimal remaining = Convert.ToDecimal(selected["RequiredQty"], CultureInfo.InvariantCulture)
                    - Convert.ToDecimal(selected["AllocatedQty"], CultureInfo.InvariantCulture)
                    - Convert.ToDecimal(selected["ShippedQty"], CultureInfo.InvariantCulture);
                if (remaining <= 0 || scanQuantity > remaining)
                    throw new InvalidOperationException("Scan Qty vượt số lượng còn lại của dòng đơn (" + remaining.ToString(CultureInfo.InvariantCulture) + ").");
            }
            return label;
        }

        public DataSet PreflightDeliverySession(DeliverySessionContext session)
        {
            DemandShippingSite("VIEW");
            ValidateDeliverySessionScope(session);
            if (_deliverySessionRepository == null) throw new InvalidOperationException("DeliverySessionRepository chưa được cấu hình.");
            return _deliverySessionRepository.Preflight(session);
        }

        public DataSet ConfirmDeliverySession(DeliverySessionContext session, string actor)
        {
            DemandShippingSite("CONFIRM");
            ValidateDeliverySessionScope(session);
            if (_deliverySessionRepository == null) throw new InvalidOperationException("DeliverySessionRepository chưa được cấu hình.");
            return _deliverySessionRepository.Confirm(session, actor);
        }

        public DataSet CancelDeliverySession(DeliverySessionContext session, string actor, string reason = null)
        {
            DemandShippingSite("DELETE");
            ValidateDeliverySessionScope(session);
            if (_deliverySessionRepository == null) throw new InvalidOperationException("DeliverySessionRepository chưa được cấu hình.");
            return _deliverySessionRepository.Cancel(session, actor, reason);
        }

        private void ValidateDeliverySessionScope(DeliverySessionContext session)
        {
            if (session == null) throw new ArgumentNullException(nameof(session));
            if (!string.Equals(session.SiteCode, AppSettingsSiteContext.Default.SiteCode, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliverySession thuộc Site khác.");
            if (!string.Equals(session.CustomerNo, _cfg.CustomerNo, StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("DeliverySession thuộc khách hàng khác.");
        }

        private string GetDocQrTableActive(bool isSP) => _cfg.Delivery.GetDocQRTable(isSP, _isGiaoDb);

        public void LoadPhieu(string ngayGiao, string nhaMay, string gioFcc, string gioFccMoTa, int addNm, bool isMayBanQR, bool isBanQR, List<string> checkedGios = null, bool isLoaiSP = false, long loadRequestId = 0)
        {
            DemandShippingSite("VIEW");
            SetTrangThaiBan(isBanQR, isLoaiSP);
            _isGiaoDb = false;
            LatestLoadedDeliverySession = null;
            bool suppressSessionCreation = _suppressNextDeliverySessionCreation;
            _suppressNextDeliverySessionCreation = false;
            string ngayGiaoDate = string.IsNullOrEmpty(ngayGiao) ? string.Empty : (ngayGiao.Length >= 10 ? ngayGiao.Substring(0, 10) : ngayGiao);
            if (!PCTP.Shared.Helpers.DateText.TryParseApp(ngayGiaoDate, out DateTime dt) || dt.Year < 2000) { PublishEmptyPhieuLoaded(); return; }
            try
            {
                var context = CreateOrderLoadContext(dt, nhaMay, gioFcc, gioFccMoTa, addNm, isMayBanQR, isBanQR, checkedGios, isLoaiSP, loadRequestId);
                context.SuppressDeliverySessionCreation = suppressSessionCreation;
                OrderLoadResult result = _loadService.Load(context) ?? OrderLoadResult.Empty(context);
                LatestLoadedDeliverySession = result.DeliverySession;
                _ifsDataCache = context.IfsDataDaLoc;
                _ifsLoadWarning = context.IfsLoadError;
                PublishPhieuLoaded(result);
            }
            catch (Exception) { PublishEmptyPhieuLoaded(); throw; }
        }

        private void PublishPhieuLoaded(OrderLoadResult result)
        {
            if (result == null) result = new OrderLoadResult { Orders = new DataTable(), HangThieu = new DataTable(), Caption = string.Empty };
            DataTable donHang = result.Orders ?? new DataTable();
            DataTable hangThieu = result.HangThieu ?? new DataTable();
            string caption = result.Caption ?? string.Empty;
            if (!string.IsNullOrWhiteSpace(result.Warning))
            {
                _bus.Publish(new PhieuLoadedEvent(donHang, hangThieu, caption, result.HasMaNG, result.Warning, result.Category == OrderCategory.SP, result.LoadRequestId));
                return;
            }
            _bus.Publish(new PhieuLoadedEvent(donHang, hangThieu, caption, result.HasMaNG, null, result.Category == OrderCategory.SP, result.LoadRequestId));
        }
        private void PublishEmptyPhieuLoaded() => _bus.Publish(new PhieuLoadedEvent(new DataTable(), new DataTable(), "", false, null, _isLoaiSP, 0));

        public void SyncIfsPhieuChoDocQR(string ngayGiao, string nhaMay, string gioFcc, string gioFccMoTa, int addNm)
        {
            DemandShippingSite("EDIT");
            DemandLegacyDeliveryWriteAllowed(nameof(SyncIfsPhieuChoDocQR));
            if (!PCTP.Shared.Helpers.DateText.TryParseApp(ngayGiao, out DateTime dt) || dt.Year < 2000) return;
            bool isSP = _isLoaiSP;
            string ngayXuat = dt.ToString("ddMMyyyy", System.Globalization.CultureInfo.InvariantCulture);

            // SP là luồng ngày + nhà máy + dock, không phụ thuộc giờ đang chọn trên UI.
            string gioFccSP = isSP || _cfg.Delivery.LoadTheoNgay ? "" : gioFcc;
            string gioMoTaSP = isSP || _cfg.Delivery.LoadTheoNgay ? "Tất cả ca" : gioFccMoTa;

            DataTable ifs;
            bool coBangRieng = _cfg.Delivery.DanhSachAddNm != null && _cfg.Delivery.DanhSachAddNm.Count > 1;
            if (coBangRieng) ifs = _ifsRepo.GetFullCustomerOrder(ngayXuat, _cfg);
            else ifs = _ifsRepo.GetCustomerOrderJoin(ngayXuat, gioFccSP, gioMoTaSP, nhaMay, addNm, 1, _cfg);
            if (_cfg.Delivery.CoLoaiSP)
                ifs = _rowCategoryFilter.Filter(ifs, isSP ? OrderCategory.SP : OrderCategory.MP, _cfg);
            EnrichSttHop(ifs);
            var context = CreateOrderLoadContext(dt, nhaMay, gioFccSP, gioMoTaSP, addNm, true, true, null, isSP, 0);
            _workingState.SaveFromSource(context, ifs, "Usp_Qrcode_LOAD_PHIEU_DOCQR2405");

            // MES staging is built from the exact same filtered IFS rows/STT that the scanner grid sees.
            // This avoids re-numbering a whole-day SQL snapshot and claiming a different order line.
            if (!_cfg.Delivery.LoadTuBangRieng && !_cfg.Delivery.CoGear && !_isGiaoDb)
                StageMesDeliveryRows(ifs, dt.Date, isSP, gioFccSP, nhaMay, addNm);
        }

        private void StageMesDeliveryRows(DataTable orderRows, DateTime deliveryDate, bool isSP,
            string deliveryHour, string factoryName, int addNm)
        {
            if (orderRows == null || orderRows.Rows.Count == 0)
                throw new InvalidOperationException("Không có dòng IFS để tạo staging MES giao hàng.");
            string site = AppSettingsSiteContext.Default.SiteCode;
            if (string.IsNullOrWhiteSpace(site) || string.IsNullOrWhiteSpace(_cfg.CustomerNo))
                throw new InvalidOperationException("Thiếu SiteCode/CustomerNo để tạo staging MES giao hàng.");
            string kind = isSP ? "SP" : "NORMAL";
            var rows = new List<DataRow>();
            var stts = new HashSet<int>();
            foreach (DataRow row in orderRows.Rows)
            {
                string customerPart = GetText(row, "MAHANG", "CUSTOMER_PART_NO", "CustomerPartNo");
                int qty = GetIntValue(row, "SOLUONG", "QTY", "Quantity");
                int stt = GetIntValue(row, "STT");
                if (stt <= 0) stt = rows.Count + 1;
                if (string.IsNullOrWhiteSpace(customerPart) || qty <= 0 || !stts.Add(stt))
                    throw new InvalidOperationException("IFS staging có mã khách/số lượng/STT không hợp lệ hoặc STT trùng.");
                rows.Add(row);
            }

            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            {
                cn.Open();
                using (var tx = cn.BeginTransaction())
                {
                    using (var guard = new SqlCommand(@"
IF EXISTS(SELECT 1 FROM dbo.FVN_DeliveryTmpLine WITH(UPDLOCK,HOLDLOCK)
          WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer
            AND ISNULL(STATUS,N'NG')<>N'OK')
    THROW 52220,N'Phiên MES giao hàng cũ chưa xác nhận; không ghi đè staging.',1;
IF EXISTS(SELECT 1 FROM dbo.FVN_DocQrCode
          WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind
            AND ISNULL(KETQUA,N'')<>N'DG')
    THROW 52221,N'QR của phiên giao hàng này còn tem chưa claim; không thay staging MES.',1;
DELETE dbo.FVN_DeliveryTmpLine WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer;", cn, tx))
                    {
                        guard.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site.Trim();
                        guard.Parameters.Add("@kind", SqlDbType.VarChar, 20).Value = kind;
                        guard.Parameters.Add("@customer", SqlDbType.NVarChar, 30).Value = _cfg.CustomerNo.Trim();
                        guard.ExecuteNonQuery();
                    }

                    foreach (DataRow row in rows)
                    {
                        int stt = GetIntValue(row, "STT");
                        if (stt <= 0) stt = rows.IndexOf(row) + 1;
                        using (var cmd = new SqlCommand(@"
INSERT dbo.FVN_DeliveryTmpLine
(SiteCode,DeliveryKind,CustomerNo,STT,CUA,TRUYEN,MAHANG,TENHANG,SOLUONG,DV,LOT,NGAYGIAO,GIOGIAO,
 STATUS,TTPHIEU,NHAMAY,GIOGIAOFCC,ADDNM,HOP,STATUSDOC,Note,PO_NO,PO_ITEM,GEAR,CatalogNo,PartNo)
VALUES
(@site,@kind,@customer,@stt,@cua,@truyen,@customerPart,@name,@qty,@unit,NULL,@date,@hour,
 N'NG',N'Chờ QR',@factory,@fccHour,@addNm,@box,N'NG',@note,@po,@poItem,@gear,@catalog,NULL);", cn, tx))
                        {
                            cmd.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site.Trim();
                            cmd.Parameters.Add("@kind", SqlDbType.VarChar, 20).Value = kind;
                            cmd.Parameters.Add("@customer", SqlDbType.NVarChar, 30).Value = _cfg.CustomerNo.Trim();
                            cmd.Parameters.Add("@stt", SqlDbType.Int).Value = stt;
                            cmd.Parameters.Add("@cua", SqlDbType.NVarChar, 50).Value = (object)GetText(row,"CUA") ?? DBNull.Value;
                            cmd.Parameters.Add("@truyen", SqlDbType.NVarChar, 50).Value = (object)GetText(row,"TRUYEN") ?? DBNull.Value;
                            cmd.Parameters.Add("@customerPart", SqlDbType.NVarChar, 100).Value = GetText(row,"MAHANG","CUSTOMER_PART_NO","CustomerPartNo");
                            cmd.Parameters.Add("@name", SqlDbType.NVarChar, 100).Value = (object)GetText(row,"TENHANG","DESCRIPTION","Description") ?? DBNull.Value;
                            cmd.Parameters.Add("@qty", SqlDbType.Int).Value = GetIntValue(row,"SOLUONG","QTY","Quantity");
                            cmd.Parameters.Add("@unit", SqlDbType.NVarChar, 50).Value = (object)GetText(row,"DV","UNIT","Unit") ?? DBNull.Value;
                            cmd.Parameters.Add("@date", SqlDbType.SmallDateTime).Value = deliveryDate;
                            cmd.Parameters.Add("@hour", SqlDbType.NVarChar, 50).Value = (object)GetText(row,"GIOGIAO","DELIVERY_HOUR") ?? deliveryHour ?? string.Empty;
                            cmd.Parameters.Add("@factory", SqlDbType.VarChar, 50).Value = (object)GetText(row,"NHAMAY","FACTORY") ?? factoryName ?? string.Empty;
                            cmd.Parameters.Add("@fccHour", SqlDbType.NVarChar, 50).Value = (object)GetText(row,"GIOGIAOFCC") ?? deliveryHour ?? string.Empty;
                            cmd.Parameters.Add("@addNm", SqlDbType.Int).Value = GetIntValue(row,"ADDNM")>0 ? GetIntValue(row,"ADDNM") : addNm;
                            int box = GetIntValue(row,"HOP");
                            cmd.Parameters.Add("@box", SqlDbType.Int).Value = box>0 ? (object)box : DBNull.Value;
                            cmd.Parameters.Add("@note", SqlDbType.NVarChar, 250).Value = (object)GetText(row,"NOTE","Note") ?? DBNull.Value;
                            cmd.Parameters.Add("@po", SqlDbType.NVarChar, 200).Value = (object)GetText(row,"PO_NO","ORDER_NO","OrderNo") ?? DBNull.Value;
                            cmd.Parameters.Add("@poItem", SqlDbType.NVarChar, 200).Value = (object)GetText(row,"PO_ITEM","ORDER_ITEM","OrderItem") ?? DBNull.Value;
                            cmd.Parameters.Add("@gear", SqlDbType.NVarChar, 50).Value = (object)GetText(row,"GEAR","Gear") ?? DBNull.Value;
                            cmd.Parameters.Add("@catalog", SqlDbType.NVarChar, 100).Value = (object)GetText(row,"CATALOG_NO","CatalogNo","CATALOGNO") ?? DBNull.Value;
                            cmd.ExecuteNonQuery();
                        }
                    }
                    tx.Commit();
                }
            }
        }

        private static string GetText(DataRow row, params string[] names)
        {
            foreach (string name in names)
                if (row.Table.Columns.Contains(name) && row[name] != DBNull.Value)
                {
                    string value = Convert.ToString(row[name]).Trim();
                    if (!string.IsNullOrWhiteSpace(value)) return value;
                }
            return null;
        }

        private static int GetIntValue(DataRow row, params string[] names)
        {
            foreach (string name in names)
            {
                if (!row.Table.Columns.Contains(name) || row[name] == DBNull.Value) continue;
                object raw = row[name];
                decimal number;
                if (raw is string || raw is char)
                {
                    string value = Convert.ToString(raw, CultureInfo.CurrentCulture);
                    if (decimal.TryParse(value, NumberStyles.Number, CultureInfo.CurrentCulture, out number))
                        return number == decimal.Truncate(number) && number >= int.MinValue && number <= int.MaxValue
                            ? decimal.ToInt32(number) : 0;
                    if (decimal.TryParse(value, NumberStyles.Number, CultureInfo.InvariantCulture, out number))
                        return number == decimal.Truncate(number) && number >= int.MinValue && number <= int.MaxValue
                            ? decimal.ToInt32(number) : 0;
                    return 0;
                }
                try
                {
                    number = Convert.ToDecimal(raw, CultureInfo.InvariantCulture);
                    return number == decimal.Truncate(number) && number >= int.MinValue && number <= int.MaxValue
                        ? decimal.ToInt32(number) : 0;
                }
                catch { return 0; }
            }
            return 0;
        }

        public bool KiemTraMaTrongPhieu(string maHang) { DemandShippingSite("VIEW"); return _phieuRepo.KiemTraMaTrongPhieu(maHang, GetTenBan(), _cfg.CustomerNo); }
        public bool CheckCoLotChuaCNK(DataTable donHang) { if (donHang == null || !donHang.Columns.Contains("LOT") || !donHang.Columns.Contains("STATUS")) return false; foreach (DataRow row in donHang.Rows) { string lot = row.IsNull("LOT") ? "" : row["LOT"].ToString().Trim(); string status = row.IsNull("STATUS") ? "" : row["STATUS"].ToString().Trim(); if (lot != "" && status != "OK") return true; } return false; }
        public bool CheckCanCapNhapKho(DataTable donHang) { if (donHang == null || !donHang.Columns.Contains("LOT")) return false; foreach (DataRow row in donHang.Rows) if (!row.IsNull("LOT") && row["LOT"].ToString().Trim() != "") return true; return false; }
        public bool CheckCoMaNG() { DemandShippingSite("VIEW"); return _phieuRepo.CheckCoMaNG(GetTenBan()); }
        public DataTable TinhLechIFS(DataTable donHangBangRieng, string ngayXuatIFS) { DemandShippingSite("VIEW"); if (!_cfg.Delivery.LoadTuBangRieng || _ifsDataCache == null) return new DataTable(); return _phieuRepo.SoSanhLechIFS(donHangBangRieng, _ifsDataCache); }
        public TrangThaiBan GetTrangThaiDangBan() { DemandShippingSite("VIEW"); return _workingState.GetTrangThaiDangBan(new OrderLoadContext { Cfg = _cfg, Category = OrderCategory.MP }); }
        public TrangThaiBan GetTrangThaiDangBanSP() { DemandShippingSite("VIEW"); if (!_cfg.Delivery.CoConfigSP) return new TrangThaiBan { DangBan = false }; return _workingState.GetTrangThaiDangBan(new OrderLoadContext { Cfg = _cfg, Category = OrderCategory.SP }); }
        public bool XoaDocQRCode(bool isSP = false) { DemandShippingSite("DELETE"); DemandLegacyDeliveryWriteAllowed(nameof(XoaDocQRCode)); _phieuRepo.XoaDocQRCode(GetDocQrTableActive(isSP)); return true; }
        public DataTable GetDonHangHienTai(string tenbang)
        {
            DemandShippingSite("VIEW");
            if (!_isMayBanQR && string.Equals(tenbang, _tenBan, StringComparison.OrdinalIgnoreCase)) ValidateMachineViewTable();
            return _phieuRepo.GetDonHangHienTai(tenbang);
        }
        public DataTable GetDonHangYmvnTuTmp() { DemandShippingSite("VIEW"); return _phieuRepo.LoadTmpOrderForGear(GetTenBan()); }
        public DataTable GetDonHangChuaLot(bool isSP = false) { DemandShippingSite("VIEW"); return _phieuRepo.GetDonHangChuaLot(GetTenBan(isSP), GetDocQrTableActive(isSP)); }

        public DataTable LoadGhepLot()
        {
            DemandShippingSite("VIEW");
            string tenBan = GetTenBan(_isLoaiSP);
            if (_cfg.Delivery.CoGear)
            {
                // YMVN MP uses the Gear branch inside the same Usp_Qrcode_gheplot.
                // SP keeps its separate schema/flow and is intentionally not passed to the MP Gear allocator.
                if (_isLoaiSP) return CreateEmptyGhepLotTable();
                // QR terminal reads the shared live TMP. A view-only terminal
                // reads the machine-specific snapshot populated by PhieuLoadService.
                string gearTmpTable = _isMayBanQR
                    ? _cfg.Delivery.GetTmpTable(false)
                    : tenBan;
                return _phieuRepo.LoadGhepLot(
                    gearTmpTable,
                    _cfg.Delivery.GetIfsTable(false),
                    true,
                    _cfg.Delivery.GetTmpTable(false),
                    _cfg.Delivery.ViewTablePrefix);
            }
            if (_cfg.Delivery.LoadTuBangRieng) return _phieuRepo.LoadGhepLot(tenBan, tenBan);
            string ifsTable = _isMayBanQR ? _cfg.Delivery.GetIfsTable(_isLoaiSP) : _cfg.Delivery.GetIfsViewTable(_isLoaiSP);
            return _phieuRepo.LoadGhepLot(tenBan, ifsTable);
        }
        private static DataTable CreateEmptyGhepLotTable()
        {
            var dt = new DataTable();
            dt.Columns.Add("MH", typeof(string));
            dt.Columns.Add("GG", typeof(string));
            dt.Columns.Add("LG", typeof(string));
            dt.Columns.Add("GearName", typeof(string));
            return dt;
        }
        public void LayLaiLotNo(int stt, bool isSP = false) { DemandShippingSite("EDIT"); DemandLegacyDeliveryWriteAllowed(nameof(LayLaiLotNo)); _phieuRepo.LayLaiLotNo(stt, GetTenBan(isSP), GetDocQrTableActive(isSP)); }
        public DataTable GetDanhSachMaHangGiaoDB() => _giaoDbService.GetDanhSachMaHang();
        public int TaoPhieuVaChiTietGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet) => _giaoDbService.TaoPhieuVaChiTiet(ten, ngayLap, nhaMay, nhaMayName, note, chiTiet);
        public void LuuGiaoDB(DataTable donHang, GioXuat gioXuat, int addNm) => _giaoDbService.LuuGiaoDB(donHang, gioXuat, addNm);
        public DataTable GetHeaderGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDbService.GetHeaderGiaoDB(ngayLap, nhaMay);
        public DataTable GetChiTietGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDbService.GetChiTietGiaoDB(ngayLap, nhaMay);
        public int LuuPhieuGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet) => _giaoDbService.LuuPhieuGiaoDB(ten, ngayLap, nhaMay, nhaMayName, note, chiTiet);
        public int XoaPhieuGiaoDB(DateTime ngayLap, int nhaMay) => _giaoDbService.XoaPhieuGiaoDB(ngayLap, nhaMay);
        public DataTable LoadTmpPhieuGiaoDB(DateTime ngayGiao, int addNm) { LatestLoadedDeliverySession = null; _isGiaoDb = true; return _giaoDbService.LoadTmpPhieuGiaoDB(ngayGiao, addNm); }
        public void XuLySauUploadGiaoDB() => _giaoDbService.XuLySauUpload();
        public string CanhBaoLuoiRongGiaoDB(DateTime ngayGiao, int addNm) => _giaoDbService.CanhBaoLuoiRong(ngayGiao, addNm);
        public int LuuPhieuSP(string nhaMay, string ngayGiao, string gioGiaoFcc, string loaiPhieu) { DemandShippingSite("CREATE"); DemandLegacyDeliveryWriteAllowed(nameof(LuuPhieuSP)); return _phieuRepo.LuuPhieuSP(nhaMay, ngayGiao, gioGiaoFcc, loaiPhieu); }
        public void CapNhapTTPHIEU(string nhaMay, string ngayGiao, string gioGiaoFcc, int stt, string ghiChu) { DemandShippingSite("EDIT"); _phieuRepo.CapNhapTTPHIEU(nhaMay, ngayGiao, gioGiaoFcc, stt, ghiChu); }
        // Bảng TMP mà các luồng Cập Nhập Kho đang đọc: YMVN (CoGear) luôn dùng TmpTable;
        // các khách còn lại theo đúng cách PhieuKhoService.CapNhapKho chọn (SP / Giao DB).
        private string ResolveTmpTableForNote()
        {
            if (_cfg.Delivery.CoGear) return _cfg.Delivery.TmpTable;
            bool useGiaoDbTables = _isGiaoDb && _cfg.Delivery.CoConfigGiaoDB;
            bool isSP = useGiaoDbTables ? false : _isLoaiSP;
            return _cfg.Delivery.GetTmpTable(isSP, useGiaoDbTables);
        }

        public void LuuGhiChuTuLuoi(DataTable donHang)
        {
            DemandShippingSite("EDIT");
            _phieuRepo.LuuGhiChuVaoTmp(ResolveTmpTableForNote(), donHang);
        }

        public void LuuGhiChuMotDong(int stt, string note)
        {
            DemandShippingSite("EDIT");
            _phieuRepo.LuuGhiChuVaoTmp(ResolveTmpTableForNote(), stt, note);
        }
        public bool HasMesDeliveryReady(bool isSP)
        {
            DemandShippingSite("VIEW");
            if (_cfg.Delivery.CoGear || _cfg.Delivery.LoadTuBangRieng) return false;
            string site = AppSettingsSiteContext.Default.SiteCode;
            string kind = _isGiaoDb ? "DB" : (isSP ? "SP" : "NORMAL");
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            using (var cmd = new SqlCommand(@"
SELECT CASE WHEN EXISTS
(
 SELECT 1 FROM dbo.FVN_DeliveryTmpLine
 WHERE SiteCode=@site AND DeliveryKind=@kind AND CustomerNo=@customer
   AND STATUSDOC=N'OK' AND ISNULL(STATUS,N'NG')<>N'OK'
   AND NULLIF(LOT,N'') IS NOT NULL AND NULLIF(PartNo,N'') IS NOT NULL
) THEN 1 ELSE 0 END;", cn))
            {
                cmd.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                cmd.Parameters.Add("@kind", SqlDbType.VarChar, 20).Value = kind;
                cmd.Parameters.Add("@customer", SqlDbType.NVarChar, 30).Value = _cfg.CustomerNo;
                cn.Open();
                return Convert.ToInt32(cmd.ExecuteScalar()) == 1;
            }
        }

        public void TakeMesDeliveryLots(DataTable deliveryLines, bool isSP, string qrStream = "MAIN")
        {
            DemandShippingSite("CONFIRM");
            DemandLegacyDeliveryWriteAllowed("TakeMesDeliveryLots");
            if (_isGiaoDb) qrStream = "DB";
            if (_cfg.Delivery.CoGear || _cfg.Delivery.LoadTuBangRieng)
                throw new InvalidOperationException("Luồng Gear/YMVN và table-order chưa thuộc MES QR lot-taking.");
            if (qrStream != "MAIN" && qrStream != "DB")
                throw new InvalidOperationException("QrStream phải là MAIN hoặc DB.");
            if (deliveryLines == null || deliveryLines.Rows.Count == 0)
                throw new InvalidOperationException("Không có dòng đơn cần claim QR/ghép LOT.");

            string site = AppSettingsSiteContext.Default.SiteCode;
            string customer = _cfg.CustomerNo;
            string kind = _isGiaoDb || qrStream == "DB" ? "DB" : (isSP ? "SP" : "NORMAL");
            string legacyQrName = qrStream == "DB"
                ? (_cfg.Delivery.CoConfigGiaoDB ? _cfg.Delivery.DocQRTableGiaoDB : "DOCQRCODE_DB")
                : _cfg.Delivery.GetDocQRTable(isSP, false);
            string legacyQrTable = ValidateLegacyQrTable(legacyQrName);
            string canonicalQrTable = qrStream == "DB" ? "dbo.FVN_DocQrCodeDb" : "dbo.FVN_DocQrCode";
            using (var cn = new SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            {
                cn.Open();
                using (var tx = cn.BeginTransaction())
                {
                    foreach (DataRow line in deliveryLines.Rows)
                    {
                        // The loaded DB/order grid may include already-delivered rows.
                        // They are immutable history and must not be claimed a second time.
                        if (string.Equals(GetText(line, "STATUS"), "OK", StringComparison.OrdinalIgnoreCase)
                            || !string.IsNullOrWhiteSpace(GetText(line, "LOT")))
                            continue;
                        int stt = GetIntValue(line, "STT");
                        string customerPart = GetText(line, "MAHANG", "CUSTOMER_PART_NO", "CustomerPartNo");
                        int qty = GetIntValue(line, "SOLUONG", "QTY", "Quantity");
                        if (stt <= 0 || string.IsNullOrWhiteSpace(customerPart) || qty <= 0)
                            throw new InvalidOperationException("Dòng giao có STT/mã khách/số lượng không hợp lệ.");

                        using (var take = new SqlCommand("dbo.usp_FVN_Delivery_TakeLotAndMerge", cn, tx))
                        {
                            take.CommandType = CommandType.StoredProcedure;
                            take.Parameters.Add("@SiteCode", SqlDbType.NVarChar, 30).Value = site;
                            take.Parameters.Add("@DeliveryKind", SqlDbType.VarChar, 20).Value = kind;
                            take.Parameters.Add("@CustomerNo", SqlDbType.NVarChar, 30).Value = customer;
                            take.Parameters.Add("@CustomerPartNo", SqlDbType.NVarChar, 100).Value = customerPart;
                            take.Parameters.Add("@STT", SqlDbType.Int).Value = stt;
                            take.Parameters.Add("@DeliveryQty", SqlDbType.Int).Value = qty;
                            take.Parameters.Add("@QrStream", SqlDbType.VarChar, 10).Value = qrStream;
                            take.ExecuteNonQuery();
                        }

                        var qrStts = new List<int>();
                        using (var select = new SqlCommand(@"
SELECT STT FROM " + canonicalQrTable + @" WITH(UPDLOCK,HOLDLOCK)
WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind=@kind
  AND STTBAN=@deliveryStt AND MAHANGHVN=@customerPart AND KETQUA=N'DG'
ORDER BY QrRowId;", cn, tx))
                        {
                            select.Parameters.Add("@site", SqlDbType.NVarChar, 30).Value = site;
                            select.Parameters.Add("@customer", SqlDbType.NVarChar, 30).Value = customer;
                            select.Parameters.Add("@kind", SqlDbType.VarChar, 20).Value = kind;
                            select.Parameters.Add("@deliveryStt", SqlDbType.Int).Value = stt;
                            select.Parameters.Add("@customerPart", SqlDbType.NVarChar, 100).Value = customerPart;
                            using (var reader = select.ExecuteReader())
                                while (reader.Read())
                                    if (!reader.IsDBNull(0)) qrStts.Add(Convert.ToInt32(reader.GetValue(0)));
                        }
                        if (qrStts.Count == 0)
                            throw new InvalidOperationException("TakeLot đã chạy nhưng không tìm thấy QR canonical đã claim cho STT=" + stt + ".");

                        foreach (int qrStt in qrStts)
                        {
                            using (var updateLegacy = new SqlCommand(
                                "UPDATE " + legacyQrTable + " SET KETQUA=N'DG',STATUS=1,STTBAN=@deliveryStt,GIO=CONVERT(nvarchar(50),@deliveryStt) " +
                                "WHERE STT=@qrStt AND MAHANGHVN=@customerPart AND ISNULL(KETQUA,N'')<>N'DG';", cn, tx))
                            {
                                updateLegacy.Parameters.Add("@deliveryStt", SqlDbType.Int).Value = stt;
                                updateLegacy.Parameters.Add("@customerPart", SqlDbType.NVarChar, 100).Value = customerPart;
                                updateLegacy.Parameters.Add("@qrStt", SqlDbType.Int).Value = qrStt;
                                if (updateLegacy.ExecuteNonQuery() != 1)
                                    throw new InvalidOperationException("Không đồng bộ được trạng thái QR legacy STT=" + qrStt + " sau khi claim MES.");
                            }
                        }
                    }
                    tx.Commit();
                }
            }
        }

        private static string ValidateLegacyQrTable(string table)
        {
            if (string.IsNullOrWhiteSpace(table) || table.Any(ch => !(char.IsLetterOrDigit(ch) || ch == '_')))
                throw new InvalidOperationException("Tên bảng QR legacy không hợp lệ.");
            return "[dbo].[" + table + "]";
        }

        public void CapNhapKho(string gioGiaoFcc, string nhaMay, string gioMa = "")
        {
            DemandShippingSite("CONFIRM");
            DemandLegacyDeliveryWriteAllowed("CapNhapKho");
            _khoService.CapNhapKho(gioGiaoFcc, nhaMay, gioMa, _isLoaiSP, _isGiaoDb);
        }
        public DeliveryStockCommandResult ConfirmMesDeliveryStock(DeliveryStockCommand command) { DemandShippingSite("CONFIRM"); DemandLegacyDeliveryWriteAllowed(nameof(ConfirmMesDeliveryStock)); return _khoService.ConfirmMesDeliveryStock(command); }
        public DeliveryStockCommandResult ConfirmMesDeliveryStock(string customerNo, string deliveryKind, string qrStream, string performedBy) { DemandShippingSite("CONFIRM"); DemandLegacyDeliveryWriteAllowed(nameof(ConfirmMesDeliveryStock)); return _khoService.ConfirmMesDeliveryStock(customerNo, deliveryKind, qrStream, performedBy); }
        public void CapNhapKhoYMVN(string ngayGiao, string gioXuat, string nhaMay, DataTable donHang)
        {
            DemandShippingSite("CONFIRM");
            DemandLegacyDeliveryWriteAllowed("CapNhapKhoYMVN");
            _ymvnService.CapNhapKho(ngayGiao, gioXuat, nhaMay, donHang);
        }
        public void HoanThanhYMVN(bool isLoaiSP = false)
        {
            DemandShippingSite("CONFIRM");
            DemandLegacyDeliveryWriteAllowed("HoanThanhYMVN");
            _ymvnService.HoanThanh(isLoaiSP);
        }
        public List<string> GetDanhSachGioYMVN(string ngayXuatMDY) => _ymvnService.GetDanhSachGio(ngayXuatMDY);

        public List<string> GetGioDaGiao(string nhaMay, string ngayGiao)
        {
            DemandShippingSite("VIEW");
            DataTable history = _phieuRepo.LoadLuuPhieuCaNgay(nhaMay, ngayGiao);
            if (history == null || history.Rows.Count == 0) return new List<string>();
            return history.AsEnumerable()
                .Select(r => r.Table.Columns.Contains("GIOGIAO") ? r["GIOGIAO"]?.ToString().Trim() : "")
                .Where(g => !string.IsNullOrWhiteSpace(g))
                .SelectMany(g => g.Replace("H", "").Split(new[] { ',', '+' }, StringSplitOptions.RemoveEmptyEntries))
                .Select(NormalizeGio)
                .Where(g => !string.IsNullOrWhiteSpace(g))
                .Distinct(StringComparer.OrdinalIgnoreCase)
                .ToList();
        }

        public void UploadMilkrunSP(DataTable donHang, string ngayGiao) { DemandShippingSite("EDIT"); DemandLegacyDeliveryWriteAllowed(nameof(UploadMilkrunSP)); _ymvnService.UploadMilkrunSP(donHang, ngayGiao); }
        public void SyncPhieuTuBangRiengChoDocQR(DataTable donHang, string ngayGiao, List<string> checkedGios = null) { DemandShippingSite("EDIT"); DemandLegacyDeliveryWriteAllowed(nameof(SyncPhieuTuBangRiengChoDocQR)); _ymvnService.SyncPhieuTuBangRiengChoDocQR(donHang, ngayGiao, checkedGios); }

        private static string NormalizeGio(string gio)
        {
            if (string.IsNullOrWhiteSpace(gio)) return "";
            string s = gio.Replace("H", "").Trim();
            int colon = s.IndexOf(':');
            if (colon >= 0) s = s.Substring(0, colon);
            int value;
            if (!int.TryParse(s, out value)) return "";
            return value.ToString("00");
        }

        private void EnrichSttHop(DataTable donHangIFS)
        {
            if (donHangIFS == null || donHangIFS.Rows.Count == 0) return;
            var maHangList = donHangIFS.AsEnumerable().Select(r => r["MAHANG"].ToString().Trim()).Where(m => !string.IsNullOrEmpty(m)).Distinct().ToList();
            Dictionary<string, int> qcDict = _phieuRepo.GetQcDongGoiBatch(maHangList);
            for (int i = 0; i < donHangIFS.Rows.Count; i++)
            {
                DataRow row = donHangIFS.Rows[i];
                row["STT"] = (i + 1).ToString();
                string maHang = row["MAHANG"].ToString().Trim();
                int slGiao = Convert.ToInt32(row["SOLUONG"]);
                if (qcDict.TryGetValue(maHang, out int qcDg) && qcDg > 0)
                {
                    int hop = slGiao / qcDg;
                    if (slGiao % qcDg > 0) hop++;
                    row["HOP"] = hop.ToString();
                }
            }
        }

        public static int TinhSoHop(int soLuong, int qcDongGoi) { if (qcDongGoi <= 0) return 0; int hop = soLuong / qcDongGoi; if (soLuong % qcDongGoi > 0) hop++; return hop; }
        public DataTable GetDanhSachLotTuKho(string maHang) { DemandShippingSite("VIEW"); return _phieuRepo.GetDanhSachLotTuKho(maHang); }
        public void NhapLotThuCong(int stt, string lotNo, string tenbang) { DemandShippingSite("EDIT"); DemandLegacyDeliveryWriteAllowed(nameof(NhapLotThuCong)); _phieuRepo.CapNhapLotTmpPhieu(stt, lotNo, GetTenBan()); }

        private OrderLoadContext CreateOrderLoadContext(DateTime ngayGiao, string nhaMay, string gioFcc, string gioFccMoTa, int addNm, bool isMayBanQR, bool isBanQR, List<string> checkedGios, bool isLoaiSP, long loadRequestId)
        {
            return new OrderLoadContext
            {
                Cfg = _cfg,
                NgayGiao = ngayGiao,
                NhaMay = nhaMay,
                AddNm = addNm,
                GioFcc = gioFcc,
                GioFccMoTa = gioFccMoTa,
                Category = isLoaiSP ? OrderCategory.SP : OrderCategory.MP,
                Source = _cfg.Delivery.LoadTuBangRieng ? OrderSourceKind.TableOrder : OrderSourceKind.IFS,
                MachineRole = isMayBanQR ? MachineRole.DuocBanQR : MachineRole.ChiXem,
                IsBanQR = isBanQR,
                CheckedGios = checkedGios ?? new List<string>(),
                IfsDataDaLoc = null,
                IfsLoadError = null,
                LoadRequestId = loadRequestId
            };
        }
        /// <summary>
        /// Once an order is bound to a persisted MES DeliverySession, all legacy
        /// QR/stock/confirm writers are forbidden. Session execution must use
        /// ScanAndAllocate, Preflight and atomic Confirm/Post on the server.
        /// UI button disabling is not sufficient to protect the inventory ledger.
        /// </summary>
        private void DemandLegacyDeliveryWriteAllowed(string operation)
        {
            LegacyDeliverySessionWriteGuard.DemandAllowed(LatestLoadedDeliverySession, operation);
        }

        private void DemandShippingSite(string action)
        {
            if (_stockMovement == null)
                throw new InvalidOperationException("Thiếu IStockMovementService để xác định SiteCode và kiểm tra phạm vi giao hàng.");
            AuthorizationGuard.DemandActionAndScope("SHIPPING.DISPATCH", action,
                "SITE", _stockMovement.SiteCode, _stockMovement.SiteCode);
        }

    }
}