using PCTP.Applications.Services;
using PCTP.ClassSQL;
using PCTP.Domain.Interfaces;
using PCTP.Infrastructure;
using PCTP.Infrastructure.Repositories;
using PCTP.Infrastructure.Stock;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.GiaoHangKhach.Configuration;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.OrderLoading;
using PCTP.Modules.GiaoHangKhach.OrderLoading.Category;
using PCTP.Modules.GiaoHangKhach.OrderLoading.GiaoDB;
using PCTP.Modules.GiaoHangKhach.OrderLoading.IFS;
using PCTP.Modules.GiaoHangKhach.Repositories;
using PCTP.Modules.KhoCore.Application.Services;
using PCTP.Modules.KhoVatLy.Repositories;
using PCTP.Modules.XuatKho.Interfaces;
using PCTP.Modules.XuatKho.Repositories;
using PCTP.Shared.Common;
using PCTP.Shared.Enums;
using PCTP.Shared.Models;
using System;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public static class GiaoHangKhachModuleFactory
    {
        public sealed class Module
        {
            public CustomerConfig Cfg { get; set; }
            public CustomerDeliveryProfile ResolvedProfile { get; set; }
            public IPhieuService PhieuService { get; set; }
            /// <summary>Canonical MES delivery stock command (migration 110/112/114); legacy CapNhapKho is not switched automatically.</summary>
            public IDeliveryStockCommandHandler DeliveryStockCommandHandler { get; set; }
            public FvnDeliveryStockCommandFactory DeliveryStockCommandFactory { get; set; }
            /// <summary>Typed session-based delivery read/scan/preflight/confirm API; legacy order loading is not switched by construction alone.</summary>
            public DeliverySessionReadModelRepository DeliverySessionRepository { get; set; }
            /// <summary>Read-only View client scoped by DeliverySessionId; no hostname snapshot or DDL.</summary>
            public DeliverySessionViewClient DeliverySessionViewClient { get; set; }
            public DeliverySessionOrderAdapter DeliverySessionOrderAdapter { get; set; }
            public IPhieuLotService PhieuLotService { get; set; }
            public IDocQRService DocQRService { get; set; }
            public IInPhieuService InPhieuService { get; set; }
            public IHangThieuCaNgayService HangThieuCaNgayService { get; set; }
            public IGioXuatRepository GioXuatRepo { get; set; }
            public IIFSRepository IfsRepo { get; set; }
            public CustomerAddressService CustomerAddressService { get; set; }
            public IMachinePermissionService MachinePermissionService { get; set; }
            public IOrderCategoryResolver CategoryResolver { get; set; }
            public IEventBus Bus { get; set; }
            public bool IsMayBanQR { get; set; }
            public string TenBan { get; set; }
            /// <summary>Máy đang giữ quyền đọc QR của khách này (chính máy này nếu IsMayBanQR).</summary>
            public string QrOwnerMachine { get; set; }
            /// <summary>Máy này có được đăng ký đọc QR cho khách này không.</summary>
            public bool QrRegistered { get; set; }
        }

        public static Module Build(string customerNo)
        {
            var site = AppSettingsSiteContext.Default.SiteCode;
            var profile = new CustomerDeliveryProfileResolver().ResolveAny(site, customerNo);
            profile.Customer.Delivery.RequirePoRelNo = profile.RequirePoRelease;
            profile.Customer.Delivery.BatBuocPickChoGiao = profile.RequirePick;
            profile.Customer.Delivery.CoGear = profile.AllowGearGrouping;
            return BuildCore(profile.Customer, profile);
        }

        public static Module Build(string siteCode, string customerNo, string deliveryMode, string orderSource)
        {
            var resolver = new CustomerDeliveryProfileResolver();
            var profile = resolver.Resolve(siteCode, customerNo, deliveryMode, orderSource);
            profile.Customer.Delivery.RequirePoRelNo = profile.RequirePoRelease;
            profile.Customer.Delivery.BatBuocPickChoGiao = profile.RequirePick;
            profile.Customer.Delivery.CoGear = profile.AllowGearGrouping;
            return BuildCore(profile.Customer, profile);
        }

        private static Module BuildCore(CustomerConfig cfg, CustomerDeliveryProfile resolvedProfile)
        {
            var sql = new SQLPROVIDER();
            var bus = new InProcessEventBus();
            var phieuDb = new PhieuSqlExecutor(sql);
            var phieuUow = new UnitOfWork(sql);

            var bulkStockSlotRepo = new BulkStockSlotRepository(phieuDb, phieuUow);
            var historyRepo = new StockHistoryRepository(phieuDb, phieuUow);
            var hangChoGiaoRepo = new HangChoGiaoRepository(phieuDb, phieuUow);
            var phieugiaDBRepo = new PhieuGiaoDBRepository(phieuDb, phieuUow, cfg.CustomerNo);
            var stockBalanceRepo = new MesStockBalanceRepository(phieuDb, phieuUow);
            var stockMovement = new StockMovementService(stockBalanceRepo, bulkStockSlotRepo);
            var siteContext = AppSettingsSiteContext.Default;
            var deliveryLedger = new DeliveryCommandLedgerRepository(phieuDb, phieuUow, siteContext);
            var deliveryPendingGate = new FvnDeliveryPendingGate(phieuDb, phieuUow, siteContext);
            var deliveryStockCommandHandler = new DeliveryStockCommandHandler(
                phieuUow, stockMovement, deliveryLedger, deliveryPendingGate);
            var deliveryStockCommandFactory = new FvnDeliveryStockCommandFactory(siteContext.SiteCode);
            var deliverySessionRepository = new DeliverySessionReadModelRepository(phieuDb);
            var deliverySessionViewClient = new DeliverySessionViewClient(deliverySessionRepository);
            var deliverySessionOrderAdapter = new DeliverySessionOrderAdapter(deliverySessionRepository);
            var deliverySessionLoadCoordinator = new DeliverySessionLoadCoordinator(
                deliverySessionOrderAdapter, new DeliveryStockPartResolver(), deliverySessionRepository);

            var phieuRepo = new PhieuRepository(
                phieuDb, phieuUow, cfg, bulkStockSlotRepo, historyRepo, hangChoGiaoRepo,
                ifsRepo: null, stockMovement: stockMovement);

            var phieuTmpRepo = new PhieuTmpRepository(phieuDb, phieuUow);
            var tableOrderRepo = new TableOrderRepo(phieuDb, phieuTmpRepo, cfg: cfg);
            var gioRepo = new GioXuatRepository(phieuDb, phieuUow);
            var qrRepo = new DocQRRepository(sql, cfg);
            var sqlRepo = new SqlRepository(phieuDb, phieuUow);
            var luuTruRepo = new PhieuLuuTruRepository(phieuDb, phieuUow);

            var machinePermissionService = new MachinePermissionService(sql, cfg.CustomerNo);
            bool isMayBanQR = machinePermissionService.IsRegisteredForAnyMode();
            string tenBan = isMayBanQR ? cfg.Delivery.TmpTable : cfg.Delivery.GetTmpViewTable(Environment.MachineName);

            // Không tạo bảng snapshot theo hostname khi dựng form.
            // Snapshot legacy chỉ được chuẩn bị khi người dùng thực sự nạp đơn
            // (PhieuLoadService), tránh DDL/CREATE TABLE ở thời điểm mở màn hình.
            // Bước tiếp theo là thay snapshot legacy bằng read model theo DeliverySessionId.
            
            // Chỉ kiểm tra máy đã đăng ký ít nhất một chế độ; KHÔNG giành khoá ở bước dựng form.
            // Khóa MP/SP chỉ được lấy sau khi người dùng chọn đúng chế độ và mở DOCQRCODE.
            try
            {
                var ifsRepo = IFSRepository.Create();
                var customerAddressService = new CustomerAddressService(ifsRepo);
                var rowCategoryFilter = new DockCodeRowCategoryFilter();
                var categoryResolver = new GioMoTaCategoryResolver();
                var ifsStrategy = new IfsOrderLoadStrategy(ifsRepo, luuTruRepo, phieuTmpRepo);
                var tableOrderStrategy = new OrderTableLoadStrategy(tableOrderRepo, phieuTmpRepo, ifsRepo, rowCategoryFilter);
                var giaoDbStrategy = new GiaoDbOrderLoadStrategy(phieugiaDBRepo);
                var ifsSource = new IfsOrderSource(ifsStrategy);
                var tableOrderSource = new TableOrderSource(tableOrderStrategy);
                var giaoDbSource = new GiaoDbOrderSource(giaoDbStrategy);
                var orderSourceFactory = new OrderSourceFactory(ifsSource, tableOrderSource, giaoDbSource);

                var fifoConfigRepo = new ItemFifoConfigRepository(phieuDb, phieuUow);
                var fifoLotRepo = new PhieuLotRepository(phieuDb, phieuUow);
                var fifoSessionService = new FifoSessionService(fifoConfigRepo, fifoLotRepo, phieuDb, PCTP.Shared.Common.AppSettingsSiteContext.Default.SiteCode, cfg.CustomerNo);
                var qrSvc = new DocQRService(qrRepo, bus, cfg, categoryResolver, fifoSessionService);

                var phieuKhoService = new PhieuKhoService(phieuRepo, bus, cfg, stockMovement, deliveryStockCommandHandler, deliveryStockCommandFactory);
                var phieuSvc = new PhieuService(
                    phieuRepo, ifsRepo, bus, gioRepo, tenBan, cfg, isMayBanQR,
                    tableOrderRepo, phieugiaDBRepo, orderSourceFactory, rowCategoryFilter,
                    stockMovement: stockMovement,
                    khoService: phieuKhoService,
                    deliverySessionViewClient: deliverySessionViewClient,
                    deliverySessionLoadCoordinator: deliverySessionLoadCoordinator,
                    deliverySessionRepository: deliverySessionRepository);

                var lotSvc = new PhieuLotService(phieuRepo, phieuRepo, bus);
                var hangThieuCaNgaySvc = new HangThieuCaNgayService(ifsRepo, luuTruRepo, phieuDb, orderSourceFactory);
                var gioVP = gioRepo.GetDictGioVP();
                var gioHN = gioRepo.GetDictGioHN();
                var inPhieuSvc = new InPhieuService(ifsRepo, phieuRepo, sqlRepo, gioVP, gioHN, cfg);

                return new Module
                {
                    Cfg = cfg,
                    ResolvedProfile = resolvedProfile,
                    PhieuService = phieuSvc,
                    PhieuLotService = lotSvc,
                    DocQRService = qrSvc,
                    InPhieuService = inPhieuSvc,
                    HangThieuCaNgayService = hangThieuCaNgaySvc,
                    GioXuatRepo = gioRepo,
                    IfsRepo = ifsRepo,
                    CustomerAddressService = customerAddressService,
                    MachinePermissionService = machinePermissionService,
                    CategoryResolver = categoryResolver,
                    Bus = bus,
                    IsMayBanQR = isMayBanQR,
                    TenBan = tenBan,
                    QrOwnerMachine = machinePermissionService.OwnerMachine,
                    QrRegistered = isMayBanQR,
                    DeliveryStockCommandHandler = deliveryStockCommandHandler,
                    DeliveryStockCommandFactory = deliveryStockCommandFactory,
                    DeliverySessionRepository = deliverySessionRepository,
                    DeliverySessionViewClient = deliverySessionViewClient,
                    DeliverySessionOrderAdapter = deliverySessionOrderAdapter,
                };
            }
            catch
            {
                machinePermissionService.Dispose();
                throw;
            }
        }
    }
}
