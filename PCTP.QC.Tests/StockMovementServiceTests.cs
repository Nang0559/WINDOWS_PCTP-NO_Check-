using System;
using PCTP.Modules.KhoCore.Application.Contracts.Stock;
using PCTP.Modules.KhoCore.Application.Services;
using PCTP.Shared.Common;
using Xunit;

namespace PCTP.QC.Tests;

[Collection("UserSession")]
public sealed class StockMovementServiceTests : System.IDisposable
{
    public StockMovementServiceTests() => PCTP.QC.Tests.TestUserSession.SignIn("TEST");
    public void Dispose() => PCTP.Security.UserSession.SignOut();

    [Fact]
    public void Receive_RejectsNullAndInvalidQuantity()
    {
        var slots = new FakeSlots();
        var service = Create(slots);

        Assert.False(service.Receive(null).Success);
        Assert.False(service.Receive(new StockMovementRequest { TargetSlotId = 1, ItemCode = "A", Quantity = 0 }).Success);
        Assert.Empty(slots.AddedLots);
    }

    [Fact]
    public void NormalReceive_WritesOneSlotLotAndReceivingRecord_WithoutDoubleAdjustingBalance()
    {
        var slots = new FakeSlots();
        var balance = new FakeBalance();
        var receiving = new FakeReceiving();
        var service = new StockMovementService(balance, slots, receiving);

        var result = service.Receive(new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.Receive,
            TargetSlotId = 7, LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 12
        });

        Assert.True(result.Success);
        Assert.Single(slots.AddedLots);
        Assert.Equal(12, receiving.Inserted.ReceivedQuantity);
        Assert.Equal(1, balance.AdjustCalls);
        Assert.Equal((byte)0, slots.AddedLots[0].PhieuStatus);
    }

    [Fact]
    public void ReceiveFromWip_PostsMoveFromWipSlotToFgSlot_SoWipIsDeducted()
    {
        var slots = new FakeSlots();
        var balance = new FakeBalance { WipSlot = 3 };
        var receiving = new FakeReceiving();
        var service = new StockMovementService(balance, slots, receiving);

        var result = service.Receive(new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.ReceiveFromWip,
            TargetSlotId = 7, LotNo = "LOT-00000002", ItemCode = "PART-01", Quantity = 12,
            ReferenceType = "NHAP_TP", ReferenceId = "A010:1"
        });

        Assert.True(result.Success);
        var entry = Assert.Single(balance.Posted);
        Assert.Equal("MOVE", entry.MovementType);
        Assert.Equal(3, entry.FromSlotId);
        Assert.Equal("WIP", entry.FromStockState);
        Assert.Equal(7, entry.ToSlotId);
        Assert.Equal("AVAILABLE", entry.ToStockState);
        Assert.Equal("NHAP_TP", entry.ReferenceType);
        Assert.Single(slots.AddedLots);
        Assert.Equal(12, receiving.Inserted.ReceivedQuantity);
    }

    [Fact]
    public void ReceiveFromWip_WithoutWipStock_FailsAndWritesNothing()
    {
        var slots = new FakeSlots();
        var balance = new FakeBalance { WipSlot = null };
        var receiving = new FakeReceiving();
        var service = new StockMovementService(balance, slots, receiving);

        var result = service.Receive(new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.ReceiveFromWip,
            TargetSlotId = 7, LotNo = "LOT-00000003", ItemCode = "PART-01", Quantity = 5,
            ReferenceType = "NHAP_TP", ReferenceId = "A011:1"
        });

        Assert.False(result.Success);
        Assert.Contains("30-WIP", result.Message);
        Assert.Empty(balance.Posted);
        Assert.Empty(slots.AddedLots);
        Assert.Null(receiving.Inserted);
    }

    [Fact]
    public void Receive_RejectsRepeatedReferenceBeforeSecondMutation()
    {
        var slots = new FakeSlots();
        var service = Create(slots);
        var request = new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.Receive,
            TargetSlotId = 7, LotNo = "LOT-REF-01", ItemCode = "PART-01", Quantity = 4,
            ReferenceType = "RECEIVING", ReferenceId = "RCV-100"
        };

        Assert.True(service.Receive(request).Success);
        var replay = service.Receive(request);

        Assert.False(replay.Success);
        Assert.True(replay.Duplicate);
        Assert.Single(slots.AddedLots);
    }

    [Fact]
    public async System.Threading.Tasks.Task Receive_ConcurrentSameReferenceOnlyMutatesOnce()
    {
        var slots = new FakeSlots();
        var service = Create(slots);
        StockMovementRequest NewRequest() => new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.Receive,
            TargetSlotId = 7, LotNo = "LOT-REF-02", ItemCode = "PART-01", Quantity = 4,
            ReferenceType = "RECEIVING", ReferenceId = "RCV-CONCURRENT-100"
        };

        var results = await System.Threading.Tasks.Task.WhenAll(
            System.Threading.Tasks.Task.Run(() => service.Receive(NewRequest())),
            System.Threading.Tasks.Task.Run(() => service.Receive(NewRequest())));

        Assert.Single(results, x => x.Success);
        Assert.Single(results, x => x.Duplicate);
        Assert.Single(slots.AddedLots);
    }

    [Fact]
    public void Export_RejectsRepeatedReferenceWithoutSecondDeduction()
    {
        var slots = new FakeSlots { Status = 0, LotQuantity = 10, LotNo = "26080700748100851600", ItemCode = "PART-01" };
        var balance = new FakeBalance();
        var service = Create(slots, balance);
        var request = new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.Export,
            SlotLotId = 11, LotNo = "26080700748100851600", ItemCode = "PART-01", Quantity = 2,
            ReferenceType = "DELIVERY", ReferenceId = "DELIVERY-100"
        };

        Assert.True(service.Export(request).Success);
        var replay = service.Export(request);

        Assert.True(replay.Duplicate);
        Assert.Equal(1, balance.TryDecreaseCalls);
        Assert.Equal(1, slots.DecreaseCalls);
    }

    [Fact]
    public void Receive_AllowsSecondTemOfSamePhieuWhenTemCodeIsGroupKey()
    {
        var slots = new FakeSlots();
        var service = Create(slots);
        StockMovementRequest Tem(string soPhieuTong, string qr) => new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.Receive, TargetSlotId = 7,
            LotNo = "26103000272300771700", ItemCode = "2210A-K2C-V000", Quantity = 2000,
            ReferenceType = "NHAP_TP", ReferenceId = "A010000000059140:" + soPhieuTong,
            TemCode = "A010000000059140", TemCodeIsGroupKey = true, QrData = qr
        };

        var tem1 = service.Receive(Tem("1", "2610300027230077170007512000:2210A-K2C-V000:30/10/2026:2000:1:A010000000059140"));
        var tem2 = service.Receive(Tem("2", "2610300027230077170007512000:2210A-K2C-V000:30/10/2026:2000:2:A010000000059140"));
        var tem2Again = service.Receive(Tem("2", "2610300027230077170007512000:2210A-K2C-V000:30/10/2026:2000:2:A010000000059140"));

        Assert.True(tem1.Success);
        Assert.True(tem2.Success);
        Assert.True(tem2Again.Duplicate);   // cùng số phiếu tổng + cùng phiếu = trùng
        Assert.Equal(2, slots.AddedLots.Count);
    }

    [Fact]
    public void Receive_StillRejectsSharedTemCodeWhenNotMarkedAsGroupKey()
    {
        var slots = new FakeSlots();
        var service = Create(slots);
        StockMovementRequest Req(string reference, string qr) => new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.Receive, TargetSlotId = 7,
            LotNo = "LOT-TEM-01", ItemCode = "PART-01", Quantity = 4,
            ReferenceType = "RECEIVING", ReferenceId = reference, TemCode = "TEM-SHARED", QrData = qr
        };

        Assert.True(service.Receive(Req("R1", "QR-1")).Success);
        Assert.True(service.Receive(Req("R2", "QR-2")).Duplicate);   // hành vi mặc định giữ nguyên
    }

    [Fact]
    public void Receive_RejectsRepeatedQrEvenWhenReferenceDiffers()
    {
        var slots = new FakeSlots();
        var service = Create(slots);
        var first = service.Receive(new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.Receive, TargetSlotId = 7,
            LotNo = "LOT-QR-01", ItemCode = "PART-01", Quantity = 4,
            ReferenceType = "RECEIVING", ReferenceId = "RCV-QR-1", QrData = "QR-UNIQUE-001"
        });
        var replay = service.Receive(new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.Receive, TargetSlotId = 7,
            LotNo = "LOT-QR-02", ItemCode = "PART-01", Quantity = 4,
            ReferenceType = "RECEIVING", ReferenceId = "RCV-QR-2", QrData = "QR-UNIQUE-001"
        });

        Assert.True(first.Success);
        Assert.True(replay.Duplicate);
        Assert.Single(slots.AddedLots);
    }

    [Fact]
    public void ReworkNgReceive_CreatesQuarantineLotWithoutIncreasingAvailableBalance()
    {
        var slots = new FakeSlots();
        var balance = new FakeBalance();
        var service = Create(slots, balance);

        var result = service.Receive(new StockMovementRequest
        {
            MovementType = StockMovementRequest.Types.ReworkNgReceive,
            TargetSlotId = 3, LotNo = "LOT-NG-00000001", ItemCode = "PART-01", Quantity = 4
        });

        Assert.True(result.Success);
        Assert.Single(slots.AddedLots);
        Assert.Equal((byte)3, slots.AddedLots[0].PhieuStatus);
        Assert.Equal(1, balance.AdjustCalls);
        Assert.Equal("QUARANTINE", Assert.Single(balance.Posted).ToStockState);
    }

    [Fact]
    public void Export_RejectsQuarantinedLotWithoutChangingAnyQuantity()
    {
        var slots = new FakeSlots { Status = 3, LotQuantity = 10, LotNo = "LOT-00000001", ItemCode = "PART-01" };
        var balance = new FakeBalance();
        var service = Create(slots, balance);

        var result = service.Export(new StockMovementRequest
        {
            SlotLotId = 11, LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 2
        });

        Assert.False(result.Success);
        Assert.Equal(0, balance.TryDecreaseCalls);
        Assert.Equal(0, slots.DecreaseCalls);
    }

    [Fact]
    public void Export_InsufficientSlotQuantity_DoesNotDecreaseAvailableBalance()
    {
        var slots = new FakeSlots { Status = 0, LotQuantity = 2, LotNo = "LOT-00000001", ItemCode = "PART-01" };
        var balance = new FakeBalance();
        var service = Create(slots, balance);

        var result = service.Export(new StockMovementRequest
        {
            SlotLotId = 11, LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 3
        });

        Assert.False(result.Success);
        Assert.Equal(0, balance.TryDecreaseCalls);
        Assert.Equal(0, slots.DecreaseCalls);
    }

    [Fact]
    public void Export_WhenBothBalancesAreAvailable_DecreasesStockTpAndSlotLotOnce()
    {
        var lotNo = "26080700748100851600";
        var slots = new FakeSlots { Status = 0, LotQuantity = 10, LotNo = lotNo, ItemCode = "PART-01" };
        var balance = new FakeBalance();
        var service = Create(slots, balance);

        var result = service.Export(new StockMovementRequest
        {
            SlotLotId = 11, LotNo = lotNo, ItemCode = "PART-01", Quantity = 2
        });

        Assert.True(result.Success);
        Assert.Equal(1, balance.TryDecreaseCalls);
        Assert.Equal(1, slots.DecreaseCalls);
    }

    [Fact]
    public void Export_WhenBalanceReservationFails_DoesNotDecreaseSlotLot()
    {
        // Use a production-shaped 20-character LOT key so the identity guard
        // passes and the test reaches the STOCKTP reservation failure branch.
        var slots = new FakeSlots { Status = 0, LotQuantity = 10, LotNo = "26080700748100851600", ItemCode = "PART-01" };
        var balance = new FakeBalance { AllowDecrease = false };
        var service = Create(slots, balance);

        var result = service.Export(new StockMovementRequest
        {
            SlotLotId = 11, LotNo = "26080700748100851600", ItemCode = "PART-01", Quantity = 2
        });

        Assert.False(result.Success);
        Assert.Equal(0, balance.TryDecreaseCalls);
        Assert.Equal(0, slots.DecreaseCalls);
    }

    [Fact]
    public void Export_RejectsMismatchedLotIdentity()
    {
        var slots = new FakeSlots { Status = 0, LotQuantity = 10, LotNo = "26080700748100851600", ItemCode = "PART-01" };
        var balance = new FakeBalance();
        var service = Create(slots, balance);

        var result = service.Export(new StockMovementRequest
        {
            SlotLotId = 11, LotNo = "26080700748100851699", ItemCode = "PART-01", Quantity = 1
        });

        Assert.False(result.Success);
        Assert.Equal(0, balance.TryDecreaseCalls);
        Assert.Equal(0, slots.DecreaseCalls);
    }

    [Fact]
    public void Move_PartialQuantityDoesNotDuplicateQrOrTemCode()
    {
        var slots = new FakeSlots
        {
            Status = 0, LotQuantity = 10,
            Details = new StockSlotLot { LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 10, TemCode = "TEM-01", RawQr = "QR-01", NgaySX = "2026-12-01", SoPhieuTong = "PO-01", MaPhieu = "PH-01", ParentSoPhieu = "PARENT-01" }
        };
        var uow = new FakeUnitOfWork();
        var service = CreateMove(slots, uow);

        var result = service.Move(new StockMovementRequest { SlotLotId = 11, TargetSlotId = 12, Quantity = 4 });

        Assert.True(result.Success);
        Assert.Equal(4, slots.AddedLots[0].Quantity);
        Assert.Null(slots.AddedLots[0].TemCode);
        Assert.Null(slots.AddedLots[0].RawQr);
        Assert.Equal("2026-12-01", slots.AddedLots[0].NgaySX);
        Assert.Equal("PO-01", slots.AddedLots[0].SoPhieuTong);
        Assert.Equal("PH-01", slots.AddedLots[0].MaPhieu);
        Assert.Equal("PARENT-01", slots.AddedLots[0].ParentSoPhieu);
        Assert.Equal(1, slots.DecreaseCalls);
        Assert.Equal(0, uow.RollbackCalls);
        uow.Commit();
    }

    [Fact]
    public void Move_FullLotPreservesQrAndTemMetadata()
    {
        var slots = new FakeSlots
        {
            Status = 0, LotQuantity = 10,
            Details = new StockSlotLot
            {
                LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 10, TemCode = "TEM-01", RawQr = "QR-01",
                NgaySX = "2026-12-01", SoPhieuTong = "PO-01", MaPhieu = "PH-01", ParentSoPhieu = "PARENT-01"
            }
        };
        var uow = new FakeUnitOfWork();
        var service = CreateMove(slots, uow);

        var result = service.Move(new StockMovementRequest { SlotLotId = 11, TargetSlotId = 12, Quantity = 10 });

        Assert.True(result.Success);
        Assert.Equal("TEM-01", slots.AddedLots[0].TemCode);
        Assert.Equal("QR-01", slots.AddedLots[0].RawQr);
        Assert.Equal("2026-12-01", slots.AddedLots[0].NgaySX);
        Assert.Equal("PO-01", slots.AddedLots[0].SoPhieuTong);
        Assert.Equal("PH-01", slots.AddedLots[0].MaPhieu);
        Assert.Equal("PARENT-01", slots.AddedLots[0].ParentSoPhieu);
        Assert.Equal(0, uow.RollbackCalls);
        uow.Commit();
    }

    [Fact]
    public void Move_RejectsDirectMoveBetweenAreasBeforeMutation()
    {
        var slots = new FakeSlots
        {
            Status = 0, LotQuantity = 10,
            Details = new StockSlotLot { LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 10 }
        };
        slots.Areas[1] = "PART";   // FakeSlots.GetSlotId luôn trả về Slot nguồn = 1
        slots.Areas[12] = "WIP";
        var uow = new FakeUnitOfWork();
        var service = CreateMove(slots, uow);

        var result = service.Move(new StockMovementRequest { SlotLotId = 11, TargetSlotId = 12, Quantity = 4 });

        Assert.False(result.Success);
        Assert.Equal(1, uow.RollbackCalls);
        Assert.Equal(0, slots.DecreaseCalls);
        Assert.Empty(slots.AddedLots);
    }

    [Theory]
    [InlineData(1)]    // Slot nguồn (FakeSlots.GetSlotId luôn trả về 1) thuộc Kho chưa gán Area
    [InlineData(12)]   // Slot đích thuộc Kho chưa gán Area
    public void Move_BlocksWhenEitherWarehouseHasNoAreaAssigned(int unassignedSlot)
    {
        var slots = new FakeSlots
        {
            Status = 0, LotQuantity = 10,
            Details = new StockSlotLot { LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 10 }
        };
        slots.UnassignedSlots.Add(unassignedSlot);
        var uow = new FakeUnitOfWork();
        var service = CreateMove(slots, uow);

        Assert.Throws<UnauthorizedAccessException>(() =>
            service.Move(new StockMovementRequest { SlotLotId = 11, TargetSlotId = 12, Quantity = 4 }));
        Assert.Equal(1, uow.RollbackCalls);
        Assert.Equal(0, slots.DecreaseCalls);
        Assert.Empty(slots.AddedLots);
    }

    [Fact]
    public void Move_AllowsMoveWithinSameArea()
    {
        var slots = new FakeSlots
        {
            Status = 0, LotQuantity = 10,
            Details = new StockSlotLot { LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 10 }
        };
        slots.Areas[1] = "PART";
        slots.Areas[12] = "PART";
        var uow = new FakeUnitOfWork();
        var service = CreateMove(slots, uow);

        var result = service.Move(new StockMovementRequest { SlotLotId = 11, TargetSlotId = 12, Quantity = 4 });

        Assert.True(result.Success);
        Assert.Equal(1, slots.DecreaseCalls);
        uow.Commit();
    }

    [Fact]
    public void Move_RollsBackUnitOfWorkWhenDestinationSlotLotInsertFails()
    {
        var slots = new FakeSlots
        {
            Status = 0, LotQuantity = 10, ThrowOnAddLot = true,
            Details = new StockSlotLot { LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 10 }
        };
        slots.Areas[1] = "PART";
        slots.Areas[12] = "PART";
        var balance = new FakeBalance();
        var uow = new FakeUnitOfWork();
        var service = CreateMove(slots, uow, balance);

        var result = service.Move(new StockMovementRequest { SlotLotId = 11, TargetSlotId = 12, Quantity = 10 });

        Assert.False(result.Success);
        Assert.Equal(1, uow.RollbackCalls);
        Assert.Equal(1, balance.Posted.Count);
        Assert.Equal(1, slots.DecreaseCalls);
        Assert.Empty(slots.AddedLots);
    }

    [Fact]
    public void Move_RejectsQuarantinedLotBeforeMutation()
    {
        var slots = new FakeSlots { Status = 3, LotQuantity = 10 };
        var uow = new FakeUnitOfWork();
        var service = CreateMove(slots, uow);

        var result = service.Move(new StockMovementRequest { SlotLotId = 11, TargetSlotId = 12, Quantity = 2 });

        Assert.False(result.Success);
        Assert.Equal(1, uow.RollbackCalls);
        Assert.Equal(0, slots.DecreaseCalls);
        Assert.Empty(slots.AddedLots);
    }

    [Fact]
    public void RestorePicked_RestoresSlotLotWithoutIncreasingAvailableBalance()
    {
        var slots = new FakeSlots();
        var balance = new FakeBalance();
        var service = Create(slots, balance);

        var result = service.RestorePicked(9, new StockSlotLot
        {
            LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 3, TemCode = "TEM-01", RawQr = "QR-01"
        });

        Assert.True(result.Success);
        Assert.Single(slots.AddedLots);
        Assert.Equal(0, balance.AdjustCalls);
    }

    [Fact]
    public void Correct_RequiresUnitOfWorkBeforeTouchingStock()
    {
        var slots = new FakeSlots();
        var balance = new FakeBalance();
        var service = new StockMovementService(balance, slots);

        var result = service.Correct(new StockMovementRequest
        {
            SlotId = 1, LotNo = "LOT-00000001", ItemCode = "PART-01", Quantity = 2
        });

        Assert.False(result.Success);
        Assert.Empty(slots.AddedLots);
        Assert.Equal(0, balance.AdjustCalls);
    }

    private static StockMovementService Create(FakeSlots slots, FakeBalance balance = null)
        => new StockMovementService(balance ?? new FakeBalance(), slots);

    private static StockMovementService CreateMove(FakeSlots slots, FakeUnitOfWork uow, FakeBalance balance = null)
    {
        uow.Begin();
        return new StockMovementService(balance ?? new FakeBalance(), slots, null, uow);
    }

    private sealed class FakeUnitOfWork : IUnitOfWork
    {
        public bool IsInTransaction { get; private set; }
        public int RollbackCalls { get; private set; }
        public int CommitCalls { get; private set; }
        public void Begin() { IsInTransaction = true; }
        public void Commit() { CommitCalls++; IsInTransaction = false; }
        public void Rollback() { RollbackCalls++; IsInTransaction = false; }
        public void Dispose() { }
    }

    private sealed class FakeBalance : IStockBalanceRepository, IStockWipBalanceRepository
    {
        public string SiteCode => "TEST";
        /// <summary>Slot WIP giả lập đang giữ LOT; null = không có tồn WIP.</summary>
        public int? WipSlot { get; set; }
        public int? FindWipSlot(StockLotKey lot, decimal quantity) => WipSlot;
        public bool AllowDecrease { get; set; } = true;
        public int ResolveCalls { get; private set; }
        // Ledger-era equivalents of the old counters: positive postings vs. ISSUE/SCRAP postings.
        public int AdjustCalls => System.Linq.Enumerable.Count(Posted,
            e => e.MovementType == "PROD_RECEIPT" || e.MovementType == "RETURN" || e.MovementType == "ADJUST_IN" || e.MovementType == "ADJUST_OUT");
        public int TryDecreaseCalls => System.Linq.Enumerable.Count(Posted,
            e => e.MovementType == "ISSUE" || e.MovementType == "SCRAP");
        public System.Collections.Generic.List<StockLedgerEntry> Posted { get; } = new System.Collections.Generic.List<StockLedgerEntry>();
        public StockLotKey ResolveLot(string itemCode, string lotNo, bool createIfMissing)
        {
            ResolveCalls++;
            return new StockLotKey(SiteCode, itemCode, lotNo, 1);
        }
        public decimal GetAvailableQuantity(StockLotKey lot) => decimal.MaxValue;
        public decimal GetAvailableQuantity(StockLotKey lot, int slotId) => decimal.MaxValue;
        public decimal GetWipAvailableQuantity(StockLotKey lot, int slotId) => decimal.MaxValue;
        public long Post(StockLedgerEntry entry)
        {
            if (!AllowDecrease && (entry.MovementType == "ISSUE" || entry.MovementType == "SCRAP"))
                throw new InvalidOperationException("Injected insufficient MES balance");
            Posted.Add(entry);
            return Posted.Count;
        }
    }

    private sealed class FakeSlots : IStockSlotRepository, IStockSlotAreaResolver
    {
        public System.Collections.Generic.Dictionary<int, string> Areas { get; } = new();
        public System.Collections.Generic.HashSet<int> UnassignedSlots { get; } = new();
        // Mặc định mọi Slot thuộc PART (Kho đã gán Area); Slot trong UnassignedSlots mô phỏng Kho AreaCode NULL.
        public string GetAreaCodeBySlotId(int slotId) =>
            UnassignedSlots.Contains(slotId) ? null : (Areas.TryGetValue(slotId, out var a) ? a : "PART");
        public byte Status { get; set; }
        public int LotQuantity { get; set; }
        public string LotNo { get; set; }
        public string ItemCode { get; set; }
        public StockSlotLot Details { get; set; }
        public int DecreaseCalls { get; private set; }
        public System.Collections.Generic.List<StockSlotLot> AddedLots { get; } = new();
        private readonly System.Collections.Concurrent.ConcurrentDictionary<string, byte> _claims =
            new System.Collections.Concurrent.ConcurrentDictionary<string, byte>(StringComparer.OrdinalIgnoreCase);

        public int GetLotQuantity(int slotLotId) => LotQuantity;
        public byte GetPhieuStatus(int slotLotId) => Status;
        public StockSlotLot GetLotDetails(int slotLotId) => Details ?? new StockSlotLot { LotNo = LotNo, ItemCode = ItemCode, Quantity = LotQuantity };
        public string GetLotNo(int slotLotId) => LotNo;
        public string GetItemCode(int slotLotId) => ItemCode;
        public int? GetSlotId(int slotLotId) => 1;
        public string GetWarehouseNameBySlotId(int slotId) => "TEST-WAREHOUSE";
        public void LockSlotForUpdate(int slotId) { }
        public void DecreaseLotQuantity(int slotLotId, int quantity) => DecreaseCalls++;
        public void AddQuantity(int slotId, int quantity, string itemCode) { }
        public bool ThrowOnAddLot { get; set; }
        public void AddLot(int slotId, StockSlotLot lot)
        {
            if (ThrowOnAddLot) throw new InvalidOperationException("Injected AddLot failure");
            AddedLots.Add(lot);
        }
        public bool TryRegisterMovement(string referenceType, string referenceId, string qrData, string temCode, bool checkExistingQr)
        {
            if (!string.IsNullOrWhiteSpace(referenceType) || !string.IsNullOrWhiteSpace(referenceId))
            {
                if (string.IsNullOrWhiteSpace(referenceType) || string.IsNullOrWhiteSpace(referenceId)) return false;
                if (!_claims.TryAdd("REF:" + referenceType.Trim() + ":" + referenceId.Trim(), 0)) return false;
            }
            if (!string.IsNullOrWhiteSpace(qrData) && !_claims.TryAdd("QR:" + qrData.Trim(), 0)) return false;
            if (!string.IsNullOrWhiteSpace(temCode) && !_claims.TryAdd("TEM:" + temCode.Trim(), 0)) return false;
            return true;
        }
        public StockSlotTakeResult TakeLot(int slotId, string lotNo, string itemCode, int quantity)
            => new StockSlotTakeResult { Quantity = quantity };
    }

    private sealed class FakeReceiving : IStockReceivingRepository
    {
        public StockReceivingRecord Inserted { get; private set; }
        public bool Exists(string lotNo) => false;
        public int GetReceivedQuantity(string lotNo) => 0;
        public void Insert(StockReceivingRecord record) => Inserted = record;
        public void Update(string lotNo, int receivedQuantityDelta, int status) { }
    }
}
