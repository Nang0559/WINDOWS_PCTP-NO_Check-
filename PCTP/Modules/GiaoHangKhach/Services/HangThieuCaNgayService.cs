using PCTP.Domain.Interfaces;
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

            // 5. Tồn kho hiện tại — batch 1 query, không N+1.
            // MAHANG là mã KHÁCH; tồn theo mã NHÀ MÁY của Site (Cross Reference -> Sales Part -> Inventory Part, migration 101).
            var maHangList = canGiao.Select(x => x.MaHang).Distinct().ToList();
            var resolver = new DeliveryStockPartResolver();
            string site = AppSettingsSiteContext.Default.SiteCode;
            var resolved = resolver.ResolveMany(site, cfg.CustomerNo, maHangList);
            var tonMap = resolver.StockOnHand(site, resolved.Values.Where(x => x.IsUsable).Select(x => x.StockPartNo), false);
            foreach (var bad in resolved.Values.Where(x => !x.IsUsable))
                System.Diagnostics.Trace.TraceWarning("TinhHangThieuCaNgay: " + bad.Message);
            Func<string, string> stockKey = m => resolved.TryGetValue(m, out StockPartResolution r) && r.IsUsable ? "F:" + r.StockPartNo : "C:" + m;

            // 6. Phân bổ FIFO theo giờ để xác định phần thực sự còn thiếu.
            DataTable result = BuildEmptyResult();
            foreach (var maHangGroup in canGiao.GroupBy(x => stockKey(x.MaHang)))
            {
                int tonConLai = 0;
                if (maHangGroup.Key.StartsWith("F:", StringComparison.Ordinal))
                    tonMap.TryGetValue(maHangGroup.Key.Substring(2), out tonConLai);

                foreach (var dong in maHangGroup.OrderBy(x => x.Gio, StringComparer.OrdinalIgnoreCase))
                {
                    int slDuocCap = Math.Min(dong.SlConLai, Math.Max(tonConLai, 0));
                    int slThieu = dong.SlConLai - slDuocCap;
                    tonConLai -= slDuocCap;

                    if (slThieu > 0)
                        result.Rows.Add(dong.MaHang, dong.Gio, dong.SlConLai, slThieu);
                }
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
