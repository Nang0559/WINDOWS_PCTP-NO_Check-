using PCTP.Modules.GiaoHangKhach.Intefaces;
using PCTP.Modules.GiaoHangKhach;
using PCTP.Modules.GiaoHangKhach.Intefaces.PhieuGiao;
using System;
using System.Collections.Generic;
using System.Data;
using System.Linq;

namespace PCTP.Modules.GiaoHangKhach.Services
{
    public sealed class FifoSessionService
    {
        private readonly IItemFifoConfigRepository _configRepository;
        private readonly IPhieuLotRepository _lotRepository;
        private readonly PhieuSqlExecutor _db;
        private readonly DeliveryStockPartResolver _partResolver;
        private readonly string _siteCode;
        private readonly string _customerNo;

        public FifoSessionService(
            IItemFifoConfigRepository configRepository,
            IPhieuLotRepository lotRepository,
            PhieuSqlExecutor db,
            string siteCode,
            string customerNo)
        {
            _configRepository = configRepository ?? throw new ArgumentNullException(nameof(configRepository));
            _lotRepository = lotRepository ?? throw new ArgumentNullException(nameof(lotRepository));
            _db = db ?? throw new ArgumentNullException(nameof(db));
            _siteCode = string.IsNullOrWhiteSpace(siteCode) ? null : siteCode.Trim();
            _customerNo = string.IsNullOrWhiteSpace(customerNo) ? null : customerNo.Trim();
            _partResolver = new DeliveryStockPartResolver();
        }

        public void Initialize(FifoSessionState state, DataTable orderRows)
        {
            if (string.IsNullOrWhiteSpace(_customerNo))
                throw new InvalidOperationException("Chưa cấu hình CustomerNo; không thể khởi tạo FIFO theo mapping khách hàng.");
            if (state == null) throw new ArgumentNullException(nameof(state));

            state.Reset();
            if (orderRows == null || orderRows.Rows.Count == 0) return;

            var grouped = orderRows.AsEnumerable()
                .Select(row => new
                {
                    ItemCode = GetString(row, "MAHANG", "MAHANGFCC", "MAHANGHVN"),
                    Quantity = GetInt(row, "SOLUONG", "SLGIAO", "SLXUAT", "SL")
                })
                .Where(x => !string.IsNullOrEmpty(x.ItemCode) && x.Quantity > 0)
                .GroupBy(x => x.ItemCode, StringComparer.OrdinalIgnoreCase)
                .Select(g => new { ItemCode = g.Key, NeedQty = g.Sum(x => x.Quantity) })
                .ToList();

            InitializeParts(state, grouped.Select(x => new FifoOrderLine { ItemCode = x.ItemCode, NeedQty = x.NeedQty }));
        }

        public void InitializeFromTables(FifoSessionState state, string tmpTable, string docQrTable)
        {
            if (string.IsNullOrWhiteSpace(_customerNo))
                throw new InvalidOperationException("Chưa cấu hình CustomerNo; không thể khởi tạo FIFO theo mapping khách hàng.");
            if (state == null) throw new ArgumentNullException(nameof(state));
            _db.ValidateTableName(tmpTable);
            _db.ValidateTableName(docQrTable);

            // TMP có cột STATUS ('OK' = đã Cập nhật kho, SLCONLAI đã trừ) thì mới nhận biết được dòng
            // đã có LOT nhưng kho CHƯA trừ.
            DataTable statusProbe = _db.LoadData($"SELECT COL_LENGTH(N'dbo.[{tmpTable}]', N'STATUS') AS L");
            bool hasStatus = statusProbe.Rows.Count > 0 && statusProbe.Rows[0]["L"] != DBNull.Value;

            // Dòng chưa có LOT (còn phải giao).
            DataTable orders = _db.LoadData($@"
SELECT t.MAHANG, SUM(ISNULL(t.SOLUONG, 0)) AS SOLUONG
FROM [{tmpTable}] t
WHERE (t.LOT = '' OR t.LOT IS NULL)
GROUP BY t.MAHANG");

            // Tem đã đọc nhưng chưa Hoàn thành (chưa DG).
            DataTable scannedRows = _db.LoadData($@"
SELECT STT, MAHANGFCC, LOTFCC, SLTEMFCC
FROM [{docQrTable}]
WHERE ISNULL(KETQUA, '') <> 'DG'");

            // Dòng đã có LOT nhưng chưa Cập nhật kho: kho vẫn còn tính lượng này.
            DataTable allocatedRows = hasStatus
                ? _db.LoadData($@"
SELECT t.STT, t.MAHANG, t.LOT, t.SOLUONG
FROM [{tmpTable}] t
WHERE t.LOT IS NOT NULL AND t.LOT <> ''
  AND UPPER(LTRIM(RTRIM(ISNULL(t.[STATUS], '')))) <> 'OK'")
                : new DataTable();

            var allocatedMap = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            foreach (DataRow row in allocatedRows.Rows)
            {
                string part = row["MAHANG"]?.ToString()?.Trim() ?? string.Empty;
                if (string.IsNullOrEmpty(part)) continue;
                int qty = row["SOLUONG"] == DBNull.Value ? 0 : Convert.ToInt32(row["SOLUONG"]);
                allocatedMap[part] = (allocatedMap.TryGetValue(part, out int current) ? current : 0) + qty;
            }

            var orderLines = new List<FifoOrderLine>();
            foreach (DataRow row in orders.Rows)
            {
                string customerPartNo = row["MAHANG"]?.ToString()?.Trim() ?? string.Empty;
                if (string.IsNullOrEmpty(customerPartNo)) continue;

                int orderQty = row["SOLUONG"] == DBNull.Value ? 0 : Convert.ToInt32(row["SOLUONG"]);
                int allocatedQty = allocatedMap.TryGetValue(customerPartNo, out int allocatedValue) ? allocatedValue : 0;
                int fifoNeed = orderQty + allocatedQty;
                if (fifoNeed <= 0) continue;

                // Order MAHANG is CustomerPartNo. InitializeParts expands it to each allowed factory PartNo;
                // already-scanned FCC LOTs are then reserved by their actual factory code below.
                orderLines.Add(new FifoOrderLine { ItemCode = customerPartNo, NeedQty = fifoNeed });
            }

            state.Reset();
            InitializeParts(state, orderLines);

            // Trừ lượng LOT mà các dòng đã có LOT (chưa Cập nhật kho) đã dùng. STT âm để không trùng STT tem QR.
            foreach (DataRow row in allocatedRows.Rows)
            {
                int stt = row["STT"] == DBNull.Value ? 0 : Convert.ToInt32(row["STT"]);
                int qty = row["SOLUONG"] == DBNull.Value ? 0 : Convert.ToInt32(row["SOLUONG"]);
                string customerPartNo = row["MAHANG"]?.ToString()?.Trim() ?? string.Empty;
                string lot = row["LOT"]?.ToString() ?? string.Empty;
                string factoryPartNo = _partResolver.ResolveFactoryPartForLot(_siteCode, lot);

                if (string.IsNullOrWhiteSpace(factoryPartNo))
                {
                    bool fifoRequiredForCandidate = _partResolver.ResolveCandidates(_siteCode, _customerNo, customerPartNo)
                        .Where(x => x != null && x.IsUsable && !string.IsNullOrWhiteSpace(x.StockPartNo))
                        .Any(x => _configRepository.GetEnforceFifo(x.StockPartNo));
                    if (fifoRequiredForCandidate)
                        throw new InvalidOperationException("Không thể khởi tạo FIFO: LOT đã phân bổ không resolve được duy nhất mã nhà máy từ StockTP. LOT: " + lot);
                    continue;
                }

                IList<StockPartCandidate> allowedCandidates = _partResolver.ResolveCandidates(_siteCode, _customerNo, customerPartNo);
                bool isAllowedFactoryPart = allowedCandidates.Any(x => x != null && x.IsUsable &&
                    string.Equals(x.StockPartNo, factoryPartNo, StringComparison.OrdinalIgnoreCase));
                if (!isAllowedFactoryPart)
                    throw new InvalidOperationException("LOT đã phân bổ có mã nhà máy không thuộc mapping IFS/MES của mã khách [" + customerPartNo + "]. LOT: " + lot);

                if (_configRepository.GetEnforceFifo(factoryPartNo))
                    state.ConsumeExisting(-Math.Abs(stt), factoryPartNo, lot, qty);
            }

            // Trừ lượng LOT của các tem đã đọc (chưa DG) trước đó.
            foreach (DataRow row in scannedRows.Rows)
            {
                int stt = row["STT"] == DBNull.Value ? 0 : Convert.ToInt32(row["STT"]);
                int qty = row["SLTEMFCC"] == DBNull.Value ? 0 : Convert.ToInt32(row["SLTEMFCC"]);
                state.ConsumeExisting(stt, row["MAHANGFCC"]?.ToString(), row["LOTFCC"]?.ToString(), qty);
            }
        }

        public IReadOnlyList<FifoRamEntry> GetRamSnapshot(FifoSessionState state)
        {
            if (state == null) throw new ArgumentNullException(nameof(state));
            return state.GetRamSnapshot();
        }

        private void InitializeParts(FifoSessionState state, IEnumerable<FifoOrderLine> orderLines)
        {
            if (string.IsNullOrWhiteSpace(_customerNo))
                throw new InvalidOperationException("Chưa cấu hình CustomerNo; không thể khởi tạo FIFO theo mapping khách hàng.");
            var needByFactoryPart = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

            foreach (var item in (orderLines ?? Enumerable.Empty<FifoOrderLine>())
                .Where(x => x != null && !string.IsNullOrWhiteSpace(x.ItemCode) && x.NeedQty > 0))
            {
                if (string.IsNullOrWhiteSpace(_siteCode) || string.IsNullOrWhiteSpace(_customerNo))
                    throw new InvalidOperationException("FIFO MES cần SiteCode và CustomerNo để resolve CustomerPartNo sang Inventory Part.");

                IList<StockPartCandidate> candidates = _partResolver.ResolveCandidates(_siteCode, _customerNo, item.ItemCode);
                foreach (string factoryPartNo in candidates
                    .Where(x => x != null && x.IsUsable && !string.IsNullOrWhiteSpace(x.StockPartNo))
                    .Select(x => x.StockPartNo.Trim())
                    .Distinct(StringComparer.OrdinalIgnoreCase))
                {
                    needByFactoryPart[factoryPartNo] =
                        (needByFactoryPart.TryGetValue(factoryPartNo, out int current) ? current : 0) + item.NeedQty;
                }
            }

            foreach (var need in needByFactoryPart)
            {
                string factoryPartNo = need.Key;
                if (!_configRepository.GetEnforceFifo(factoryPartNo))
                    continue;

                DataTable stockTable = _lotRepository.GetDanhSachLotTuKhoByFactoryPart(factoryPartNo);
                var stock = new List<FifoStockLine>();

                foreach (DataRow row in stockTable.Rows)
                {
                    int available = row.Table.Columns.Contains("SLCONLAI") && row["SLCONLAI"] != DBNull.Value
                        ? Convert.ToInt32(row["SLCONLAI"])
                        : 0;
                    if (available <= 0) continue;

                    int rank = row.Table.Columns.Contains("FIFO_RANK") && row["FIFO_RANK"] != DBNull.Value
                        ? Convert.ToInt32(row["FIFO_RANK"])
                        : int.MaxValue;

                    stock.Add(new FifoStockLine
                    {
                        LotKey = FifoSessionState.NormalizeLot(row["LOT"]?.ToString()),
                        DisplayLot = row["LOT"]?.ToString()?.Trim() ?? string.Empty,
                        AvailableQty = available,
                        FifoRank = rank
                    });
                }

                // Each allowed variant gets the order's full candidate quantity as its independent FIFO ceiling.
                // Customer-part total quantity is enforced by the order/tem validation, not by mixing factory lots.
                state.Initialize(factoryPartNo, need.Value, stock);
            }
        }

        private static string GetString(DataRow row, params string[] columns)
        {
            foreach (string column in columns)
            {
                if (!row.Table.Columns.Contains(column) || row[column] == DBNull.Value) continue;
                string value = row[column]?.ToString()?.Trim() ?? string.Empty;
                if (!string.IsNullOrEmpty(value)) return value;
            }
            return string.Empty;
        }

        private static int GetInt(DataRow row, params string[] columns)
        {
            foreach (string column in columns)
            {
                if (!row.Table.Columns.Contains(column) || row[column] == DBNull.Value) continue;
                int value;
                if (int.TryParse(row[column].ToString(), out value)) return value;
            }
            return 0;
        }

        private sealed class FifoOrderLine
        {
            public string ItemCode { get; set; }
            public int NeedQty { get; set; }
        }
    }
}