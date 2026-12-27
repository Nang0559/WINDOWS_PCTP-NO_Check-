using PCTP.Domain.Interfaces;
using PCTP.FuctionMain;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.OrderLoading;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Modules.GiaoHangKhach.WorkingState;
using PCTP.Shared.Enums;
using PCTP.Shared.Models;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>Load đơn bị chặn hẳn: không hiển thị phiếu, không cho ghi theo luồng cũ.</summary>
    public sealed class DeliveryLoadBlockedException : InvalidOperationException
    {
        public DeliveryLoadBlockedException(string message, Exception inner) : base(message, inner) { }
    }

    /// <summary>
    /// Phase 5/6: orchestration của pipeline load phiếu giao hàng.
    /// Source lấy dữ liệu nguồn; WorkingState quản lý TMP/DOCQR.
    /// Service trả về OrderLoadResult và không publish EventBus/UI.
    /// </summary>
    public sealed class PhieuLoadService : IPhieuLoadService
    {
        private readonly IPhieuRepository _phieuRepo;
        private readonly LegacyHvnPghDeliverySnapshotAdapter _legacySnapshot;
        private readonly IIFSRepository _ifsRepo;
        private readonly IOrderSourceFactory _orderSourceFactory;
        private readonly IRowCategoryFilter _rowCategoryFilter;
        private readonly IDeliveryWorkingState _workingState;
        private readonly CustomerConfig _cfg;
        private readonly string _tenBan;
        private readonly DeliverySessionLoadCoordinator _sessionCoordinator;
        private readonly string _siteCode;

        public PhieuLoadService(IPhieuRepository phieuRepo, IIFSRepository ifsRepo, IOrderSourceFactory orderSourceFactory, IRowCategoryFilter rowCategoryFilter, IDeliveryWorkingState workingState, CustomerConfig cfg, string tenBan, DeliverySessionLoadCoordinator sessionCoordinator = null, string siteCode = null)
        {
            _phieuRepo = phieuRepo ?? throw new ArgumentNullException(nameof(phieuRepo));
            _legacySnapshot = new LegacyHvnPghDeliverySnapshotAdapter(_phieuRepo);
            _ifsRepo = ifsRepo ?? throw new ArgumentNullException(nameof(ifsRepo));
            _orderSourceFactory = orderSourceFactory ?? throw new ArgumentNullException(nameof(orderSourceFactory));
            _rowCategoryFilter = rowCategoryFilter ?? throw new ArgumentNullException(nameof(rowCategoryFilter));
            _workingState = workingState ?? throw new ArgumentNullException(nameof(workingState));
            _cfg = cfg ?? throw new ArgumentNullException(nameof(cfg));
            _tenBan = tenBan;
            _sessionCoordinator = sessionCoordinator;
            _siteCode = siteCode;
        }

        private bool IsSessionOnly(OrderLoadContext context)
            => _cfg.Delivery.LoadTuBangRieng && !_cfg.Delivery.CoGear && context.Source != OrderSourceKind.GiaoDB;

        private static bool IsLegacyShippedRejection(Exception ex)
        {
            for (; ex != null; ex = ex.InnerException)
                if (ex is SqlException sql && sql.Number == 68430) return true;
            return false;
        }

        public OrderLoadResult Load(OrderLoadContext context)
        {
            ValidateContext(context);
            OrderLoadResult result;
            switch (context.Source)
            {
                case OrderSourceKind.IFS: result = LoadFromIfs(context); break;
                case OrderSourceKind.TableOrder: result = LoadFromTableOrder(context); break;
                case OrderSourceKind.GiaoDB: result = LoadFromGiaoDb(context); break;
                default: throw new ArgumentOutOfRangeException(nameof(context.Source));
            }

            if (_sessionCoordinator == null && IsSessionOnly(context))
                throw new DeliveryLoadBlockedException("Đơn upload bắt buộc đi MES Delivery Session nhưng phiên MES chưa được cấu hình.", null);

            // Do not recreate a session while the QR station is reloading an
            // already active in-memory QR order. Fresh order loads get a durable
            // session only after every part has a unique approved IFS mapping.
            if (_sessionCoordinator != null && !context.SuppressDeliverySessionCreation && result != null && !result.IsQr
                && result.Orders != null && result.Orders.Rows.Count > 0)
            {
                try
                {
                    string hour = context.Category == OrderCategory.SP || _cfg.Delivery.LoadTheoNgay
                        ? string.Empty : context.GioFcc;
                    // Máy đọc QR tải lại phiếu (vd. quay lại giờ A sau khi làm giờ B): dùng lại phiên PREPARING
                    // đang giữ tem/tồn của giờ đó, không tạo phiên trùng.
                    DeliverySessionContext session = context.MachineRole == MachineRole.DuocBanQR
                        ? _sessionCoordinator.TryResume(_siteCode, _cfg.CustomerNo, context.Category,
                            context.Source, context.NgayGiao, hour)
                        : null;
                    if (session == null)
                        session = _sessionCoordinator.Create(
                            result.Orders, _siteCode, _cfg.CustomerNo, context.Category,
                            context.Source, context.NgayGiao, hour);
                    result.DeliverySession = session;
                    // View terminals switch to the canonical read model immediately.
                    // QR terminals retain their existing scan grid until the session
                    // execution UI is explicitly entered.
                    if (context.MachineRole != MachineRole.DuocBanQR || result.LegacyStagingSkipped)
                    {
                        result.Orders = _sessionCoordinator.LoadReadModel(session);
                        // Giữ nguyên caption phiếu do BuildOrderCaption dựng (khách / nhà máy / giờ giao).
                        // Mã phiên MES không phải thông tin nghiệp vụ của phiếu: hiển thị ở tiêu đề form (SetDeliverySessionInfo).
                    }
                }
                catch (Exception ex)
                {
                    // Đơn đã giao ở đường cũ (413) hoặc đơn upload (không có staging MES): chặn hẳn, không fallback.
                    bool shippedByLegacy = IsLegacyShippedRejection(ex);
                    if (shippedByLegacy || IsSessionOnly(context))
                        throw new DeliveryLoadBlockedException((shippedByLegacy
                            ? "ĐƠN ĐÃ GIAO Ở LUỒNG CŨ, không được giao lại. "
                            : "Đơn upload bắt buộc đi MES Delivery Session nhưng không tạo được phiên. ") + ex.Message, ex);
                    // A session may have been persisted before a read-model fetch
                    // failed. Do not mark it active for this load; it remains
                    // discoverable in the picker and can be reopened safely.
                    result.DeliverySession = null;
                    result.DeliverySessionWarning = "Chưa hoàn tất mở MES Delivery Session: " + ex.Message;
                    result.Warning = string.IsNullOrWhiteSpace(result.Warning)
                        ? result.DeliverySessionWarning
                        : result.Warning + Environment.NewLine + result.DeliverySessionWarning;
                }
            }
            return result;
        }

        private OrderLoadResult LoadFromIfs(OrderLoadContext context)
        {
            DateTime dt = context.NgayGiao;
            string ngayGiaoSP = dt.ToString("yyyy-MM-dd", System.Globalization.CultureInfo.InvariantCulture);
            string ngayXuat = dt.ToString("ddMMyyyy", System.Globalization.CultureInfo.InvariantCulture);
            bool isSP = context.Category == OrderCategory.SP;

            // SP for 100001 is loaded by date only. MP's selected hour must
            // never be reused for the SP query.
            string gioFccSP = isSP ? "" : (_cfg.Delivery.LoadTheoNgay ? "" : context.GioFcc);
            string gioMoTaSP = isSP ? "Tất cả ca" : (_cfg.Delivery.LoadTheoNgay ? "Tất cả ca" : context.GioFccMoTa);
            string tmpTable = _cfg.Delivery.GetTmpTable(isSP);
            string docQRTable = _cfg.Delivery.GetDocQRTable(isSP);
            string caption = BuildOrderCaption(context, gioMoTaSP);

            if (context.MachineRole == MachineRole.DuocBanQR && context.IsBanQR)
            {
                int demQR = SWLog.Measure("1. CountDocQRCode", () => _phieuRepo.CountDocQRCode(docQRTable));
                if (demQR > 0)
                {
                    DataTable donHangQr = SWLog.Measure("2. LoadPhieuDocQR", () => _workingState.LoadFromQr(context));
                    bool coMaNG = !_cfg.Delivery.CoGear && _phieuRepo.CheckCoMaNG(tmpTable);
                    return BuildResult(context, donHangQr, new DataTable(), caption, coMaNG, false, null, true);   // ← thêm new DataTable()
                }
            }

            OrderSourceResult sourceResult = _orderSourceFactory.GetSource(context).Load(context);
            DataTable donHangIFS = sourceResult.Orders ?? new DataTable();
            if (_cfg.Delivery.CoLoaiSP)
                donHangIFS = _rowCategoryFilter.Filter(donHangIFS, context.Category, _cfg);
            SWLog.Measure($"3. EnrichSttHop ({donHangIFS.Rows.Count})", () => EnrichSttHop(donHangIFS));

            if (context.MachineRole == MachineRole.DuocBanQR)
            {
                if (_sessionCoordinator != null)
                {
                    // MES Delivery Session is the working state of the QR station as well.
                    // Do not call the legacy staging SP (not deployed on the migrated DB);
                    // Load() creates the durable session from these exact source rows and
                    // swaps the grid to the session read model.
                    OrderLoadResult sessionFirst = BuildResult(context, donHangIFS, new DataTable(), caption, false,
                        HasRows(sourceResult.Difference), sourceResult.Warning, false);
                    sessionFirst.LegacyStagingSkipped = true;
                    return sessionFirst;
                }
                DataTable donHang = SWLog.Measure("4. SaveFromSource [IFS→TMP]", () => _workingState.SaveFromSource(context, donHangIFS, "Usp_Qrcode_LOAD_PHIEU_DOCQR2405"));
                bool coMaNG = !_cfg.Delivery.CoGear && _phieuRepo.CheckCoMaNG(tmpTable);
                return BuildResult(context, donHang, new DataTable(), caption, coMaNG, HasRows(sourceResult.Difference), sourceResult.Warning, false);   // ← thêm new DataTable()
            }

            // VIEW terminal now consumes the source rows directly. Session creation
            // below resolves each customer code through IFS and replaces this table
            // with the persisted MES read model. No host snapshot validation/load
            // is performed on the View order-loading path.
            return BuildResult(context, donHangIFS, new DataTable(), caption, false,
                HasRows(sourceResult.Difference), sourceResult.Warning, false);
        }

        private OrderLoadResult LoadFromTableOrder(OrderLoadContext context)
        {
            PrepareIfsBaseline(context);
            bool noSelectedYmvHours = _cfg.Delivery.CoGear &&
                (context.CheckedGios == null || context.CheckedGios.Count == 0);
            string gioMoTa = context.CheckedGios != null && context.CheckedGios.Count > 0
                ? string.Join("+", context.CheckedGios) + "H"
                : string.Empty;
            bool isSP = context.Category == OrderCategory.SP;
            string docQRTable = _cfg.Delivery.GetDocQRTable(isSP);
            bool isQrMachine = context.MachineRole == MachineRole.DuocBanQR;
            if (isQrMachine && context.IsBanQR)
            {
                int demQR = _phieuRepo.CountDocQRCode(docQRTable);
                if (demQR > 0)
                {
                    DataTable dangDoc = _workingState.LoadCurrentOrder(context);
                    // TMP không lưu HOP (tính lúc nạp đơn) → tính lại, KHÔNG đổi STT để còn khớp dòng trong TMP.
                    if (_cfg.Delivery.CoGear) FillHopTuQuyCach(dangDoc);
                    return BuildTableResult(context, dangDoc, gioMoTa, false, isQrData: true);
                }
            }
            OrderSourceResult sourceResult = _orderSourceFactory.GetSource(context).Load(context);
            DataTable donHang = sourceResult.Orders ?? new DataTable();

            // YMVN: QCDG từ Purchase_Order_YMVN là sức chứa theo xe, không phải
            // quy cách hộp. HOP phải được tính lại từ B20Item.MinCloseQty giống master.
            if (_cfg.Delivery.CoGear && donHang.Rows.Count > 0)
                SWLog.Measure($"EnrichSttHop YMVN ({donHang.Rows.Count})", () => EnrichSttHop(donHang));

            // Selected time slots are the authoritative scope. An empty selection
            // produces an empty snapshot, never an unfiltered/all-hours order set.
            if (noSelectedYmvHours)
                donHang.Clear();

            if (_cfg.Delivery.CoGear && !isSP && isQrMachine)
            {
                // MP QR/Hoàn thành/Gear validator must all consume the same exact
                // selected rows displayed in the grid. Replace atomically so a
                // previous checkbox selection cannot remain in TMP.
                _phieuRepo.ReplaceTmpRows(_cfg.Delivery.GetTmpTable(false), donHang);
            }
            else if (_cfg.Delivery.CoGear && !isSP)
            {
                // MP view terminals keep their own machine-specific snapshot and
                // must never modify the shared QR TMP table.
                if (string.IsNullOrWhiteSpace(_tenBan))
                    throw new InvalidOperationException(
                        "YMVN máy VIEW chưa được cấp tên bảng snapshot theo máy (TMPPHIEUGIAOHANGView_*).");

                _phieuRepo.PushIfsSnapshot(_tenBan, donHang);
            }

            // Cột XE của lưới phải có giá trị như phiếu in. Tính SAU khi đã ghi TMP/snapshot ở trên
            // để không làm đổi schema bảng snapshot (DropCreate theo cột của donHang).
            if (_cfg.Delivery.CoGear)
                FillXeTuQcdg(donHang);

            return BuildTableResult(context, donHang, gioMoTa, HasRows(sourceResult.Difference), sourceResult.Warning);
        }

        private OrderLoadResult BuildTableResult(OrderLoadContext context, DataTable donHang, string gioMoTa, bool hasDifference, string warning = null, bool isQrData = false)
        {
            bool isSP = context.Category == OrderCategory.SP;
            DataTable hangThieu = _phieuRepo.TinhHangThieuTuDonHang(donHang, _cfg.CustomerNo) ?? new DataTable();
            string caption = BuildOrderCaption(context, gioMoTa);
            return BuildResult(context, donHang, hangThieu, caption, false, hasDifference, warning ?? context.IfsLoadError, isQrData);
        }

        private OrderLoadResult LoadFromGiaoDb(OrderLoadContext context)
        {
            OrderSourceResult sourceResult = _orderSourceFactory.GetSource(context).Load(context);
            return BuildResult(context, sourceResult.Orders ?? new DataTable(), new DataTable(), string.Empty, false, HasRows(sourceResult.Difference), sourceResult.Warning, context.IsBanQR);
        }

        private OrderLoadResult BuildResult(OrderLoadContext context, DataTable orders, DataTable hangThieu, string caption, bool hasMaNG, bool hasDifference, string warning, bool isQr)
        {
            return new OrderLoadResult { Orders = orders ?? new DataTable(), HangThieu = hangThieu ?? new DataTable(), HasMaNG = hasMaNG, HasDifference = hasDifference, Source = context.Source, Category = context.Category, Caption = caption ?? string.Empty, Warning = warning, IsQr = isQr, LoadRequestId = context.LoadRequestId };
        }

        private void PrepareIfsBaseline(OrderLoadContext context)
        {
            string ifsTable = _cfg.Delivery.GetIfsTable(context.Category == OrderCategory.SP);
            string ngayXuatIFS = context.NgayGiao.ToString("ddMMyyyy", System.Globalization.CultureInfo.InvariantCulture);
            try
            {
                DataTable ifsData = _ifsRepo.GetFullCustomerOrder(ngayXuatIFS, _cfg);
                _legacySnapshot.PushSnapshot(ifsTable, ifsData);
                DataTable ifsScoped = ifsData;
                if (_cfg.Delivery.CoGear) ifsScoped = GioRowFilter.Filter(ifsScoped, context.CheckedGios ?? new List<string>());
                if (_cfg.Delivery.CoLoaiSP) ifsScoped = _rowCategoryFilter.Filter(ifsScoped, context.Category, _cfg);
                context.IfsDataDaLoc = ifsScoped;
                context.IfsLoadError = null;
            }
            catch (Exception ex)
            {
                System.Diagnostics.Debug.WriteLine($"[PhieuLoadService] Lỗi đồng bộ IFS snapshot: {ex.Message}");
                context.IfsDataDaLoc = null;
                context.IfsLoadError = "⚠ Không kết nối được IFS để so sánh lệch (dữ liệu đơn hàng chính vẫn hiển thị bình thường). Chi tiết: " + ex.Message;
            }
        }

        // Chỉ tính cột HOP theo B20Item.MinCloseQty (cùng công thức EnrichSttHop), giữ nguyên STT của dòng.
        private void FillHopTuQuyCach(DataTable donHang)
        {
            if (donHang == null || donHang.Rows.Count == 0 || !donHang.Columns.Contains("MAHANG") || !donHang.Columns.Contains("SOLUONG")) return;
            if (!donHang.Columns.Contains("HOP")) donHang.Columns.Add("HOP", typeof(string));

            var maHangList = donHang.AsEnumerable().Select(r => Convert.ToString(r["MAHANG"]).Trim()).Where(m => m.Length > 0).Distinct().ToList();
            Dictionary<string, int> qcDict = _phieuRepo.GetQcDongGoiBatch(maHangList);

            foreach (DataRow row in donHang.Rows)
            {
                int slGiao;
                if (!int.TryParse(Convert.ToString(row["SOLUONG"]), out slGiao)) continue;
                int qcDg;
                if (!qcDict.TryGetValue(Convert.ToString(row["MAHANG"]).Trim(), out qcDg) || qcDg <= 0) continue;
                int hop = slGiao / qcDg;
                if (slGiao % qcDg > 0) hop++;
                row["HOP"] = hop.ToString();
            }
        }

        // YMVN: cột XE của lưới = làm tròn lên (SOLUONG / QCDG), cùng công thức với phiếu in
        // (InPhieuService.BuildReportDataYMVN → YmvnXe.Tinh). Bảng không có QCDG (vd. đọc lại từ TMP)
        // thì giữ nguyên, không ghi đè.
        private static void FillXeTuQcdg(DataTable donHang)
        {
            if (donHang == null || donHang.Rows.Count == 0) return;
            if (!donHang.Columns.Contains("QCDG") || !donHang.Columns.Contains("SOLUONG")) return;

            if (!donHang.Columns.Contains("XE")) donHang.Columns.Add("XE", typeof(string));
            DataColumn colXe = donHang.Columns["XE"];

            foreach (DataRow row in donHang.Rows)
            {
                string xe = PCTP.Applications.Services.YmvnXe.Tinh(
                    Convert.ToString(row["SOLUONG"]),
                    Convert.ToString(row["QCDG"]));

                if (colXe.DataType == typeof(string))
                {
                    row[colXe] = xe;
                }
                else
                {
                    int n;
                    row[colXe] = int.TryParse(xe, out n) ? (object)n : DBNull.Value;
                }
            }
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

        /// <summary>
        /// Chuẩn hoá caption đơn hàng tại một điểm duy nhất.
        /// CustomerConfig.DisplayName là tên khách hàng chuẩn; không dùng
        /// tên nhà máy/giờ ẩn làm fallback cho customer name.
        /// </summary>
        private string BuildOrderCaption(OrderLoadContext context, string gioMoTa)
        {
            if (_cfg.Delivery.LoadTheoNgay)
                return $"ĐƠN HÀNG: {_cfg.DisplayName}";

            if (_cfg.Delivery.CoGear)
            {
                bool isSP = context.Category == OrderCategory.SP;
                string category = isSP ? "SP" : "MP";
                string gio = string.IsNullOrWhiteSpace(gioMoTa)
                    ? string.Empty
                    : $"   GIỜ: {gioMoTa}";

                return $"ĐƠN HÀNG {_cfg.DisplayName} ({category}): {context.NgayGiao:dd/MM/yyyy}{gio}";
            }

            string factory = string.IsNullOrWhiteSpace(context.NhaMay)
                ? string.Empty
                : $" - {context.NhaMay}";
            string gioGiao = string.IsNullOrWhiteSpace(gioMoTa)
                ? string.Empty
                : $"   GIỜ GIAO: {gioMoTa}";

            return $"ĐƠN HÀNG: {_cfg.DisplayName}{factory}{gioGiao}";
        }

        private static bool HasRows(DataTable table) => table != null && table.Rows.Count > 0;

        private static void ValidateContext(OrderLoadContext context)
        {
            if (context == null) throw new ArgumentNullException(nameof(context));
            if (context.Cfg == null) throw new ArgumentException("OrderLoadContext.Cfg không được null.", nameof(context));
            if (context.Cfg.Delivery == null) throw new ArgumentException("OrderLoadContext.Cfg.Delivery không được null.", nameof(context));
        }
    }
}
