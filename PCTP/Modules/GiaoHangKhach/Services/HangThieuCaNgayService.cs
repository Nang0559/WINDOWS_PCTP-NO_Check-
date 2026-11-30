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
            foreach (string customerPart in maHangList)
            {
                string key = normalizeCustomerPart(customerPart);
                if (candidatesByCustomerPart.ContainsKey(key)) continue;
                var candidates = resolver.ResolveCandidates(site, cfg.CustomerNo, customerPart)
                    .Where(x => x.IsUsable)
                    .Select(x => x.StockPartNo)
                    .Where(x => !string.IsNullOrWhiteSpace(x))
                    .Distinct(StringComparer.OrdinalIgnoreCase)
                    .ToList();
                candidatesByCustomerPart[key] = candidates;
                if (candidates.Count == 0)
                {
                    var unresolved = resolver.Resolve(site, cfg.CustomerNo, customerPart);
                    System.Diagnostics.Trace.TraceWarning("TinhHangThieuCaNgay: " + unresolved.Message);
                }
            }

            var allFactoryParts = candidatesByCustomerPart.Values.SelectMany(x => x)
                .Distinct(StringComparer.OrdinalIgnoreCase).ToList();
            var stockOnHand = resolver.StockOnHand(site, allFactoryParts, false);
            // Stock pool keyed by factory PartNo prevents duplicate counting when customer codes overlap.
            // Candidate order is only for shortage simulation; it never writes or chooses the real delivery PartNo.
            var stockRemaining = new Dictionary<string, int>(stockOnHand, StringComparer.OrdinalIgnoreCase);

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

            // 6. Consume the simulated pool across the order worklist; report shortage against total allowed stock.
            DataTable result = BuildEmptyResult();
            foreach (var line in groupedPending)
            {
                List<string> parts;
                if (!candidatesByCustomerPart.TryGetValue(line.CustomerKey, out parts) || parts.Count == 0)
                {
                    result.Rows.Add(line.MaHang, line.Gio, line.Qty, line.Qty);
                    continue;
                }

                int available = parts.Sum(p => stockRemaining.TryGetValue(p, out int qty) ? Math.Max(qty, 0) : 0);
                int allocated = Math.Min(line.Qty, available);
                int remainingToAllocate = allocated;
                foreach (string partNo in parts.OrderBy(x => x, StringComparer.OrdinalIgnoreCase))
                {
                    if (remainingToAllocate <= 0) break;
                    int onHand;
                    if (!stockRemaining.TryGetValue(partNo, out onHand)) onHand = 0;
                    int take = Math.Min(Math.Max(onHand, 0), remainingToAllocate);
                    stockRemaining[partNo] = onHand - take;
                    remainingToAllocate -= take;
                }

                int shortage = line.Qty - allocated;
                if (shortage > 0)
                    result.Rows.Add(line.MaHang, line.Gio, line.Qty, shortage);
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
            return dt;
        }
    }
}
