using PCTP.Domain.Interfaces;
using PCTP.Modules.GiaoHangKhach;
using PCTP.FuctionMain;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.OrderLoading;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Shared.Common;
using PCTP.Shared.Enums;
using PCTP.Shared.Helpers;
using PCTP.Shared.Models;
using PCTP.VIEWSTOCK.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Worklist "hàng còn thiếu cả ngày".
    ///
    /// Order source phải đi cùng CustomerConfig giống pipeline HVN_PGH:
    /// - LoadTuBangRieng = false: IFS là source đơn hàng.
    /// - LoadTuBangRieng = true: TableOrder là source đơn hàng.
    ///
    /// Trạng thái pending được tính từ source Order - LUUPHIEUGIAOHANG,
    /// sau đó mới phân bổ tồn kho theo giờ/FIFO để tạo Worklist.
    /// Không query trực tiếp bảng của form YMVN legacy (xem WMS_LEGACY_FILE_CLASSIFICATION.md).
    /// </summary>
    public sealed class HangThieuCaNgayService : IHangThieuCaNgayService
    {
        private readonly IIFSRepository _ifsRepo;
        private readonly IPhieuLuuTruRepository _luuTruRepo;
        private readonly PhieuSqlExecutor _db;
        private readonly IOrderSourceFactory _orderSourceFactory;

        public HangThieuCaNgayService(
            IIFSRepository ifsRepo,
            IPhieuLuuTruRepository luuTruRepo,
            PhieuSqlExecutor db,
            IOrderSourceFactory orderSourceFactory)
        {
            _ifsRepo = ifsRepo ?? throw new ArgumentNullException(nameof(ifsRepo));
            _luuTruRepo = luuTruRepo ?? throw new ArgumentNullException(nameof(luuTruRepo));
            _db = db ?? throw new ArgumentNullException(nameof(db));
            _orderSourceFactory = orderSourceFactory ?? throw new ArgumentNullException(nameof(orderSourceFactory));
        }

        public DataTable TinhHangThieuCaNgay(
            DateTime ngayGiao, string nhaMay, int addNm, CustomerConfig cfg)
        {
            if (cfg == null)
                throw new ArgumentNullException(nameof(cfg));
            if (string.IsNullOrWhiteSpace(cfg.CustomerNo))
                throw new InvalidOperationException("Chưa cấu hình CustomerNo cho Site; không thể tính tồn theo mapping khách hàng.");

            // 1. Source Order phải giống HVN_PGH/PhieuLoadService.
            //    Không còn hard-code IFS cho Worklist khi customer dùng TableOrder.
            DataTable donHangNgay = LoadOrderSourceCaNgay(ngayGiao, nhaMay, addNm, cfg);

            // 2. Đã giao cả ngày — LUUPHIEUGIAOHANG là delivery ledger hiện tại.
            DataTable daGiaoNgay = _luuTruRepo.LoadLuuPhieuCaNgay(
                nhaMay, ngayGiao.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture));

            // 3. Gộp đã giao theo (MAHANG, GIOGIAO) chuẩn hoá.
            var daGiaoMap = daGiaoNgay.AsEnumerable()
                .GroupBy(r => (
                    MaHang: r["MAHANG"]?.ToString().Trim() ?? "",
                    Gio: GioHelper.NormalizeGio(r["GIOGIAO"]?.ToString())))
                .ToDictionary(
                    g => g.Key,
                    g => g.Sum(r => DbValueHelper.SafeInt(r["SOLUONG"])));

            // 4. Pending = Order quantity - Delivered quantity.
            //    Status "đã giao đủ" không vào Worklist; giao thiếu mới vào Worklist.
            var canGiao = new List<(string MaHang, string Gio, int SlConLai)>();
            foreach (DataRow row in donHangNgay.Rows)
            {
                string maHang = row["MAHANG"]?.ToString().Trim() ?? "";
                if (string.IsNullOrEmpty(maHang))
                    continue;

                string gio = GioHelper.NormalizeGio(row["GIOGIAO"]?.ToString());
                int slDat = DbValueHelper.SafeInt(row["SOLUONG"]);

                daGiaoMap.TryGetValue((maHang, gio), out int slDaGiao);
                int slConLai = slDat - slDaGiao;
                if (slConLai > 0)
                    canGiao.Add((maHang, gio, slConLai));
            }

            if (canGiao.Count == 0)
                return BuildEmptyResult();

            // 5. Tồn khả dụng theo tập mã nhà máy hợp lệ của mỗi mã khách.
            // Đây là tổng cung ứng để preview hàng thiếu; không chốt biến thể.
            // Khi quét FCC, PartNo thực tế được chốt riêng và giao/FIFO/trừ kho theo đúng PartNo đó.
            var maHangList = canGiao.Select(x => x.MaHang).Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var resolver = new DeliveryStockPartResolver();
            string site = AppSettingsSiteContext.Default.SiteCode;
            Func<string, string> normalizeCustomerPart = value => (value ?? string.Empty).Trim()
                .Replace("-", string.Empty).Replace(" ", string.Empty).ToUpperInvariant();

            var candidatesByCustomerPart = new Dictionary<string, List<string>>(StringComparer.OrdinalIgnoreCase);
            var reasonByCustomerPart = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            foreach (string customerPart in maHangList)
            {
                string key = normalizeCustomerPart(customerPart);
                if (candidatesByCustomerPart.ContainsKey(key)) continue;
                var allCandidates = resolver.ResolveCandidates(site, cfg.CustomerNo, customerPart);
                var usable = allCandidates.Where(x => x.IsUsable)
                    .Select(x => x.StockPartNo).Where(x => !string.IsNullOrWhiteSpace(x))
                    .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
                candidatesByCustomerPart[key] = usable;
                var invalid = allCandidates.Where(x => !x.IsUsable).ToList();
                if (usable.Count == 0)
                    reasonByCustomerPart[key] = resolver.Resolve(site, cfg.CustomerNo, customerPart).Message;
                else if (invalid.Count > 0)
                    reasonByCustomerPart[key] = "Cảnh báo: biến thể chưa được tính tồn do mapping/quy đổi chưa hợp lệ: " +
                        string.Join("; ", invalid.Select(x => x.StockPartNo + " [" + x.QtyConversion +
                            (x.CatalogCount > 1 ? ", CatalogNo không duy nhất" : "") + "]").Distinct(StringComparer.OrdinalIgnoreCase)) +
                        ". Xác nhận IFS trước khi giao.";
            }

            var allFactoryParts = candidatesByCustomerPart.Values.SelectMany(x => x)
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var fifoLots = new DeliveryStockResolverFifo().Load(site, allFactoryParts);

            var groupedPending = canGiao.GroupBy(x => new
                {
                    CustomerKey = normalizeCustomerPart(x.MaHang),
                    x.Gio
                })
                .Select(g => new
                {
                    MaHang = g.First().MaHang,
                    g.Key.CustomerKey,
                    g.Key.Gio,
                    Qty = g.Sum(x => x.SlConLai)
                })
                .OrderBy(x => x.Gio, StringComparer.OrdinalIgnoreCase)
                .ThenBy(x => x.CustomerKey, StringComparer.OrdinalIgnoreCase)
                .ToList();

            // Allocate the preview from the shared lot-level pool in FIFO LOT order.
            // This is still a planning estimate; FCC label selects the actual variant before posting.
            DataTable result = BuildEmptyResult();
            foreach (var line in groupedPending)
            {
                List<string> parts;
                reasonByCustomerPart.TryGetValue(line.CustomerKey, out string warning);
                if (!candidatesByCustomerPart.TryGetValue(line.CustomerKey, out parts) || parts.Count == 0)
                {
                    result.Rows.Add(line.MaHang, line.Gio, line.Qty, line.Qty,
                        string.IsNullOrWhiteSpace(warning) ? "Không có Inventory Part hợp lệ để tính tồn." : warning);
                    continue;
                }

                var partSet = new HashSet<string>(parts, StringComparer.OrdinalIgnoreCase);
                int available = fifoLots.Where(x => partSet.Contains(x.PartNo)).Sum(x => Math.Max(x.AvailableQty, 0));
                int allocated = Math.Min(line.Qty, available);
                int remainingToAllocate = allocated;
                foreach (var lot in fifoLots.Where(x => partSet.Contains(x.PartNo)))
                {
                    if (remainingToAllocate <= 0) break;
                    int take = Math.Min(lot.AvailableQty, remainingToAllocate);
                    lot.AvailableQty -= take;
                    remainingToAllocate -= take;
                }

                int shortage = line.Qty - allocated;
                if (shortage > 0 || !string.IsNullOrWhiteSpace(warning))
                    result.Rows.Add(line.MaHang, line.Gio, line.Qty, shortage, warning ?? string.Empty);
            }

            return result;
        }

        private DataTable LoadOrderSourceCaNgay(
            DateTime ngayGiao,
            string nhaMay,
            int addNm,
            CustomerConfig cfg)
        {
            var context = new OrderLoadContext
            {
                Cfg = cfg,
                NgayGiao = ngayGiao,
                NhaMay = nhaMay,
                AddNm = addNm,
                GioFcc = string.Empty,
                GioFccMoTa = string.Empty,
                Category = OrderCategory.MP,
                Source = cfg.Delivery.LoadTuBangRieng
                    ? OrderSourceKind.TableOrder
                    : OrderSourceKind.IFS,
                MachineRole = MachineRole.ChiXem,
                IsBanQR = false,
                CheckedGios = new List<string>(),
                IfsDataDaLoc = null,
                IfsLoadError = null
            };

            var source = _orderSourceFactory.GetSource(context);
            var result = source.Load(context);
            return result?.Orders ?? new DataTable();
        }

        private static DataTable BuildEmptyResult()
        {
            var dt = new DataTable();
            dt.Columns.Add("MH", typeof(string));
            dt.Columns.Add("GIOGIAO", typeof(string));
            dt.Columns.Add("SLGIAO", typeof(int));
            dt.Columns.Add("SLTHIEU", typeof(int));
            dt.Columns.Add("NGUYENNHAN", typeof(string));
            return dt;
        }
    }
}
