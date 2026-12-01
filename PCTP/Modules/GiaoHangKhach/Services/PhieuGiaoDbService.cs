using PCTP.Domain.Entities;
using PCTP.FuctionMain;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.OrderLoading;
using PCTP.Shared.Common;
using PCTP.Shared.Models;
using PCTP.Infrastructure.Security;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using System;
using System.Data;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    /// <summary>
    /// Phase 7: business orchestration cho scenario GiaoDB.
    /// Repository chịu trách nhiệm persistence/data access; service điều phối nghiệp vụ.
    /// </summary>
    public class PhieuGiaoDbService: IPhieuGiaoDbService
    {
        private readonly IPhieuRepository _phieuRepo;
        private readonly IPhieuGiaoDBRepository _giaoDbRepo;
        private readonly IOrderSourceFactory _orderSourceFactory;
        private readonly CustomerConfig _cfg;
        private readonly Func<bool> _isLoaiSP;
        private readonly IStockMovementService _stockMovement;

        public PhieuGiaoDbService(
            IPhieuRepository phieuRepo,
            IPhieuGiaoDBRepository giaoDbRepo,
            IOrderSourceFactory orderSourceFactory,
            CustomerConfig cfg,
            Func<bool> isLoaiSP,
            IStockMovementService stockMovement = null)
        {
            _phieuRepo = phieuRepo ?? throw new ArgumentNullException(nameof(phieuRepo));
            _giaoDbRepo = giaoDbRepo ?? throw new ArgumentNullException(nameof(giaoDbRepo));
            _orderSourceFactory = orderSourceFactory ?? throw new ArgumentNullException(nameof(orderSourceFactory));
            _cfg = cfg ?? throw new ArgumentNullException(nameof(cfg));
            _isLoaiSP = isLoaiSP ?? throw new ArgumentNullException(nameof(isLoaiSP));
            _stockMovement = stockMovement;
        }

        // Bộ bảng Giao DB lấy từ config khách (HVN: TMPPHIEUGIAOHANGDB/_IFS/DOCQRCODE_DB).
        private string TmpTableGiaoDB => _cfg.Delivery.CoConfigGiaoDB ? _cfg.Delivery.TmpTableGiaoDB : "TMPPHIEUGIAOHANGDB";
        private string IfsTableGiaoDB => !string.IsNullOrWhiteSpace(_cfg.Delivery.IfsTableGiaoDB) ? _cfg.Delivery.IfsTableGiaoDB : "TMPPHIEUGIAOHANGDB_IFS";
        private string DocQrTableGiaoDB => _cfg.Delivery.CoConfigGiaoDB ? _cfg.Delivery.DocQRTableGiaoDB : "DOCQRCODE_DB";

        public DataTable GetDanhSachMaHang()
        {
            DemandShippingSite("VIEW");
            return _phieuRepo.GetDanhSachMaHang();
        }

        public int TaoPhieuVaChiTiet(
            string ten,
            DateTime ngayLap,
            int nhaMay,
            string nhaMayName,
            string note,
            DataTable chiTiet)
        {
            DemandShippingSite("CREATE");
            return _phieuRepo.TaoPhieuVaChiTietGiaoDB(
                ten, ngayLap, nhaMay, nhaMayName, note, chiTiet);
        }

        public DataTable GetHeaderGiaoDB(DateTime ngayLap, int nhaMay)
        {
            DemandShippingSite("VIEW");
            return _phieuRepo.GetHeaderGiaoDB(ngayLap, nhaMay);
        }
        public DataTable GetChiTietGiaoDB(DateTime ngayLap, int nhaMay)
        {
            DemandShippingSite("VIEW");
            return _phieuRepo.GetChiTietGiaoDB(ngayLap, nhaMay);
        }
        public int LuuPhieuGiaoDB(string ten, DateTime ngayLap, int nhaMay, string nhaMayName, string note, DataTable chiTiet)
        {
            DemandShippingSite("EDIT");
            return _phieuRepo.LuuPhieuGiaoDB(ten, ngayLap, nhaMay, nhaMayName, note, chiTiet);
        }
        public int XoaPhieuGiaoDB(DateTime ngayLap, int nhaMay)
        {
            DemandShippingSite("DELETE");
            return _phieuRepo.XoaPhieuGiaoDB(ngayLap, nhaMay);
        }

        public void LuuGiaoDB(DataTable donHang, GioXuat gioXuat, int addNm)
        {
            DemandShippingSite("EDIT");
            _giaoDbRepo.LuuGiaoDB(
                donHang,
                gioXuat.MoTa,
                addNm,
                TmpTableGiaoDB,
                IfsTableGiaoDB,
                docQrTable: DocQrTableGiaoDB);
        }

        public DataTable LoadTmpPhieuGiaoDB(DateTime ngayGiao, int addNm)
        {
            DemandShippingSite("VIEW");
            var ctx = new OrderLoadContext
            {
                Cfg = _cfg,
                NgayGiao = ngayGiao,
                AddNm = addNm,
                Source = OrderSourceKind.GiaoDB,
                Category = _isLoaiSP() ? OrderCategory.SP : OrderCategory.MP
            };

            var source = _orderSourceFactory.GetSource(ctx);
            return source.Load(ctx).Orders;
        }

        public void XuLySauUpload()
        {
            DemandShippingSite("EDIT");
            // Đơn chờ = mọi dòng STATUS='NG' của bảng nghiệp vụ FVN_Purchase_Order_DB_CT.
            DataTable donHang = _phieuRepo.BuildDonHangTuUpload();
            if (donHang == null)
                return;
            // Rỗng (vd vừa xóa hết dòng chưa giao) vẫn phải nạp để lưới không còn giữ dòng của đơn đã xóa.

            // NẠP MỘT LẦN cho TẤT CẢ nhà máy. Trước đây lặp theo từng nhà máy, nhưng nhánh
            // (GIAO DB) của Usp_Qrcode_LOAD_PHIEU_DOCQR2405 DELETE toàn bộ TMPPHIEUGIAOHANGDB
            // rồi chép nguyên _IFS => nhóm xử lý sau xóa mất nhóm trước, lưới của nhà máy kia trống.
            // Mỗi dòng đã mang ADDNM riêng nên SP chép đúng về từng nhà máy; tham số addNm chỉ
            // phục vụ bước chuẩn hóa đầu SP và không ảnh hưởng nhánh (GIAO DB).
            int addNmThamChieu = donHang.Rows.Count > 0 ? DbValueHelper.SafeInt(donHang.Rows[0]["ADDNM"]) : 1;

            _phieuRepo.LuuGiaoDB(
                donHang,
                "(GIAO DB)",
                addNm: addNmThamChieu,
                tmpTable: TmpTableGiaoDB,
                ifsTable: IfsTableGiaoDB,
                docQrTable: DocQrTableGiaoDB);

            // Mirror pending Giao DB lines into canonical MES staging. The legacy table
            // remains a compatibility grid only; MES owns the session used for QR claim
            // and FG stock confirmation.
            StageMesDeliveryDbRows(donHang);
        }


        private void StageMesDeliveryDbRows(DataTable source)
        {
            if (source == null) throw new ArgumentNullException(nameof(source));
            string site = _stockMovement?.SiteCode;
            string customer = _cfg.CustomerNo;
            if (string.IsNullOrWhiteSpace(site) || string.IsNullOrWhiteSpace(customer))
                throw new InvalidOperationException("Thiếu SiteCode/CustomerNo để stage Giao DB vào MES.");

            var pending = source.AsEnumerable().Where(row =>
                !string.Equals(Convert.ToString(row["STATUS"]).Trim(), "OK", StringComparison.OrdinalIgnoreCase)
                && string.IsNullOrWhiteSpace(Convert.ToString(row["LOT"]).Trim())).ToList();

            using (var cn = new System.Data.SqlClient.SqlConnection(SQLPROVIDER.GetConfiguredConnection()))
            {
                cn.Open();
                using (var tx = cn.BeginTransaction())
                {
                    using (var guard = new System.Data.SqlClient.SqlCommand(@"
IF EXISTS(SELECT 1 FROM dbo.FVN_DeliveryTmpLine WITH(UPDLOCK,HOLDLOCK)
          WHERE SiteCode=@site AND DeliveryKind='DB' AND CustomerNo=@customer
            AND ISNULL(STATUS,N'NG')<>N'OK')
    THROW 58200,N'Phiên MES Giao DB trước còn dòng chưa xác nhận; không ghi đè staging.',1;
IF EXISTS(SELECT 1 FROM dbo.FVN_DocQrCodeDb
          WHERE SiteCode=@site AND CustomerNo=@customer AND DeliveryKind='DB'
            AND ISNULL(KETQUA,N'')<>N'DG')
    THROW 58201,N'Giao DB còn QR chưa claim; không thay staging MES.',1;
DELETE dbo.FVN_DeliveryTmpLine
WHERE SiteCode=@site AND DeliveryKind='DB' AND CustomerNo=@customer
  AND ISNULL(STATUS,N'NG')=N'OK';", cn, tx))
                    {
                        guard.Parameters.Add("@site", System.Data.SqlClient.SqlDbType.NVarChar, 30).Value = site.Trim();
                        guard.Parameters.Add("@customer", System.Data.SqlClient.SqlDbType.NVarChar, 30).Value = customer.Trim();
                        guard.ExecuteNonQuery();
                    }

                    foreach (DataRow row in pending)
                    {
                        int stt = Convert.ToInt32(row["STT"]);
                        int qty = Convert.ToInt32(row["SOLUONG"]);
                        if (stt <= 0 || qty <= 0 || string.IsNullOrWhiteSpace(Convert.ToString(row["MAHANG"]).Trim()))
                            throw new InvalidOperationException("Dòng Giao DB có STT/mã khách/số lượng không hợp lệ.");

                        using (var cmd = new System.Data.SqlClient.SqlCommand(@"
INSERT dbo.FVN_DeliveryTmpLine
(SiteCode,DeliveryKind,CustomerNo,STT,CUA,TRUYEN,MAHANG,TENHANG,SOLUONG,DV,LOT,NGAYGIAO,GIOGIAO,
 STATUS,TTPHIEU,NHAMAY,GIOGIAOFCC,ADDNM,HOP,STATUSDOC,Note,PO_NO,PO_ITEM,GEAR,CatalogNo,PartNo)
VALUES
(@site,'DB',@customer,@stt,@cua,@truyen,@part,@name,@qty,@unit,NULL,@date,@hour,
 N'NG',N'Chờ QR',@factory,@hour,@addNm,NULL,N'NG',@note,@po,@poItem,NULL,NULL,NULL);", cn, tx))
                        {
                            cmd.Parameters.Add("@site", System.Data.SqlClient.SqlDbType.NVarChar, 30).Value = site.Trim();
                            cmd.Parameters.Add("@customer", System.Data.SqlClient.SqlDbType.NVarChar, 30).Value = customer.Trim();
                            cmd.Parameters.Add("@stt", System.Data.SqlClient.SqlDbType.Int).Value = stt;
                            cmd.Parameters.Add("@cua", System.Data.SqlClient.SqlDbType.NVarChar, 50).Value = Convert.ToString(row["CUA"]);
                            cmd.Parameters.Add("@truyen", System.Data.SqlClient.SqlDbType.NVarChar, 50).Value = Convert.ToString(row["TRUYEN"]);
                            cmd.Parameters.Add("@part", System.Data.SqlClient.SqlDbType.NVarChar, 100).Value = Convert.ToString(row["MAHANG"]);
                            cmd.Parameters.Add("@name", System.Data.SqlClient.SqlDbType.NVarChar, 100).Value = Convert.ToString(row["TENHANG"]);
                            cmd.Parameters.Add("@qty", System.Data.SqlClient.SqlDbType.Int).Value = qty;
                            cmd.Parameters.Add("@unit", System.Data.SqlClient.SqlDbType.NVarChar, 50).Value = Convert.ToString(row["DV"]);
                            cmd.Parameters.Add("@date", System.Data.SqlClient.SqlDbType.SmallDateTime).Value = row["NGAYGIAO"] == DBNull.Value ? (object)DateTime.Today : Convert.ToDateTime(row["NGAYGIAO"]);
                            cmd.Parameters.Add("@hour", System.Data.SqlClient.SqlDbType.NVarChar, 50).Value = Convert.ToString(row["GIOGIAO"]);
                            cmd.Parameters.Add("@factory", System.Data.SqlClient.SqlDbType.VarChar, 50).Value = Convert.ToString(row["NHAMAY"]);
                            cmd.Parameters.Add("@addNm", System.Data.SqlClient.SqlDbType.Int).Value = Convert.ToInt32(row["ADDNM"]);
                            cmd.Parameters.Add("@note", System.Data.SqlClient.SqlDbType.NVarChar, 250).Value = Convert.ToString(row["Note"]);
                            cmd.Parameters.Add("@po", System.Data.SqlClient.SqlDbType.NVarChar, 200).Value = Convert.ToString(row["PO_NO"]);
                            cmd.Parameters.Add("@poItem", System.Data.SqlClient.SqlDbType.NVarChar, 200).Value = Convert.ToString(row["PO_ITEM"]);
                            cmd.ExecuteNonQuery();
                        }
                    }
                    tx.Commit();
                }
            }
        }

        public string CanhBaoLuoiRong(DateTime ngayGiao, int addNm)
        {
            DemandShippingSite("VIEW");
            DataTable thongKe = _giaoDbRepo.ThongKeDonChoXuLy();
            if (thongKe == null || thongKe.Rows.Count == 0)
                return null;

            string TenNm(int nm) => nm == 2 ? "Hà Nam" : "Vĩnh Phúc";
            string FmtNgay(DateTime d) => d.ToString("dd/MM/yyyy", System.Globalization.CultureInfo.InvariantCulture);

            var dong = thongKe.AsEnumerable()
                .Select(r => new
                {
                    Ngay = Convert.ToDateTime(r["NGAYGIAO"]).Date,
                    Nm = DbValueHelper.SafeInt(r["ADDNM"]),
                    So = DbValueHelper.SafeInt(r["SODONG"])
                })
                .ToList();

            var khop = dong.FirstOrDefault(x => x.Ngay == ngayGiao.Date && x.Nm == addNm);
            if (khop != null)
                return $"Có {khop.So} dòng Giao DB đang chờ ở ngày {FmtNgay(ngayGiao)} - {TenNm(addNm)} " +
                       "nhưng chưa nạp lên lưới. Hãy thử Upload lại hoặc báo bộ phận IT kiểm tra.";

            string ds = string.Join("\n", dong.Select(x => $"  • {FmtNgay(x.Ngay)} - {TenNm(x.Nm)}: {x.So} dòng"));
            return $"Lưới trống vì không có đơn Giao DB nào ở ngày {FmtNgay(ngayGiao)} - {TenNm(addNm)}.\n" +
                   "Đơn Giao DB đang chờ ở:\n" + ds + "\nHãy đổi Ngày xuất hàng / Nhà máy cho khớp.";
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
