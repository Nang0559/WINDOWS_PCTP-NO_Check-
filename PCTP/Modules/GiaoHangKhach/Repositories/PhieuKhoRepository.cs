using PCTP.Common;
using PCTP.FuctionMain;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using PCTP.Modules.GiaoHangKhach.Models;
using PCTP.Modules.GiaoHangKhach.Services;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.KhoVatLy.Kho.Models;
using PCTP.Modules.KhoVatLy.Repositories;
using PCTP.Modules.XuatKho.Interfaces;
using PCTP.Modules.XuLyHangLoi.Models;
using PCTP.Shared.Common;
using PCTP.Shared.Enums;
using PCTP.Shared.Models;
using PCTP.Shared.Notifiers;
using PCTP.YMN;
using System;
using System.Collections.Generic;
using System.Data;
using System.Data.SqlClient;
using System.Linq;
using System.Text;
using System.Security.Cryptography;
using System.Globalization;

namespace PCTP.Modules.GiaoHangKhach.Repositories
{
    public sealed class PhieuKhoRepository : SqlRepositoryBase, IPhieuKhoRepository
    {
        private readonly CustomerConfig _cfg;
        private readonly IHangChoGiaoRepository _hangChoGiaoRepo;
        private readonly IBulkStockSlotRepository _bulkStockSlotRepo;
        private readonly IStockHistoryRepository _historyRepo;
        private readonly IPhieuValidationRepository _validationRepo;
        private readonly IStockMovementService _stockMovement;
        private const string SYSTEM_PERFORMED_BY = "SYSTEM_GIAOHANG_CNK";
        private readonly ISiteContext _site;

        protected override string AmbientSiteCode => _site.SiteCode;

        public PhieuKhoRepository(
            PhieuSqlExecutor db,
            IUnitOfWork uow,
            IBulkStockSlotRepository bulkStockSlotRepo,
            IStockHistoryRepository historyRepo,
            IPhieuValidationRepository validationRepo,
            CustomerConfig cfg = null,
            IHangChoGiaoRepository hangChoGiaoRepo = null,
            IStockMovementService stockMovement = null,
            ISiteContext site = null)
            : base(db, uow)
        {
            _site = site ?? AppSettingsSiteContext.Default;
            _bulkStockSlotRepo = bulkStockSlotRepo ?? throw new ArgumentNullException(nameof(bulkStockSlotRepo));
            _historyRepo = historyRepo ?? throw new ArgumentNullException(nameof(historyRepo));
            _validationRepo = validationRepo ?? throw new ArgumentNullException(nameof(validationRepo));
            _cfg = cfg;
            _hangChoGiaoRepo = hangChoGiaoRepo;
            // B0-01: khong co movement service thi khong duoc dung duong tru kho/SlotLot.
            // Production chi co 1 duong dung (GiaoHangKhachFactory -> PhieuRepository) va luon truyen vao.
            _stockMovement = stockMovement ?? throw new ArgumentNullException(nameof(stockMovement));
        }

        private BulkStockAdjustService CreateBulkService()
            => new BulkStockAdjustService(_bulkStockSlotRepo, _historyRepo, Uow, _stockMovement);

        #region CapNhapKho
        public int CapNhapKho(string gioGiaoFcc, string nhaMay, PhieuTableSet tables, out DataTable errors)
        {
            if (tables == null) throw new ArgumentNullException(nameof(tables));
            return CapNhapKho(gioGiaoFcc, nhaMay, tables.TmpTable, tables.DocQRTable, out errors);
        }

        public int CapNhapKho(string gioGiaoFcc, string nhaMay, string tmpTable, string docQRTable, out DataTable errors)
        {
            Db.ValidateTableName(tmpTable);
            Db.ValidateTableName(docQRTable);

            // FIFO is the authoritative gate in PhieuKhoService/PhieuRepository.ReleaseFifoViolations.
            // Do NOT call CheckFifoViolations here: doing so would recreate the old hard-stop path
            // and would prevent valid QR rows from being exported when another row violates FIFO.
            DataTable stok;
            bool coAnhHuongA0 = false;
            bool daDanhDauDon = false;   // có dòng đơn vừa chuyển IsDelivered → đối soát yêu cầu CORQ sau commit
            Uow.Begin();
            try
            {
                DataSet ds = ExecuteStoredProcedureDataSet(
                    "Usp_Qrcode_Update_Stock2405",
                    new SqlParameter("@GIOGIAOFCC", SqlDbType.NVarChar, 200) { Value = (object)(gioGiaoFcc ?? "") },
                    new SqlParameter("@NHAMAY", SqlDbType.NVarChar, 200) { Value = (object)(nhaMay ?? "") },
                    new SqlParameter("@TMPTABLE", SqlDbType.NVarChar, 128) { Value = tmpTable },
                    new SqlParameter("@DOCQRTABLE", SqlDbType.NVarChar, 128) { Value = docQRTable }
                );

                stok = ds != null && ds.Tables.Count > 0 ? ds.Tables[0] : new DataTable();
                errors = ds != null && ds.Tables.Count > 1 ? ds.Tables[1] : new DataTable();

                // The stock procedure rolls back its stock writes when it reports any
                // validation/business error. Never consume its #STOK success resultset
                // as if those rows had committed: doing so would deduct SlotLot and close
                // pending-delivery records after STOCKTP was rolled back.
                if (errors.Rows.Count > 0)
                {
                    Uow.Rollback();
                    return 0;
                }

                if (_cfg != null && _cfg.Delivery.BatBuocPickChoGiao)
                {
                    // Profile bắt buộc pick trước: hàng đã được trừ SlotLot lúc pick vào
                    // FVN_HangChoGiao. CNK ghi ISSUE lên sổ cái + đóng chờ giao, KHÔNG trừ SlotLot lần hai.
                    // Thiếu/sai/không pick -> rollback cả phiếu (kể cả phần STOCKTP SP đã trừ) và báo lỗi từng LOT.
                    DataTable pickErrors = XacNhanTheoChoGiao(stok, tmpTable);
                    if (pickErrors.Rows.Count > 0)
                    {
                        Uow.Rollback();
                        errors = pickErrors;
                        return 0;
                    }
                }
                else
                {
                    coAnhHuongA0 = TruKhoAoTuKetQuaSP(stok, tmpTable, nhaMay, out List<string> lotsDaXuatThanhCong);
                    HoanTatSauKhiTruKho(lotsDaXuatThanhCong, SYSTEM_PERFORMED_BY);
                }

                if (_cfg != null && _cfg.Delivery.LoadTuBangRieng &&
                    !string.IsNullOrEmpty(_cfg.Delivery.OrderTable) && stok.Rows.Count > 0)
                {
                    foreach (DataRow row in stok.Rows)
                    {
                        // Resultset #STOK của Usp_Qrcode_Update_Stock2405 chỉ có STT/LOT/SOLUONG/STATUS,
                        // KHÔNG có cột MH -> trước đây row["MH"] ném
                        // "Column 'MH' does not belong to table Table." in a legacy customer path.
                        // Khoá dòng đơn được dựng từ chính dòng TMP theo STT.
                        int stt = 0;
                        if (row.Table.Columns.Contains("STT") && row["STT"] != DBNull.Value)
                            int.TryParse(row["STT"].ToString(), out stt);
                        if (stt <= 0) continue;

                        // SP cũ/khác có thể trả MH; nếu có thì dùng, không có thì lấy MAHANG từ TMP.
                        string maHang = row.Table.Columns.Contains("MH") && row["MH"] != DBNull.Value
                            ? row["MH"].ToString().Trim()
                            : "";

                        // Một dòng TMP duy nhất cho cả PO/NGAYGIAO(có giờ)/GIOGIAO/MAHANG: lấy cùng một lần để
                        // không ghép PO của dòng này với giờ của dòng khác.
                        DataTable tmpRow = LoadData(
                            $"SELECT TOP 1 ISNULL(PO_NO,'') AS PO_NO, NGAYGIAO, ISNULL(GIOGIAO,'') AS GIOGIAO, ISNULL(MAHANG,'') AS MAHANG FROM [{tmpTable}] WHERE STT={stt} ORDER BY STT");
                        if (string.IsNullOrEmpty(maHang) && tmpRow != null && tmpRow.Rows.Count > 0)
                            maHang = Convert.ToString(tmpRow.Rows[0]["MAHANG"])?.Trim() ?? "";
                        if (string.IsNullOrEmpty(maHang)) continue;

                        OrderLineKey key = BuildOrderLineKeyFromTmp(tmpRow, maHang);
                        if (key != null && DanhDauDaGiao(key, _cfg) > 0)
                            daDanhDauDon = true;
                    }
                }
                Uow.Commit();
            }
            catch
            {
                Uow.Rollback();
                throw;
            }

            if (daDanhDauDon) NotifyPartRequestsAfterDelivery();
            if (coAnhHuongA0) StockChangedNotifier.RaiseStockChanged();
            return stok.Rows.Count;
        }
        #endregion

        #region CapNhapKhoHTN
        public int CapNhapKhoHTN(string nhaMay, PhieuTableSet tables, out DataTable errors)
        {
            if (tables == null) throw new ArgumentNullException(nameof(tables));
            return CapNhapKho("", nhaMay, tables.TmpTable, tables.DocQRTable, out errors);
        }

        public int CapNhapKhoHTN(string nhaMay, string tmpTable, string docQRTable, out DataTable errors)
            => CapNhapKho("", nhaMay, tmpTable, docQRTable, out errors);
        #endregion

        #region CapNhapKhoSP
        public int CapNhapKhoSP(string gioGiaoFcc, string nhaMay, out DataTable errors)
        {
            string tmpTable = _cfg != null && !string.IsNullOrWhiteSpace(_cfg.Delivery.TmpTableSP)
                ? _cfg.Delivery.TmpTableSP
                : (_cfg != null ? _cfg.Delivery.TmpTable : "TMPPHIEUGIAOHANG");
            string docQRTable = _cfg != null && !string.IsNullOrWhiteSpace(_cfg.Delivery.DocQRTableSP)
                ? _cfg.Delivery.DocQRTableSP
                : (_cfg != null ? _cfg.Delivery.DocQRTable : "DOCQRCODE");
            return CapNhapKhoSP(gioGiaoFcc, nhaMay, tmpTable, docQRTable, out errors);
        }

        public int CapNhapKhoSP(
            string gioGiaoFcc, string nhaMay,
            string tmpTable, string docQRTable, out DataTable errors)
        {
            Db.ValidateTableName(tmpTable);
            Db.ValidateTableName(docQRTable);

            DataTable stok;
            bool coAnhHuongA0 = false;
            Uow.Begin();
            try
            {
                DataSet ds = ExecuteStoredProcedureDataSet(
                    "Usp_Qrcode_Update_Stock2405",
                    new SqlParameter("@GIOGIAOFCC", SqlDbType.NVarChar, 200) { Value = (object)(gioGiaoFcc ?? "") },
                    new SqlParameter("@NHAMAY", SqlDbType.NVarChar, 200) { Value = (object)(nhaMay ?? "") },
                    new SqlParameter("@TMPTABLE", SqlDbType.NVarChar, 128) { Value = tmpTable },
                    new SqlParameter("@DOCQRTABLE", SqlDbType.NVarChar, 128) { Value = docQRTable },
                    new SqlParameter("@LOTRESOLUTIONMODE", SqlDbType.NVarChar, 20) { Value = "FIFO_SP" }
                );

                stok = ds != null && ds.Tables.Count > 0 ? ds.Tables[0] : new DataTable();
                errors = ds != null && ds.Tables.Count > 1 ? ds.Tables[1] : new DataTable();

                if (errors.Rows.Count > 0)
                {
                    Uow.Rollback();
                    return 0;
                }

                coAnhHuongA0 = TruKhoAoTuKetQuaSP(stok, tmpTable, nhaMay, out List<string> lotsDaXuatThanhCong);
                HoanTatSauKhiTruKho(lotsDaXuatThanhCong, SYSTEM_PERFORMED_BY);
                Uow.Commit();
            }
            catch
            {
                Uow.Rollback();
                throw;
            }

            if (coAnhHuongA0) StockChangedNotifier.RaiseStockChanged();
            return stok.Rows.Count;
        }
        #endregion

        #region ConfirmStockMes
        public DeliveryStockCommandResult ConfirmStockMes(string deliveryKind, string customerNo, string qrStream,
            string performedBy, bool allowFifoException = false)
        {
            if (deliveryKind != "NORMAL" && deliveryKind != "SP" && deliveryKind != "DB")
                throw new ArgumentException("ConfirmStock chỉ hỗ trợ DeliveryKind NORMAL, SP hoặc DB.", nameof(deliveryKind));
            if (qrStream != "MAIN" && qrStream != "DB")
                throw new ArgumentException("QrStream phải là MAIN hoặc DB.", nameof(qrStream));
            if (string.IsNullOrWhiteSpace(customerNo)) throw new ArgumentException("Thiếu CustomerNo.", nameof(customerNo));
            if (string.IsNullOrWhiteSpace(performedBy)) throw new ArgumentException("Thiếu PerformedBy.", nameof(performedBy));

            string site = _site.SiteCode;
            customerNo = customerNo.Trim();
            string qrTable = qrStream == "DB" ? "FVN_DocQrCodeDb" : "FVN_DocQrCode";

            // BusinessKey ổn định theo nội dung staging + QR đã claim: gọi lại cùng nội dung -> SP trả ALREADY_CONFIRMED.
            DataTable ready = LoadData(
                @"SELECT l.TmpLineId,l.STT,l.MAHANG,l.PartNo,l.LOT,l.SOLUONG
                  FROM dbo.FVN_DeliveryTmpLine l
                  WHERE l.SiteCode=@site AND l.DeliveryKind=@kind AND l.CustomerNo=@customer
                    AND l.STATUSDOC=N'OK' AND ISNULL(l.STATUS,N'NG')<>N'OK'
                    AND NULLIF(l.LOT,N'') IS NOT NULL AND NULLIF(l.PartNo,N'') IS NOT NULL
                  ORDER BY l.TmpLineId",
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = site },
                new SqlParameter("@kind", SqlDbType.VarChar, 20) { Value = deliveryKind },
                new SqlParameter("@customer", SqlDbType.NVarChar, 30) { Value = customerNo });
            if (ready.Rows.Count == 0)
                return DeliveryStockCommandResult.Fail("Không có dòng staging đã ghép LOT để xác nhận giao hàng.");

            DataTable qr = LoadData(
                "SELECT q.QrRowId FROM dbo." + qrTable + @" q
                  JOIN dbo.FVN_DeliveryTmpLine l ON l.SiteCode=q.SiteCode AND l.STT=q.STTBAN AND l.PartNo=q.PartNoFcc AND l.MAHANG=q.MAHANGHVN
                  WHERE l.SiteCode=@site AND l.DeliveryKind=@kind AND l.CustomerNo=@customer
                    AND l.STATUSDOC=N'OK' AND ISNULL(l.STATUS,N'NG')<>N'OK'
                    AND NULLIF(l.LOT,N'') IS NOT NULL AND NULLIF(l.PartNo,N'') IS NOT NULL AND q.KETQUA=N'DG'
                  ORDER BY q.QrRowId",
                new SqlParameter("@site", SqlDbType.NVarChar, 30) { Value = site },
                new SqlParameter("@kind", SqlDbType.VarChar, 20) { Value = deliveryKind },
                new SqlParameter("@customer", SqlDbType.NVarChar, 30) { Value = customerNo });

            var fp = new StringBuilder();
            foreach (DataRow r in ready.Rows)
                fp.Append("|L:").Append(Convert.ToString(r["TmpLineId"], CultureInfo.InvariantCulture)).Append(':')
                  .Append(Convert.ToString(r["STT"], CultureInfo.InvariantCulture)).Append(':')
                  .Append(Convert.ToString(r["PartNo"]).Trim()).Append(':')
                  .Append(Convert.ToString(r["LOT"]).Trim()).Append(':')
                  .Append(Convert.ToString(r["SOLUONG"], CultureInfo.InvariantCulture));
            foreach (DataRow r in qr.Rows)
                fp.Append("|Q:").Append(Convert.ToString(r["QrRowId"], CultureInfo.InvariantCulture));

            string digest;
            using (SHA256 sha = SHA256.Create())
                digest = BitConverter.ToString(sha.ComputeHash(Encoding.UTF8.GetBytes(
                    site + "|" + deliveryKind + "|" + qrStream + "|" + customerNo + fp))).Replace("-", string.Empty);
            string businessKey = "FVN-DELIVERY-" + digest;
            string reference = "FVN/" + deliveryKind + "/" + customerNo + "/" + digest.Substring(0, 24);

            DataSet ds;
            try
            {
                ds = ExecuteStoredProcedureDataSet(
                    "dbo.usp_FVN_Delivery_ConfirmStock",
                    new SqlParameter("@SiteCode", SqlDbType.NVarChar, 30) { Value = site },
                    new SqlParameter("@DeliveryKind", SqlDbType.VarChar, 20) { Value = deliveryKind },
                    new SqlParameter("@CustomerNo", SqlDbType.NVarChar, 30) { Value = customerNo },
                    new SqlParameter("@BusinessKey", SqlDbType.NVarChar, 200) { Value = businessKey },
                    new SqlParameter("@DeliveryReference", SqlDbType.NVarChar, 100) { Value = reference },
                    new SqlParameter("@PerformedBy", SqlDbType.NVarChar, 100) { Value = performedBy.Trim() },
                    new SqlParameter("@QrStream", SqlDbType.VarChar, 10) { Value = qrStream },
                    new SqlParameter("@AllowFifoException", SqlDbType.Bit) { Value = allowFifoException });
            }
            catch (SqlException ex)
            {
                // SP tự rollback (SET XACT_ABORT ON + THROW 522xx). Báo nguyên văn lý do, không đoán.
                return DeliveryStockCommandResult.Fail("Không xác nhận được giao hàng (đã rollback): " + ex.Message);
            }

            DataTable head = ds != null && ds.Tables.Count > 0 ? ds.Tables[0] : null;
            if (head == null || head.Rows.Count == 0)
                return DeliveryStockCommandResult.Fail("usp_FVN_Delivery_ConfirmStock không trả kết quả.");

            string status = Convert.ToString(head.Rows[0]["CommandStatus"]);
            int total = head.Rows[0]["TotalQuantity"] == DBNull.Value ? 0 : Convert.ToInt32(head.Rows[0]["TotalQuantity"]);
            if (status == "ALREADY_CONFIRMED")
                return DeliveryStockCommandResult.AlreadyProcessed("Lệnh giao hàng đã được xác nhận trước đó; không trừ tồn lần nữa.", total);
            if (status != "CONFIRMED")
                return DeliveryStockCommandResult.Fail("Trạng thái lệnh giao hàng không hợp lệ: " + status);

            StockChangedNotifier.RaiseStockChanged();
            return DeliveryStockCommandResult.Ok(total);
        }
        #endregion

        #region CapNhapKhoYMVN
        public bool CapNhapKhoYMVN(int stt, string lotSl, string maHang, string ngayGiao, string gioGiao, string nhaMay, out DS_ERR_CNK error)
        {
            error = null;
            if (_cfg == null) throw new InvalidOperationException("PhieuKhoRepository cần CustomerConfig để thực hiện CapNhapKhoYMVN.");

            string tmpTable = _cfg.Delivery.TmpTable;
            string docQRTable = _cfg.Delivery.DocQRTable;
            Db.ValidateTableName(tmpTable);
            Db.ValidateTableName(docQRTable);
            if (string.IsNullOrWhiteSpace(lotSl)) return false;

            // CapNhapKhoYMVN is a direct/manual stock path. Keep the same final FIFO rule:
            // the caller must release invalid TMP rows before invoking this method.
            var lotsToProcess = new List<(string LotKey, int SoLuong)>();
            foreach (string rawPart in lotSl.Split(','))
            {
                if (string.IsNullOrWhiteSpace(rawPart)) continue;

                string part = rawPart.Trim();
                int separator = part.LastIndexOf('-');
                if (separator <= 0 || separator >= part.Length - 1 ||
                    !int.TryParse(part.Substring(separator + 1).Trim(), out int sl) || sl <= 0)
                {
                    error = new DS_ERR_CNK
                    {
                        MH = maHang,
                        LOT = part,
                        SLC = 0,
                        SLTK = 0,
                        SLT = 0,
                        Ms = "Định dạng LOT-số lượng không hợp lệ"
                    };
                    return false;
                }

                string lot = LotCodeHelper.TrimToCanonicalOrV1(part.Substring(0, separator).Trim());
                if (string.IsNullOrWhiteSpace(lot))
                {
                    error = new DS_ERR_CNK
                    {
                        MH = maHang,
                        LOT = part,
                        SLC = sl,
                        SLTK = 0,
                        SLT = sl,
                        Ms = "LOT không hợp lệ"
                    };
                    return false;
                }

                lotsToProcess.Add((lot, sl));
            }

            if (lotsToProcess.Count == 0)
            {
                error = new DS_ERR_CNK
                {
                    MH = maHang,
                    LOT = lotSl,
                    SLC = 0,
                    SLTK = 0,
                    SLT = 0,
                    Ms = "Không có LOT hợp lệ để xuất kho"
                };
                return false;
            }

            var bulkService = CreateBulkService();
            bool coAnhHuongA0 = false;
            bool daDanhDauDon = false;
            var lotsDaXuatThanhCong = new List<string>();

            Uow.Begin();
            try
            {
                foreach (var item in lotsToProcess)
                {
                    string lotKey = item.LotKey;
                    int sl = item.SoLuong;
                    // Tồn khả dụng đọc từ MES ledger (AVAILABLE = OnHand - Reserved), khoá UPDLOCK; không còn đọc STOCKTP.SLCONLAI.
                    object slConlaiRaw = ExecuteScalar(
                        @"SELECT ISNULL(SUM(b.OnHandQty - b.ReservedQty),0)
                          FROM MES.FVN_InventoryBalance AS b WITH (UPDLOCK, HOLDLOCK)
                          JOIN MES.FVN_MaterialLot AS l
                            ON l.MaterialLotId = b.MaterialLotId AND l.SiteCode = b.SiteCode
                          WHERE b.SiteCode = @site AND b.StockState = 'AVAILABLE' AND " +
                        LotCodeHelper.BuildLotMatchSql("l.LotNo", $"'{SqlHelper.Esc(lotKey)}'"));
                    int slConlai = slConlaiRaw == null || slConlaiRaw == DBNull.Value ? 0 : Convert.ToInt32(slConlaiRaw);
                    if (slConlai < sl)
                    {
                        error = new DS_ERR_CNK { MH = maHang, LOT = lotKey, SLC = sl, SLTK = slConlai, SLT = sl - slConlai, Ms = "Không đủ tồn kho" };
                        Uow.Rollback();
                        return false;
                    }

                    // Khoá tham chiếu ISSUE: CNK|ngày|giờ|nhà máy|STT|LOT (+ |S<slot> do BulkStockAdjustService thêm).
                    string ledgerKey = string.Join("|", "CNK", ngayGiao ?? "", gioGiao ?? "", nhaMay ?? "",
                        stt.ToString(CultureInfo.InvariantCulture), lotKey);
                    if (bulkService.TruKhoAoTheoLot(lotKey, sl, manageTransaction: false, ledgerReferenceKey: ledgerKey)) coAnhHuongA0 = true;
                    lotsDaXuatThanhCong.Add(lotKey);
                }

                try
                {
                    ExecuteNonQuery(
                        @"INSERT INTO LUUDOCQRCODE
                    (LOTFCC, MAHANGFCC, SLTEMFCC, LOTHVN, MAHANGHVN, SLTEMHVN,
                     STATUS, MAFCC, STT, KETQUA, NGAYXUAT, GIOXUAT, NHAMAY)
                    SELECT LEFT(LOTFCC, 500), LEFT(MAHANGFCC, 60), SLTEMFCC,
                           LEFT(LOTHVN, 500), LEFT(MAHANGHVN, 60), SLTEMHVN,
                           STATUS, LEFT(MAFCC, 50), STT, KETQUA,
                           @ngayGiao, @gioGiao, @nhaMay
                    FROM [" + docQRTable + @"]
                    WHERE MAHANGFCC = @maHang AND KETQUA = 'DG'
                      AND (STTBAN = @stt OR ISNULL(STTBAN, 0) = 0)",
                        new SqlParameter("@stt", SqlDbType.Int) { Value = stt },
                        new SqlParameter("@ngayGiao", SqlDbType.NVarChar, 50) { Value = ngayGiao ?? "" },
                        new SqlParameter("@gioGiao", SqlDbType.NVarChar, 50) { Value = gioGiao ?? "" },
                        new SqlParameter("@nhaMay", SqlDbType.NVarChar, 200) { Value = nhaMay ?? "" },
                        new SqlParameter("@maHang", SqlDbType.NVarChar, 100) { Value = maHang ?? "" });
                }
                catch (SqlException ex) when (ex.Number == 8152)
                {
                    throw new InvalidOperationException(
                        DiagnoseTruncation(ex, docQRTable, "LUUDOCQRCODE",
                            "MAHANGFCC = @maHang AND KETQUA = 'DG' AND (STTBAN = @stt OR ISNULL(STTBAN, 0) = 0)",
                            new[]
                            {
                                new TruncMap("LOTFCC", "LOTFCC", 500), new TruncMap("MAHANGFCC", "MAHANGFCC", 60),
                                new TruncMap("LOTHVN", "LOTHVN", 500), new TruncMap("MAHANGHVN", "MAHANGHVN", 60),
                                new TruncMap("STATUS", "STATUS", 0), new TruncMap("MAFCC", "MAFCC", 50),
                                new TruncMap("KETQUA", "KETQUA", 0)
                            },
                            new[]
                            {
                                new TruncParam("@nhaMay -> NHAMAY", "NHAMAY", (nhaMay ?? "").Length),
                                new TruncParam("@gioGiao -> GIOXUAT", "GIOXUAT", (gioGiao ?? "").Length)
                            },
                            maHang, stt), ex);
                }

                // Ghi Chú: chỉ chép khi cả TMP và LUUPHIEUGIAOHANG đều có cột Note.
                bool coNote = Convert.ToInt32(ExecuteScalar(
                    // COL_LENGTH không đi qua synonym (trả NULL): giải synonym về bảng gốc trước khi kiểm tra cột.
                    @"SELECT CASE WHEN COL_LENGTH(ISNULL((SELECT sy.base_object_name FROM sys.synonyms sy WHERE sy.object_id = OBJECT_ID(@t)), @t), 'Note') IS NOT NULL
                                   AND COL_LENGTH('dbo.FVN_LUUPHIEUGIAOHANG', 'Note') IS NOT NULL THEN 1 ELSE 0 END",
                    new SqlParameter("@t", SqlDbType.NVarChar, 256) { Value = "dbo." + tmpTable })) == 1;
                string noteCol = coNote ? ", Note" : "";
                string noteSel = coNote ? ", LEFT(Note, 250)" : "";

                try
                {
                    ExecuteNonQuery(
                        @"INSERT INTO FVN_LUUPHIEUGIAOHANG
                    (STT, CUA, TRUYEN, MAHANG, TENHANG, LOT, DV, SOLUONG,
                     NGAYGIAO, GIOGIAO, STATUS, STATUSDOC, GearYMVN, NHAMAY, GIOGIAOFCC, PO_NO, TTPHIEU" + noteCol + @")
                    SELECT STT, CUA, TRUYEN, MAHANG, TENHANG, LOT, DV, SOLUONG,
                           NGAYGIAO, GIOGIAO, 'OK', ISNULL(STATUSDOC, ''), ISNULL(GEAR,''), @nhaMay,
                           CONVERT(VARCHAR(8), GETDATE(), 108), ISNULL(PO_NO,''), ISNULL(TTPHIEU,'')" + noteSel + @"
                    FROM [" + tmpTable + @"]
                    WHERE STT = @stt AND STATUS = 'NG'",
                        new SqlParameter("@nhaMay", SqlDbType.NVarChar, 200) { Value = nhaMay ?? "" },
                        new SqlParameter("@stt", SqlDbType.Int) { Value = stt });
                }
                catch (SqlException ex) when (ex.Number == 8152)
                {
                    throw new InvalidOperationException(
                        DiagnoseTruncation(ex, tmpTable, "LUUPHIEUGIAOHANG",
                            "STT = @stt AND STATUS = 'NG'",
                            new[]
                            {
                                new TruncMap("CUA", "CUA", 0), new TruncMap("TRUYEN", "TRUYEN", 0),
                                new TruncMap("MAHANG", "MAHANG", 0), new TruncMap("TENHANG", "TENHANG", 0),
                                new TruncMap("LOT", "LOT", 0), new TruncMap("DV", "DV", 0),
                                new TruncMap("GIOGIAO", "GIOGIAO", 0), new TruncMap("STATUSDOC", "STATUSDOC", 0),
                                new TruncMap("GEAR", "GearYMVN", 0), new TruncMap("PO_NO", "PO_NO", 0),
                                new TruncMap("TTPHIEU", "TTPHIEU", 0)
                            },
                            new[]
                            {
                                new TruncParam("@nhaMay -> NHAMAY", "NHAMAY", (nhaMay ?? "").Length),
                                new TruncParam("'OK' -> STATUS", "STATUS", 2),
                                new TruncParam("GETDATE() hh:mm:ss -> GIOGIAOFCC", "GIOGIAOFCC", 8)
                            },
                            maHang, stt), ex);
                }

                int updatedTmp = ExecuteNonQuery($"UPDATE [{tmpTable}] SET STATUS = 'OK' WHERE STT = @stt AND STATUS = 'NG'", new SqlParameter("@stt", SqlDbType.Int) { Value = stt });
                if (updatedTmp != 1)
                    throw new InvalidOperationException($"Không thể xác nhận phiếu giao STT={stt}: trạng thái đã thay đổi hoặc không còn tồn tại.");
                ExecuteNonQuery($"DELETE FROM [{docQRTable}] WHERE MAHANGFCC = @maHang AND KETQUA = 'DG' AND (STTBAN = @stt OR ISNULL(STTBAN, 0) = 0)", new SqlParameter("@maHang", SqlDbType.NVarChar, 100) { Value = maHang ?? "" }, new SqlParameter("@stt", SqlDbType.Int) { Value = stt });

                HoanTatSauKhiTruKho(lotsDaXuatThanhCong, SYSTEM_PERFORMED_BY);

                if (!string.IsNullOrEmpty(_cfg.Delivery.OrderTable))
                {
                    DataTable tmpRow = LoadData(
                        $"SELECT ISNULL(PO_NO,'') AS PO_NO, NGAYGIAO, ISNULL(GIOGIAO,'') AS GIOGIAO FROM [{tmpTable}] WHERE STT = @stt",
                        new SqlParameter("@stt", SqlDbType.Int) { Value = stt });
                    OrderLineKey key = BuildOrderLineKeyFromTmp(tmpRow, maHang, gioGiao);
                    if (key != null && DanhDauDaGiao(key, _cfg) > 0)
                        daDanhDauDon = true;
                }

                Uow.Commit();
            }
            catch
            {
                Uow.Rollback();
                throw;
            }

            if (daDanhDauDon) NotifyPartRequestsAfterDelivery();
            if (coAnhHuongA0) StockChangedNotifier.RaiseStockChanged();
            return true;
        }
        #endregion

        #region Chẩn đoán lỗi "String or binary data would be truncated" (SQL 2016 RTM không báo tên cột)
        private sealed class TruncMap
        {
            public readonly string Src, Dst; public readonly int Cap;
            public TruncMap(string src, string dst, int cap) { Src = src; Dst = dst; Cap = cap; }
        }

        private sealed class TruncParam
        {
            public readonly string Label, Dst; public readonly int Len;
            public TruncParam(string label, string dst, int len) { Label = label; Dst = dst; Len = len; }
        }

        /// <summary>
        /// Chỉ chạy khi INSERT vừa lỗi 8152. So độ dài lớn nhất của dữ liệu nguồn (đúng điều kiện WHERE
        /// của INSERT) với độ dài cột đích và trả về thông báo nêu rõ bảng/cột bị tràn.
        /// Không làm hỏng lỗi gốc: nếu chẩn đoán thất bại thì trả lại thông báo gốc.
        /// </summary>
        private string DiagnoseTruncation(SqlException original, string srcTable, string dstTable,
            string whereClause, TruncMap[] maps, TruncParam[] extras, string maHang, int stt)
        {
            string head = "Dữ liệu quá dài so với cột trong bảng " + dstTable + ". ";
            try
            {
                // 1) Độ dài cột đích (ký tự). -1 = MAX
                DataTable dst = LoadData(
                    @"SELECT c.name AS COTEN,
                             CASE WHEN c.max_length = -1 THEN 2147483647
                                  WHEN ty.name IN ('nvarchar','nchar') THEN c.max_length / 2
                                  ELSE c.max_length END AS DSTLEN
                      FROM sys.columns c
                      JOIN sys.types ty ON ty.user_type_id = c.user_type_id
                      WHERE c.object_id = OBJECT_ID(@tbl)",
                    new SqlParameter("@tbl", SqlDbType.NVarChar, 300) { Value = "dbo." + dstTable });

                var dstLen = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
                foreach (DataRow r in dst.Rows)
                    dstLen[Convert.ToString(r["COTEN"])] = Convert.ToInt32(r["DSTLEN"]);

                // 2) Độ dài lớn nhất của từng cột nguồn
                var parts = new List<string>();
                foreach (TruncMap m in maps)
                    parts.Add("SELECT '" + m.Src + "' AS COTEN, MAX(LEN(CONVERT(nvarchar(max), [" + m.Src + "]))) AS SRCLEN FROM ["
                              + srcTable + "] WHERE " + whereClause);

                DataTable src = LoadData(string.Join(" UNION ALL ", parts.ToArray()),
                    new SqlParameter("@stt", SqlDbType.Int) { Value = stt },
                    new SqlParameter("@maHang", SqlDbType.NVarChar, 100) { Value = maHang ?? "" });

                var errors = new List<string>();
                foreach (TruncMap m in maps)
                {
                    DataRow[] rows = src.Select("COTEN = '" + m.Src + "'");
                    if (rows.Length == 0 || rows[0]["SRCLEN"] == DBNull.Value) continue;
                    int len = Convert.ToInt32(rows[0]["SRCLEN"]);
                    if (m.Cap > 0 && len > m.Cap) len = m.Cap;          // đã bị LEFT() cắt
                    int max;
                    if (!dstLen.TryGetValue(m.Dst, out max))
                    { errors.Add("Cột " + m.Dst + " không tồn tại trong " + dstTable); continue; }
                    if (len > max)
                        errors.Add(dstTable + "." + m.Dst + ": dữ liệu dài " + len + " ký tự > cột đích " + max
                                   + " (nguồn: " + srcTable + "." + m.Src + ")");
                }
                foreach (TruncParam e in extras)
                {
                    int max;
                    if (dstLen.TryGetValue(e.Dst, out max) && e.Len > max)
                        errors.Add(dstTable + "." + e.Dst + ": giá trị " + e.Label + " dài " + e.Len + " > cột đích " + max);
                }

                if (errors.Count > 0)
                    return head + "Cột bị tràn:\r\n- " + string.Join("\r\n- ", errors.ToArray())
                           + "\r\n(Mã hàng " + maHang + ", STT " + stt + ")";

                return head + "Không tìm thấy cột tràn trong các cột đã kiểm tra (MAHANG=" + maHang + ", STT=" + stt
                       + "); có thể là trigger hoặc cột khác. Lỗi gốc: " + original.Message;
            }
            catch (Exception diagEx)
            {
                return original.Message + " [không chẩn đoán được cột: " + diagEx.Message + "]";
            }
        }
        #endregion

        /// <summary>
        /// Sau khi giao hàng commit: dòng đơn vừa chuyển IsDelivered thì yêu cầu CORQ của dòng đó phải được đối soát
        /// (import hủy request chưa xuất, không đụng request đã xuất). Chạy nền, gộp lần chạy, không ném lỗi.
        /// </summary>
        private void NotifyPartRequestsAfterDelivery()
        {
            try
            {
                if (_cfg == null || _cfg.Delivery == null || string.IsNullOrWhiteSpace(_cfg.Delivery.OrderTable)) return;
                PCTP.Modules.GiaoHangKhach.Services.CustomerOrderPartReconciler.RequestBackground(
                    _site.SiteCode, _cfg.CustomerNo, _cfg.Delivery.OrderTable);
            }
            catch { /* đối soát CORQ không được làm hỏng giao hàng đã commit */ }
        }

        #region DanhDauDaGiao
        /// <summary>
        /// Đánh dấu đã giao đúng một dòng đơn (PO + mã hàng + ngày + giờ:phút).
        /// Trước đây chỉ lọc PO + mã hàng + NGÀY nên giao đợt 08:00 cũng đánh dấu luôn đợt 14:00.
        /// </summary>
        public int DanhDauDaGiao(OrderLineKey key, CustomerConfig cfg)
        {
            if (key == null) throw new ArgumentNullException(nameof(key));
            if (cfg == null || string.IsNullOrEmpty(cfg.Delivery.OrderTable)) return 0;
            Db.ValidateTableName(cfg.Delivery.OrderTable);
            return ExecuteNonQuery(
                OrderTableSql.MarkDelivered(cfg.Delivery.OrderTable),
                new SqlParameter("@po", SqlDbType.NVarChar, 100) { Value = key.PoNo },
                new SqlParameter("@pno", SqlDbType.NVarChar, 100) { Value = key.MaHang },
                new SqlParameter("@ng", SqlDbType.Date) { Value = key.NgayGiao },
                new SqlParameter("@hh", SqlDbType.Int) { Value = key.GioGiao.Hours },
                new SqlParameter("@mi", SqlDbType.Int) { Value = key.GioGiao.Minutes });
        }

        /// <summary>
        /// Dựng khoá từ dòng TMP. Trả về null khi dòng không có PO hoặc không có ngày giao
        /// (giữ nguyên hành vi cũ: không đánh dấu). PO + ngày có nhưng không đọc được thì ném lỗi,
        /// vì lặng lẽ đoán giờ sẽ đánh dấu nhầm đợt giao khác.
        /// </summary>
        private static OrderLineKey BuildOrderLineKeyFromTmp(DataTable tmpRow, string maHang, string gioGiaoOverride = null)
        {
            if (tmpRow == null || tmpRow.Rows.Count == 0) return null;
            DataRow row = tmpRow.Rows[0];

            string poNo = Convert.ToString(row["PO_NO"])?.Trim() ?? "";
            if (poNo.Length == 0 || string.IsNullOrWhiteSpace(maHang) || row["NGAYGIAO"] == DBNull.Value) return null;

            string gio = string.IsNullOrWhiteSpace(gioGiaoOverride)
                ? Convert.ToString(row["GIOGIAO"])
                : gioGiaoOverride;
            return OrderLineKey.FromTmpValues(poNo, maHang, row["NGAYGIAO"], gio);
        }
        #endregion

        #region Bắt buộc pick chờ giao (HTN)
        private sealed class PickNeed
        {
            public string Lot;
            public int SoLuong;
            public int Stt;
        }

        private static DataTable TaoBangLoiPick()
        {
            var t = new DataTable("Table");
            t.Columns.Add("MH", typeof(string));
            t.Columns.Add("LOT", typeof(string));
            t.Columns.Add("SLC", typeof(int));    // cần giao
            t.Columns.Add("SLTK", typeof(int));   // đã pick (đang chờ giao)
            t.Columns.Add("SLT", typeof(int));    // thiếu
            t.Columns.Add("STATUS", typeof(string));
            return t;
        }

        /// <summary>
        /// Với mỗi LOT SP đã trừ STOCKTP: phải có các dòng FVN_HangChoGiao (ChoGiao, GiaoHang) khớp LOT
        /// (LotCodeHelper) với tổng số lượng ĐÚNG BẰNG số lượng cần giao. Đủ -> đóng các dòng đó (DaGiao) +
        /// ghi EXPORT_CONFIRMED_HVN. Không đụng SlotLot. Thiếu/sai -> trả bảng lỗi (cột như bảng lỗi của SP:
        /// MH, LOT, SLC, SLTK, SLT, STATUS) và KHÔNG đóng dòng nào; caller phải rollback.
        /// </summary>
        private DataTable XacNhanTheoChoGiao(DataTable stok, string tmpTable)
        {
            DataTable err = TaoBangLoiPick();
            if (stok == null || stok.Rows.Count == 0) return err;
            if (!Uow.IsInTransaction)
                throw new InvalidOperationException("XacNhanTheoChoGiao phải chạy trong transaction giao hàng hiện tại.");
            if (!stok.Columns.Contains("LOT") || !stok.Columns.Contains("SOLUONG"))
                throw new InvalidOperationException(
                    "Stored procedure trả về dữ liệu xuất kho nhưng thiếu cột LOT/SOLUONG; huỷ giao dịch.");

            // 1) Gom nhu cầu theo LOT (LOT cũ 13 ký tự / mới 20 ký tự coi là cùng khoá).
            var needs = new List<PickNeed>();
            foreach (DataRow row in stok.Rows)
            {
                string lot = LotCodeHelper.TrimToCanonicalOrV1(row["LOT"]?.ToString());
                int sl;
                try { sl = row["SOLUONG"] == DBNull.Value ? 0 : Convert.ToInt32(row["SOLUONG"]); }
                catch (Exception ex)
                { throw new InvalidOperationException("Stored procedure trả về SOLUONG không hợp lệ; huỷ giao dịch.", ex); }
                if (string.IsNullOrWhiteSpace(lot) || sl <= 0)
                    throw new InvalidOperationException(
                        $"Stored procedure trả về LOT/SOLUONG không hợp lệ (LOT='{lot}', SOLUONG={sl}); huỷ giao dịch.");

                int stt = 0;
                if (stok.Columns.Contains("STT") && row["STT"] != DBNull.Value)
                    int.TryParse(row["STT"].ToString(), out stt);

                PickNeed n = needs.FirstOrDefault(x => LotCodeHelper.AreLotKeysEquivalent(x.Lot, lot));
                if (n == null) needs.Add(new PickNeed { Lot = lot, SoLuong = sl, Stt = stt });
                else n.SoLuong += sl;
            }

            // 2) Đối chiếu từng LOT với hàng chờ giao đã pick.
            var toClose = new List<DataRow>();
            foreach (PickNeed need in needs)
            {
                string maHang = "";
                if (need.Stt > 0)
                {
                    DataTable mh = LoadData($"SELECT TOP 1 ISNULL(MAHANG,'') AS MAHANG FROM [{tmpTable}] WHERE STT=@stt",
                        new SqlParameter("@stt", SqlDbType.Int) { Value = need.Stt });
                    if (mh.Rows.Count > 0) maHang = Convert.ToString(mh.Rows[0]["MAHANG"])?.Trim() ?? "";
                }

                DataTable rows = LoadData(
                    @"SELECT Id, MaHang, LotGoc, LotThung, SoLuong, SlotIdNguon
                      FROM FVN_HangChoGiao WITH (UPDLOCK, ROWLOCK)
                      WHERE SiteCode = @site AND TrangThai = @cg AND LoaiYeuCauGiao = @loai AND "
                    + LotCodeHelper.BuildLotMatchSql("LotGoc", "@lot") + @"
                      ORDER BY Id",
                    new SqlParameter("@cg", SqlDbType.NVarChar, 60) { Value = HangChoGiaoStatus.ChoGiao.ToString() },
                    new SqlParameter("@loai", SqlDbType.NVarChar, 60) { Value = HangChoGiaoLoai.GiaoHang.ToString() },
                    new SqlParameter("@lot", SqlDbType.NVarChar, 200) { Value = need.Lot });

                int tongPick = 0;
                foreach (DataRow r in rows.Rows) tongPick += Convert.ToInt32(r["SoLuong"]);

                if (tongPick < need.SoLuong)
                {
                    DataRow e = err.NewRow();
                    e["MH"] = maHang; e["LOT"] = need.Lot;
                    e["SLC"] = need.SoLuong; e["SLTK"] = tongPick; e["SLT"] = need.SoLuong - tongPick;
                    e["STATUS"] = tongPick == 0
                        ? "LOT chưa được pick vào hàng chờ giao. Hãy pick đúng LOT rồi cập nhật kho lại."
                        : "Pick chưa đủ hàng chờ giao. Hãy pick bổ sung rồi cập nhật kho lại.";
                    err.Rows.Add(e);
                    continue;
                }

                // Lấy nguyên từng dòng chờ giao (không tách dòng) cho tới khi đúng bằng số lượng cần giao.
                int daLay = 0;
                var chon = new List<DataRow>();
                foreach (DataRow r in rows.Rows)
                {
                    if (daLay >= need.SoLuong) break;
                    daLay += Convert.ToInt32(r["SoLuong"]);
                    chon.Add(r);
                }

                if (daLay != need.SoLuong)
                {
                    DataRow e = err.NewRow();
                    e["MH"] = maHang; e["LOT"] = need.Lot;
                    e["SLC"] = need.SoLuong; e["SLTK"] = tongPick; e["SLT"] = 0;
                    e["STATUS"] = "Số lượng pick không khớp số lượng giao (các dòng chờ giao: "
                        + string.Join(" + ", rows.AsEnumerable().Select(x => Convert.ToString(x["SoLuong"])).ToArray())
                        + " = " + tongPick + ", cần giao " + need.SoLuong + "). Hãy huỷ chờ giao/pick lại cho khớp.";
                    err.Rows.Add(e);
                    continue;
                }

                toClose.AddRange(chon);
            }

            if (err.Rows.Count > 0) return err;

            // 3) Đủ và khớp tất cả LOT -> đóng chờ giao + lịch sử. KHÔNG trừ SlotLot (đã trừ lúc pick).
            foreach (DataRow r in toClose)
            {
                int id = Convert.ToInt32(r["Id"]);
                int affected = ExecuteNonQuery(
                    @"UPDATE FVN_HangChoGiao
                      SET TrangThai = @dg, NgayGiao = GETDATE(), NguoiGiao = @ng
                      WHERE SiteCode = @site AND Id = @id AND TrangThai = @cg",
                    new SqlParameter("@dg", SqlDbType.NVarChar, 60) { Value = HangChoGiaoStatus.DaGiao.ToString() },
                    new SqlParameter("@ng", SqlDbType.NVarChar, 100) { Value = SYSTEM_PERFORMED_BY },
                    new SqlParameter("@id", SqlDbType.Int) { Value = id },
                    new SqlParameter("@cg", SqlDbType.NVarChar, 60) { Value = HangChoGiaoStatus.ChoGiao.ToString() });
                if (affected != 1)
                    throw new InvalidOperationException(
                        $"Hàng chờ giao Id={id} đã thay đổi trạng thái trong lúc cập nhật kho; huỷ giao dịch.");

                // Luôn ghi lịch sử xuất kho, kể cả khi dòng chờ giao không có SlotIdNguon
                // (trước đây bỏ qua -> STOCKTP đã trừ nhưng báo cáo Lịch sử kho không thấy dòng xuất).
                _historyRepo.SaveHistory(
                    "EXPORT_CONFIRMED_HVN", Convert.ToString(r["MaHang"]),
                    new LotInfo
                    {
                        LotNo = Convert.ToString(r["LotGoc"]),
                        Quantity = Convert.ToInt32(r["SoLuong"]),
                        TemCode = r["LotThung"] == DBNull.Value ? null : Convert.ToString(r["LotThung"])
                    },
                    fromSlotId: r["SlotIdNguon"] == DBNull.Value ? (int?)null : Convert.ToInt32(r["SlotIdNguon"]),
                    toSlotId: null, performedBy: SYSTEM_PERFORMED_BY);

                // Pick chỉ trừ SlotLot (hàng chờ giao), chưa đụng sổ cái. Đây là điểm DUY NHẤT trừ sổ cái cho luồng Pick:
                // ISSUE tại đúng Slot nguồn, khoá ổn định theo Id dòng chờ giao (retry/ghi trùng bị Export từ chối),
                // cùng transaction giao hàng nên lỗi thì cả phiếu rollback. Export theo SlotId + LOT không trừ SlotLot lần hai.
                if (r["SlotIdNguon"] == DBNull.Value)
                    throw new InvalidOperationException(
                        $"Hàng chờ giao Id={id} không có SlotIdNguon; không ghi được ISSUE lên sổ cái; huỷ giao dịch.");
                var issue = _stockMovement.Export(new StockMovementRequest
                {
                    MovementType = StockMovementRequest.Types.Export,
                    SlotId = Convert.ToInt32(r["SlotIdNguon"]),
                    LotNo = Convert.ToString(r["LotGoc"]),
                    ItemCode = Convert.ToString(r["MaHang"]),
                    Quantity = Convert.ToInt32(r["SoLuong"]),
                    OccurredAt = DateTime.Now,
                    PerformedBy = SYSTEM_PERFORMED_BY,
                    ReferenceType = "CNK_PICK",
                    ReferenceId = "HCG|" + id.ToString(CultureInfo.InvariantCulture),
                    Reason = "EXPORT_CNK_PICK_LEDGER_ISSUE"
                });
                if (!issue.Success)
                    throw new InvalidOperationException(
                        $"Không ghi được ISSUE sổ cái cho hàng chờ giao Id={id} (LOT {Convert.ToString(r["LotGoc"])}): "
                        + (issue.Message ?? "Stock movement thất bại."));
            }

            return err;
        }
        #endregion

        #region Private Helpers
        /// <summary>
        /// Trừ SlotLot VÀ ghi ISSUE lên MES ledger cho từng (STT, LOT) mà Usp_Qrcode_Update_Stock2405 (migration 202) trả về.
        /// Proc 202 chỉ KIỂM TRA tồn trên sổ cái, không ghi ISSUE; trước đây đường này gọi TruKhoAoTheoLot không có
        /// ledgerReferenceKey nên chỉ trừ SlotLot và sổ cái không bao giờ giảm. Giờ mỗi dòng mang khoá
        /// CNK|ngày|giờ|nhà máy|STT|LOT (BulkStockAdjustService thêm |S&lt;slot&gt;): retry không ghi đôi, ISSUE trùng khoá làm cả phiếu rollback.
        /// Cùng (STT, LOT) xuất hiện nhiều dòng được cộng dồn trước khi ghi để khoá không tự va chạm.
        /// </summary>
        private bool TruKhoAoTuKetQuaSP(DataTable stok, string tmpTable, string nhaMay, out List<string> lotsDaXuatThanhCong)
        {
            lotsDaXuatThanhCong = new List<string>();
            bool coAnhHuongA0 = false;
            if (stok == null || stok.Rows.Count == 0) return false;
            if (!stok.Columns.Contains("LOT") || !stok.Columns.Contains("SOLUONG"))
                throw new InvalidOperationException(
                    "Stored procedure trả về dữ liệu xuất kho nhưng thiếu cột LOT/SOLUONG; huỷ giao dịch để tránh lệch sổ cái và SlotLot.");
            if (!stok.Columns.Contains("STT"))
                throw new InvalidOperationException(
                    "Stored procedure trả về dữ liệu xuất kho nhưng thiếu cột STT; không dựng được khoá idempotency của ISSUE; huỷ giao dịch.");
            Db.ValidateTableName(tmpTable);

            // Gom (STT, LOT) theo đúng thứ tự proc trả về.
            var lines = new List<KeyValuePair<string, int>>();
            var sttOf = new Dictionary<string, int>(StringComparer.Ordinal);
            foreach (DataRow row in stok.Rows)
            {
                string lot = LotCodeHelper.TrimToCanonicalOrV1(row["LOT"]?.ToString());
                int sl;
                try
                {
                    sl = row["SOLUONG"] == DBNull.Value ? 0 : Convert.ToInt32(row["SOLUONG"]);
                }
                catch (Exception ex)
                {
                    throw new InvalidOperationException(
                        "Stored procedure trả về SOLUONG không hợp lệ; huỷ giao dịch xuất kho.", ex);
                }

                if (string.IsNullOrWhiteSpace(lot) || sl <= 0)
                    throw new InvalidOperationException(
                        $"Stored procedure trả về LOT/SOLUONG không hợp lệ (LOT='{lot}', SOLUONG={sl}); huỷ giao dịch xuất kho.");

                int stt = 0;
                if (row["STT"] != DBNull.Value) int.TryParse(Convert.ToString(row["STT"]), out stt);
                if (stt <= 0)
                    throw new InvalidOperationException(
                        $"Stored procedure trả về STT không hợp lệ cho LOT '{lot}'; huỷ giao dịch xuất kho.");

                string k = stt.ToString(CultureInfo.InvariantCulture) + "\u0001" + lot;
                int idx = lines.FindIndex(x => x.Key == k);
                if (idx < 0) { lines.Add(new KeyValuePair<string, int>(k, sl)); sttOf[k] = stt; }
                else lines[idx] = new KeyValuePair<string, int>(k, lines[idx].Value + sl);
            }

            var bulkService = CreateBulkService();
            var tmpKeyCache = new Dictionary<int, string>();
            foreach (var line in lines)
            {
                int stt = sttOf[line.Key];
                string lot = line.Key.Substring(line.Key.IndexOf('\u0001') + 1);
                int sl = line.Value;

                // Ngày + giờ giao lấy từ chính dòng TMP của STT: GIOGIAO chỉ là giờ, thiếu ngày thì khoá của hai ngày liền nhau sẽ trùng.
                if (!tmpKeyCache.TryGetValue(stt, out string ngayGio))
                {
                    DataTable tmpRow = LoadData(
                        $"SELECT TOP 1 CONVERT(nvarchar(30), NGAYGIAO, 112) AS D, ISNULL(GIOGIAO, '') AS G FROM [{tmpTable}] WHERE STT = @stt ORDER BY STT",
                        new SqlParameter("@stt", SqlDbType.Int) { Value = stt });
                    if (tmpRow == null || tmpRow.Rows.Count == 0)
                        throw new InvalidOperationException(
                            $"Không tìm thấy dòng STT={stt} trong {tmpTable}; không dựng được khoá ISSUE; huỷ giao dịch xuất kho.");
                    ngayGio = Convert.ToString(tmpRow.Rows[0]["D"]).Trim() + "|" + Convert.ToString(tmpRow.Rows[0]["G"]).Trim();
                    tmpKeyCache[stt] = ngayGio;
                }

                string ledgerKey = string.Join("|", "CNK", ngayGio, (nhaMay ?? "").Trim(),
                    stt.ToString(CultureInfo.InvariantCulture), lot);

                if (bulkService.TruKhoAoTheoLot(lot, sl, manageTransaction: false, ledgerReferenceKey: ledgerKey))
                    coAnhHuongA0 = true;
                lotsDaXuatThanhCong.Add(lot);
            }
            return coAnhHuongA0;
        }

        private void HoanTatSauKhiTruKho(List<string> lotsDaXuatThanhCong, string performedBy)
        {
            if (lotsDaXuatThanhCong == null || lotsDaXuatThanhCong.Count == 0) return;
            if (!Uow.IsInTransaction)
                throw new InvalidOperationException("HoanTatSauKhiTruKho phải tham gia transaction giao hàng hiện tại.");
            if (_hangChoGiaoRepo == null)
                throw new InvalidOperationException("Chưa cấu hình IHangChoGiaoRepository; không thể hoàn tất hàng chờ giao một cách an toàn.");

            List<HangChoGiao> closedItems = _hangChoGiaoRepo.CloseChoGiaoTheoLotAndReturn(
                Connection, Transaction, lotsDaXuatThanhCong, performedBy);
            if (closedItems == null) return;

            foreach (var it in closedItems)
            {
                _historyRepo.SaveHistory(
                    "EXPORT_CONFIRMED_HVN", it.MaHang,
                    new LotInfo { LotNo = it.LotGoc, Quantity = it.SoLuong, TemCode = it.LotThung },
                    fromSlotId: it.SlotIdNguon, toSlotId: null, performedBy: performedBy);
            }
        }
        #endregion
    }
}
