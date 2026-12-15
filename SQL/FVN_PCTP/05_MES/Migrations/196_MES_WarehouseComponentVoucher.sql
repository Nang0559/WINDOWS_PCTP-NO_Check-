/*
 Migration 196: chung tu KHO LINH KIEN tu khai bao (khong phu thuoc phieu yeu cau cua san xuat).

 Boi canh: man "Chung tu yeu cau linh kien" truoc day chi liet ke nhu cau BOM sinh tu dong Firm va goi lai dung thu tuc
 cap PART -> WIP voi man "Yeu cau / Xuat linh kien PART -> WIP" (trung lap). Che do NO_TRACK (188) chan phieu yeu cau cua
 san xuat va noi "kho chu dong cap", nhung kho khong co chung tu nao de khai bao viec cap do; cap bo sung ngoai BOM va
 tra linh kien thua ve PART cung khong co duong ghi ton hop le.

 Ba loai chung tu (VoucherType):
  NO_TRACK_ISSUE  Cap cac ma NO_TRACK cua mot dong ke hoach Firm (dong nhu cau co Disposition=NO_TRACK_LEAF, 189).
                  Ghi ton bang CHINH thu tuc cu usp_FVN_ComponentIssue_PostHandlingUnit => IssuedQty cua nhu cau,
                  FIFO, vet thung (ISSUE_TO_WIP) khong doi.
  EXTRA_ISSUE     Cap bo sung ngoai BOM, PART -> WIP, khong gan nhu cau. Ghi ton MOVE AVAILABLE -> WIP.
  RETURN_TO_PART  Tra linh kien THUA tu WIP ve PART, khong gan lenh. Ghi ton MOVE WIP -> AVAILABLE.
                  (Tra hang NG van di qua man NG, migration 192, vi can quarantine/disposition.)

 Quy tac nghiep vu (da thong nhat voi nguoi dung):
  - Ghi ton NGAY khi thao tac quet thung tren phan mem (khong co buoc duyet truoc khi ghi). Chung tu in ra la ban de ky nhan.
  - KHONG cho in neu chua co thao tac nao duoc ghi nhan. Moi dong co so luong ke hoach va so luong da ghi: du / chua du;
    dong chua du bat buoc co ghi chu giao bu truoc khi in.
  - Moi lan quet 1 thung = 1 dong ghi (posting) bat bien, trace theo thung (FVN_HandlingUnitMaterialEvent).

 Doi tuong moi : MES.FVN_WhComponentVoucher / Line / Posting, MES.vw_FVN_ComponentStockReconciliation,
                 usp_FVN_WhVoucher_{Create,AddLine,ListNoTrackRequirements,ResolveReturnCarton,PostCarton,SetLineNote,
                 GetPrint,List,GetLines,GetPostings,Reconcile}.
 Sua doi hien co: MES.FVN_HandlingUnitMaterialEvent (them DIRECT_ISSUE, DIRECT_RETURN + cot WhVoucherPostingId),
                 MES.vw_FVN_HandlingUnitWipBalance (tinh 2 event moi, ISNULL de carton chua co event khong tra NULL),
                 usp_FVN_ComponentIssue_PostHandlingUnit va usp_FVN_ProductionMaterial_ConsumeHandlingUnit
                 (ALTER tu OBJECT_DEFINITION, kiem tra diem neo, that bai thi THROW va rollback).
 Phan quyen: dung lai MES.COMPONENT_DEMAND (VIEW) de mo man hinh va MES.COMPONENT_ISSUE (CONFIRM) de ghi nhan.
 KHONG dual-write SlotLot/StockTP. SQL Server 2016 compatible. Ap dung sau 195 trong FVN_PCTP.
 CHUA CHAY tren SQL Server: thu tren ban sao truoc. Chay bang sqlcmd -b hoac SSMS bat "abort on error".
 Rollback: Rollback/196_ROLLBACK.sql.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() <> N'FVN_PCTP' THROW 61000, 'Migration 196 may run only in FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '195')
    THROW 61001, 'Migration 195 must be applied before 196.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '192')
    THROW 61002, 'Migration 192 (HandlingUnit NG/replacement events) must be applied before 196.', 1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit', N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit', N'P') IS NULL
   OR OBJECT_ID(N'MES.FVN_ComponentDemandExpansion', N'U') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance', N'V') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_InventoryLotBalance', N'V') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_LocationArea', N'V') IS NULL
   OR OBJECT_ID(N'dbo.usp_FVN_PCTP_PostStockMovement', N'P') IS NULL
    THROW 61003, 'Required objects from migrations 025/186/189/192 are missing.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '196')
    THROW 61004, 'Migration 196 was already applied.', 1;
GO

/* ===================== 1. Bang chung tu ===================== */
IF OBJECT_ID(N'MES.FVN_WhComponentVoucher', N'U') IS NULL
CREATE TABLE MES.FVN_WhComponentVoucher
(
    VoucherId            bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_WhCompVoucher PRIMARY KEY,
    SiteCode             nvarchar(30)  NOT NULL,
    VoucherNo            nvarchar(80)  NOT NULL,
    VoucherType          varchar(16)   NOT NULL,
    ProductionPlanLineId bigint        NULL,
    ComponentDemandId    bigint        NULL,
    Reason               nvarchar(300) NOT NULL,
    ReceiverName         nvarchar(100) NULL,
    Note                 nvarchar(400) NULL,
    Status               varchar(12)   NOT NULL CONSTRAINT DF_FVN_WhCompVoucher_Status DEFAULT('DRAFT'),
    CreatedBy            nvarchar(100) NOT NULL,
    CreatedAtUtc         datetime2(3)  NOT NULL CONSTRAINT DF_FVN_WhCompVoucher_Created DEFAULT(SYSUTCDATETIME()),
    LastPostedAtUtc      datetime2(3)  NULL,
    PrintCount           int           NOT NULL CONSTRAINT DF_FVN_WhCompVoucher_Prints DEFAULT(0),
    LastPrintedAtUtc     datetime2(3)  NULL,
    LastPrintedBy        nvarchar(100) NULL,
    CONSTRAINT UQ_FVN_WhCompVoucher_No UNIQUE (SiteCode, VoucherNo),
    CONSTRAINT CK_FVN_WhCompVoucher_Type CHECK (VoucherType IN ('NO_TRACK_ISSUE','EXTRA_ISSUE','RETURN_TO_PART')),
    CONSTRAINT CK_FVN_WhCompVoucher_Status CHECK (Status IN ('DRAFT','POSTED_FULL','POSTED_SHORT')),
    CONSTRAINT CK_FVN_WhCompVoucher_Plan CHECK (
        (VoucherType = 'NO_TRACK_ISSUE' AND ProductionPlanLineId IS NOT NULL AND ComponentDemandId IS NOT NULL)
        OR (VoucherType <> 'NO_TRACK_ISSUE' AND ProductionPlanLineId IS NULL AND ComponentDemandId IS NULL)),
    CONSTRAINT FK_FVN_WhCompVoucher_PlanLine FOREIGN KEY (ProductionPlanLineId)
        REFERENCES MES.FVN_ProductionPlanLine (ProductionPlanLineId),
    CONSTRAINT FK_FVN_WhCompVoucher_Demand FOREIGN KEY (ComponentDemandId)
        REFERENCES MES.FVN_ComponentDemandHeader (ComponentDemandId)
);
GO
IF OBJECT_ID(N'MES.FVN_WhComponentVoucherLine', N'U') IS NULL
CREATE TABLE MES.FVN_WhComponentVoucherLine
(
    VoucherLineId         bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_WhCompVoucherLine PRIMARY KEY,
    VoucherId             bigint        NOT NULL,
    LineSeq               int           NOT NULL,
    PartNo                nvarchar(100) NOT NULL,
    ComponentDemandLineId bigint        NULL,
    Condition             varchar(10)   NOT NULL CONSTRAINT DF_FVN_WhCompVoucherLine_Cond DEFAULT('NORMAL'),
    PlannedQty            decimal(19,6) NOT NULL,
    PostedQty             decimal(19,6) NOT NULL CONSTRAINT DF_FVN_WhCompVoucherLine_Posted DEFAULT(0),
    ShortageNote          nvarchar(300) NULL,
    CreatedBy             nvarchar(100) NOT NULL,
    CreatedAtUtc          datetime2(3)  NOT NULL CONSTRAINT DF_FVN_WhCompVoucherLine_Created DEFAULT(SYSUTCDATETIME()),
    CONSTRAINT UQ_FVN_WhCompVoucherLine_Seq UNIQUE (VoucherId, LineSeq),
    CONSTRAINT UQ_FVN_WhCompVoucherLine_Part UNIQUE (VoucherId, PartNo),
    CONSTRAINT CK_FVN_WhCompVoucherLine_Cond CHECK (Condition IN ('NORMAL','SURPLUS')),
    CONSTRAINT CK_FVN_WhCompVoucherLine_Qty CHECK (PlannedQty > 0 AND PostedQty >= 0 AND PostedQty <= PlannedQty),
    CONSTRAINT FK_FVN_WhCompVoucherLine_Voucher FOREIGN KEY (VoucherId) REFERENCES MES.FVN_WhComponentVoucher (VoucherId),
    CONSTRAINT FK_FVN_WhCompVoucherLine_DemandLine FOREIGN KEY (ComponentDemandLineId)
        REFERENCES MES.FVN_ComponentDemandLine (ComponentDemandLineId)
);
GO
IF OBJECT_ID(N'MES.FVN_WhComponentVoucherPosting', N'U') IS NULL
CREATE TABLE MES.FVN_WhComponentVoucherPosting
(
    WhVoucherPostingId     bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_WhCompVoucherPosting PRIMARY KEY,
    VoucherId              bigint        NOT NULL,
    VoucherLineId          bigint        NOT NULL,
    HandlingUnitId         bigint        NOT NULL,
    MaterialLotId          bigint        NOT NULL,
    Quantity               decimal(19,6) NOT NULL,
    FromSlotId             int           NOT NULL,
    ToSlotId               int           NOT NULL,
    InventoryTransactionId bigint        NOT NULL,
    ComponentIssueLineId   bigint        NULL,
    IdempotencyKey         nvarchar(170) NOT NULL,
    ActorCode              nvarchar(100) NOT NULL,
    PostedAtUtc            datetime2(3)  NOT NULL CONSTRAINT DF_FVN_WhCompVoucherPosting_At DEFAULT(SYSUTCDATETIME()),
    CONSTRAINT UQ_FVN_WhCompVoucherPosting_Key UNIQUE (IdempotencyKey),
    CONSTRAINT CK_FVN_WhCompVoucherPosting_Qty CHECK (Quantity > 0),
    CONSTRAINT FK_FVN_WhCompVoucherPosting_Voucher FOREIGN KEY (VoucherId) REFERENCES MES.FVN_WhComponentVoucher (VoucherId),
    CONSTRAINT FK_FVN_WhCompVoucherPosting_Line FOREIGN KEY (VoucherLineId) REFERENCES MES.FVN_WhComponentVoucherLine (VoucherLineId),
    CONSTRAINT FK_FVN_WhCompVoucherPosting_HU FOREIGN KEY (HandlingUnitId) REFERENCES MES.FVN_HandlingUnit (HandlingUnitId),
    CONSTRAINT FK_FVN_WhCompVoucherPosting_Txn FOREIGN KEY (InventoryTransactionId) REFERENCES MES.FVN_InventoryTransaction (InventoryTransactionId),
    CONSTRAINT FK_FVN_WhCompVoucherPosting_IssueLine FOREIGN KEY (ComponentIssueLineId) REFERENCES MES.FVN_ComponentIssueLine (ComponentIssueLineId)
);
GO
IF OBJECT_ID(N'MES.tr_FVN_WhComponentVoucherPosting_AppendOnly', N'TR') IS NULL
EXEC(N'
CREATE TRIGGER MES.tr_FVN_WhComponentVoucherPosting_AppendOnly
ON MES.FVN_WhComponentVoucherPosting
AFTER UPDATE, DELETE
AS
BEGIN
    SET NOCOUNT ON;
    THROW 61010, N''Dong ghi nhan cua chung tu kho la bat bien; hay lap chung tu tra / cap bu de sua.'', 1;
END');
GO

/* ===================== 2. Vet thung: DIRECT_ISSUE / DIRECT_RETURN ===================== */
IF COL_LENGTH(N'MES.FVN_HandlingUnitMaterialEvent', N'WhVoucherPostingId') IS NULL
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD WhVoucherPostingId bigint NULL;
GO
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name = N'FK_FVN_HU_MaterialEvent_WhPosting')
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT FK_FVN_HU_MaterialEvent_WhPosting
        FOREIGN KEY (WhVoucherPostingId) REFERENCES MES.FVN_WhComponentVoucherPosting (WhVoucherPostingId);
GO
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_HU_MaterialEvent_Type' AND parent_object_id = OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent'))
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Type;
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_HU_MaterialEvent_Reference' AND parent_object_id = OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent'))
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Reference;
IF EXISTS (SELECT 1 FROM sys.check_constraints WHERE name = N'CK_FVN_HU_MaterialEvent_Slots' AND parent_object_id = OBJECT_ID(N'MES.FVN_HandlingUnitMaterialEvent'))
    ALTER TABLE MES.FVN_HandlingUnitMaterialEvent DROP CONSTRAINT CK_FVN_HU_MaterialEvent_Slots;
GO
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Type
    CHECK (EventType IN ('ISSUE_TO_WIP','CONSUME_FROM_WIP','OPENING_WIP','NG_RETURN','REPLACEMENT_ISSUE','DIRECT_ISSUE','DIRECT_RETURN'));
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Reference CHECK (
      (EventType = 'ISSUE_TO_WIP' AND InventoryTransactionId IS NOT NULL AND ComponentIssueLineId IS NOT NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType = 'CONSUME_FROM_WIP' AND InventoryTransactionId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NOT NULL AND ProductionLotId IS NOT NULL)
   OR (EventType = 'OPENING_WIP' AND InventoryTransactionId IS NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType = 'NG_RETURN' AND InventoryTransactionId IS NOT NULL AND NgReturnLineId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType = 'REPLACEMENT_ISSUE' AND InventoryTransactionId IS NOT NULL AND ComponentRequestLineId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL)
   OR (EventType IN ('DIRECT_ISSUE','DIRECT_RETURN') AND InventoryTransactionId IS NOT NULL AND WhVoucherPostingId IS NOT NULL AND ComponentIssueLineId IS NULL AND MaterialExecutionEventId IS NULL AND ProductionLotId IS NULL));
ALTER TABLE MES.FVN_HandlingUnitMaterialEvent ADD CONSTRAINT CK_FVN_HU_MaterialEvent_Slots CHECK (
      (EventType = 'ISSUE_TO_WIP' AND FromSlotId IS NOT NULL AND ToSlotId IS NOT NULL)
   OR (EventType = 'CONSUME_FROM_WIP' AND FromSlotId IS NOT NULL AND ToSlotId IS NULL)
   OR (EventType = 'OPENING_WIP' AND FromSlotId IS NULL AND ToSlotId IS NOT NULL)
   OR (EventType IN ('NG_RETURN','REPLACEMENT_ISSUE','DIRECT_ISSUE','DIRECT_RETURN') AND FromSlotId IS NOT NULL AND ToSlotId IS NOT NULL));
GO

/* So du thung: DIRECT_ISSUE cong vao IssuedToWipQty; DIRECT_RETURN tru khoi WipRemainingQty va tra lai PartNotIssuedQty.
   ISNULL tren moi phep tinh: thung chua co event nao khong duoc tra NULL (SUM tren 0 dong la NULL). */
IF OBJECT_ID(N'MES.vw_FVN_HandlingUnitWipBalance', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_HandlingUnitWipBalance;
GO
CREATE VIEW MES.vw_FVN_HandlingUnitWipBalance
AS
SELECT h.HandlingUnitId, h.SiteCode, h.ContainerCode, h.QrPayload,
       c.PartNo, c.MaterialLotId, ml.LotNo AS LotNo, c.PackedQty,
       ISNULL(x.OpeningWipQty,0) AS OpeningWipQty,
       ISNULL(x.IssuedToWipQty,0) AS IssuedToWipQty,
       ISNULL(x.ConsumedQty,0) AS ConsumedQty,
       CASE WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0) > 0
            THEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0)
            ELSE 0 END AS WipRemainingQty,
       CASE WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0) > 0
            THEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0)
            ELSE 0 END AS PartNotIssuedQty,
       CASE
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0) > 0
          AND ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0) > 0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'SPLIT_IN_USE' ELSE 'SPLIT_PART_WIP' END
         WHEN c.PackedQty-ISNULL(x.OpeningWipQty,0)-ISNULL(x.IssuedToWipQty,0)+ISNULL(x.DirectReturnedQty,0) > 0 THEN 'PART_AVAILABLE'
         WHEN ISNULL(x.OpeningWipQty,0)+ISNULL(x.IssuedToWipQty,0)-ISNULL(x.ConsumedQty,0)-ISNULL(x.NgReturnedQty,0)-ISNULL(x.DirectReturnedQty,0) > 0
          THEN CASE WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'WIP_IN_USE' ELSE 'WIP_AVAILABLE' END
         WHEN ISNULL(x.NgReturnedQty,0)>0 THEN 'NG_RETURNED'
         WHEN ISNULL(x.ConsumedQty,0)>0 THEN 'CONSUMED'
         ELSE 'NOT_ISSUED' END AS CartonMaterialState,
       h.HandlingUnitStatus,
       ISNULL(x.NgReturnedQty,0) AS NgReturnedQty,
       ISNULL(x.DirectReturnedQty,0) AS DirectReturnedQty
FROM MES.FVN_HandlingUnit h
JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId
JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = c.MaterialLotId
OUTER APPLY
(
 SELECT SUM(CASE WHEN e.EventType='OPENING_WIP' THEN e.Quantity ELSE 0 END) OpeningWipQty,
        SUM(CASE WHEN e.EventType IN('ISSUE_TO_WIP','REPLACEMENT_ISSUE','DIRECT_ISSUE') THEN e.Quantity ELSE 0 END) IssuedToWipQty,
        SUM(CASE WHEN e.EventType='CONSUME_FROM_WIP' THEN e.Quantity ELSE 0 END) ConsumedQty,
        SUM(CASE WHEN e.EventType='NG_RETURN' THEN e.Quantity ELSE 0 END) NgReturnedQty,
        SUM(CASE WHEN e.EventType='DIRECT_RETURN' THEN e.Quantity ELSE 0 END) DirectReturnedQty
 FROM MES.FVN_HandlingUnitMaterialEvent e
 WHERE e.HandlingUnitId = h.HandlingUnitId
) x;
GO

/* ===================== 3. Va 2 thu tuc cu (OBJECT_DEFINITION, kiem tra diem neo) ===================== */
DECLARE @def nvarchar(max), @new nvarchar(max), @p int;

/* 3a. PostHandlingUnit: SL da cap cua thung = cap + DIRECT_ISSUE - DIRECT_RETURN. */
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentIssue_PostHandlingUnit'));
IF @def IS NULL THROW 61020, 'usp_FVN_ComponentIssue_PostHandlingUnit is missing.', 1;
IF CHARINDEX(N'DIRECT_ISSUE', @def) = 0
BEGIN
    SET @new = REPLACE(@def, N'SELECT @IssuedQty=ISNULL(SUM(Quantity),0)',
        N'SELECT @IssuedQty=ISNULL(SUM(CASE WHEN EventType=''DIRECT_RETURN'' THEN -Quantity ELSE Quantity END),0)');
    SET @new = REPLACE(@new, N'EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'')',
        N'EventType IN(''ISSUE_TO_WIP'',''OPENING_WIP'',''DIRECT_ISSUE'',''DIRECT_RETURN'')');
    IF CHARINDEX(N'DIRECT_RETURN', @new) = 0 OR CHARINDEX(N'-Quantity ELSE Quantity', @new) = 0
        THROW 61021, 'PostHandlingUnit text did not match the expected anchors; patch it by hand (see header).', 1;
    SET @p = CHARINDEX(N'CREATE', @new);
    SET @new = STUFF(@new, @p, 6, N'ALTER');
    EXEC (@new);
END
GO
DECLARE @def nvarchar(max), @new nvarchar(max), @p int;
/* 3b. ConsumeHandlingUnit: DIRECT_ISSUE la hang da cap vao WIP; DIRECT_RETURN tru khoi WIP tai slot do. */
SET @def = OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionMaterial_ConsumeHandlingUnit'));
IF @def IS NULL THROW 61022, 'usp_FVN_ProductionMaterial_ConsumeHandlingUnit is missing.', 1;
IF CHARINDEX(N'DIRECT_ISSUE', @def) = 0
BEGIN
    IF CHARINDEX(N'''REPLACEMENT_ISSUE'')', @def) = 0
        THROW 61023, 'Consume procedure does not carry the 192 REPLACEMENT_ISSUE anchor; apply 192 first.', 1;
    SET @new = REPLACE(@def, N',''REPLACEMENT_ISSUE'')', N',''REPLACEMENT_ISSUE'',''DIRECT_ISSUE'')');
    SET @new = REPLACE(@new, N'EventType=''CONSUME_FROM_WIP'' THEN Quantity', N'EventType IN(''CONSUME_FROM_WIP'',''DIRECT_RETURN'') THEN Quantity');
    SET @new = REPLACE(@new, N'(EventType=''CONSUME_FROM_WIP'' AND FromSlotId=@FromSlotId)', N'(EventType IN(''CONSUME_FROM_WIP'',''DIRECT_RETURN'') AND FromSlotId=@FromSlotId)');
    IF CHARINDEX(N'DIRECT_ISSUE', @new) = 0 OR CHARINDEX(N'DIRECT_RETURN', @new) = 0
        THROW 61024, 'Consume procedure text did not match the expected anchors; patch it by hand (see header).', 1;
    SET @p = CHARINDEX(N'CREATE', @new);
    SET @new = STUFF(@new, @p, 6, N'ALTER');
    EXEC (@new);
END
GO

/* ===================== 4. Tao chung tu / them dong ===================== */
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_Create', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_Create;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_Create
    @SiteCode nvarchar(30), @VoucherType varchar(16), @ProductionPlanLineId bigint = NULL,
    @Reason nvarchar(300), @ReceiverName nvarchar(100) = NULL, @Note nvarchar(400) = NULL,
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @SiteCode = UPPER(LTRIM(RTRIM(@SiteCode)));
    IF NULLIF(@SiteCode, N'') IS NULL THROW 61100, N'SiteCode là bắt buộc.', 1;
    IF @VoucherType IS NULL OR @VoucherType NOT IN ('NO_TRACK_ISSUE','EXTRA_ISSUE','RETURN_TO_PART')
        THROW 61101, N'Loại chứng từ không hợp lệ.', 1;
    IF NULLIF(LTRIM(RTRIM(@Reason)), N'') IS NULL THROW 61102, N'Lý do lập chứng từ là bắt buộc.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 61103, N'Người lập là bắt buộc.', 1;
    IF NOT EXISTS (SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode = @SiteCode AND IsActive = 1)
        THROW 61104, N'Site không tồn tại hoặc đã ngừng dùng.', 1;
    DECLARE @DemandId bigint = NULL;
    IF @VoucherType = 'NO_TRACK_ISSUE'
    BEGIN
        IF @ProductionPlanLineId IS NULL THROW 61105, N'Chứng từ cấp NO_TRACK phải chọn dòng kế hoạch Firm.', 1;
        SELECT @DemandId = dh.ComponentDemandId
        FROM MES.FVN_ComponentDemandHeader dh
        WHERE dh.ProductionPlanLineId = @ProductionPlanLineId AND dh.SiteCode = @SiteCode AND dh.Status <> 'CANCELLED';
        IF @DemandId IS NULL THROW 61106, N'Dòng kế hoạch chưa có nhu cầu linh kiện (Firm), đã hủy hoặc khác Site.', 1;
    END
    ELSE SET @ProductionPlanLineId = NULL;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Id bigint;
        INSERT MES.FVN_WhComponentVoucher
            (SiteCode, VoucherNo, VoucherType, ProductionPlanLineId, ComponentDemandId, Reason, ReceiverName, Note, CreatedBy)
        VALUES (@SiteCode, CONVERT(nvarchar(80), NEWID()), @VoucherType, @ProductionPlanLineId, @DemandId,
                LTRIM(RTRIM(@Reason)), NULLIF(LTRIM(RTRIM(@ReceiverName)), N''), NULLIF(LTRIM(RTRIM(@Note)), N''), @ActorCode);
        SET @Id = SCOPE_IDENTITY();
        UPDATE MES.FVN_WhComponentVoucher
        SET VoucherNo = CONCAT(N'CTK-', FORMAT(SYSDATETIME(), 'yyMMdd'), N'-',
                               CASE WHEN @Id < 1000000 THEN RIGHT(CONCAT(N'000000', CONVERT(nvarchar(20), @Id)), 6)
                                    ELSE CONVERT(nvarchar(20), @Id) END)
        WHERE VoucherId = @Id;
        COMMIT;
        SELECT VoucherId, VoucherNo, VoucherType, Status FROM MES.FVN_WhComponentVoucher WHERE VoucherId = @Id;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH
END
GO

IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_AddLine', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_AddLine;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_AddLine
    @VoucherId bigint, @PartNo nvarchar(100) = NULL, @PlannedQty decimal(19,6) = NULL,
    @ComponentDemandLineId bigint = NULL, @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 61110, N'Người lập là bắt buộc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Site nvarchar(30), @Type varchar(16), @DemandId bigint, @Seq int, @LineId bigint, @Cond varchar(10) = 'NORMAL';
        SELECT @Site = SiteCode, @Type = VoucherType, @DemandId = ComponentDemandId
        FROM MES.FVN_WhComponentVoucher WITH (UPDLOCK, HOLDLOCK) WHERE VoucherId = @VoucherId;
        IF @Type IS NULL THROW 61111, N'Không tìm thấy chứng từ.', 1;

        IF @Type = 'NO_TRACK_ISSUE'
        BEGIN
            IF @ComponentDemandLineId IS NULL THROW 61112, N'Dòng NO_TRACK phải chọn từ danh sách nhu cầu.', 1;
            DECLARE @Outstanding decimal(19,6);
            SELECT @PartNo = dl.ComponentPartNo, @Outstanding = dl.NetRequiredQty - dl.IssuedQty
            FROM MES.FVN_ComponentDemandLine dl
            WHERE dl.ComponentDemandLineId = @ComponentDemandLineId AND dl.ComponentDemandId = @DemandId AND dl.SiteCode = @Site;
            IF @PartNo IS NULL THROW 61113, N'Dòng nhu cầu không thuộc nhu cầu / Site của chứng từ này.', 1;
            IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentDemandExpansion x
                           WHERE x.ComponentDemandId = @DemandId AND x.ComponentPartNo = @PartNo AND x.Disposition = 'NO_TRACK_LEAF')
                THROW 61114, N'Mã này không phải NO_TRACK; hãy cấp qua màn Yêu cầu / Xuất linh kiện PART → WIP.', 1;
            IF @Outstanding <= 0 THROW 61115, N'Mã này đã cấp đủ theo nhu cầu.', 1;
            IF @PlannedQty IS NULL SET @PlannedQty = @Outstanding;
            IF @PlannedQty > @Outstanding THROW 61116, N'Số lượng dự kiến vượt phần nhu cầu còn thiếu.', 1;
        END
        ELSE
        BEGIN
            IF @ComponentDemandLineId IS NOT NULL THROW 61117, N'Chỉ chứng từ NO_TRACK mới gắn dòng nhu cầu.', 1;
            SET @PartNo = LTRIM(RTRIM(@PartNo));
            IF NULLIF(@PartNo, N'') IS NULL THROW 61118, N'Mã linh kiện là bắt buộc.', 1;
            IF NOT EXISTS (SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode = @Site AND PartNo = @PartNo)
                THROW 61119, N'Mã linh kiện không tồn tại trong IFS tại Site này.', 1;
            IF @Type = 'RETURN_TO_PART' SET @Cond = 'SURPLUS';
        END
        IF @PlannedQty IS NULL OR @PlannedQty <= 0 THROW 61120, N'Số lượng dự kiến phải lớn hơn 0.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherLine WHERE VoucherId = @VoucherId AND PartNo = @PartNo)
            THROW 61121, N'Mã này đã có trên chứng từ.', 1;

        SELECT @Seq = ISNULL(MAX(LineSeq), 0) + 1 FROM MES.FVN_WhComponentVoucherLine WHERE VoucherId = @VoucherId;
        INSERT MES.FVN_WhComponentVoucherLine (VoucherId, LineSeq, PartNo, ComponentDemandLineId, Condition, PlannedQty, CreatedBy)
        VALUES (@VoucherId, @Seq, @PartNo, @ComponentDemandLineId, @Cond, @PlannedQty, @ActorCode);
        SET @LineId = SCOPE_IDENTITY();
        /* Them dong moi vao chung tu da du: chung tu quay lai trang thai chua du. */
        UPDATE MES.FVN_WhComponentVoucher SET Status = 'POSTED_SHORT' WHERE VoucherId = @VoucherId AND Status = 'POSTED_FULL';
        COMMIT;
        SELECT @LineId AS VoucherLineId, @Seq AS LineSeq, @PartNo AS PartNo, @PlannedQty AS PlannedQty;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH
END
GO

/* ===================== 5. Danh sach ma NO_TRACK can kho cap (theo dong ke hoach Firm) ===================== */
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_ListNoTrackRequirements', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_ListNoTrackRequirements;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_ListNoTrackRequirements
    @SiteCode nvarchar(30), @FromDate date = NULL, @ToDate date = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT pl.ProductionPlanLineId, p.PlanNo, ISNULL(pl.ProductionDate, p.PlanDate) AS ProductionDate,
           pl.ShiftCode, pl.ProductionLineCode, pl.ProductPartNo, pl.PlannedQty AS ProductPlannedQty,
           dh.ComponentDemandId, dl.ComponentDemandLineId, dl.ComponentPartNo, ip.Description AS PartDescription,
           e.ParentPartNo, e.PathText, dl.RequiredQty, dl.NetRequiredQty, dl.IssuedQty,
           CASE WHEN dl.NetRequiredQty - dl.IssuedQty > 0 THEN dl.NetRequiredQty - dl.IssuedQty ELSE 0 END AS OutstandingQty,
           dl.UomCode, ISNULL(pa.PartAvailableQty, 0) AS PartAvailableQty
    FROM MES.FVN_ComponentDemandLine dl
    JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId = dl.ComponentDemandId AND dh.Status IN ('OPEN','PARTIAL')
    JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = dh.ProductionPlanLineId
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = pl.ProductionPlanId AND p.Status NOT IN ('CANCELLED','CLOSED')
    CROSS APPLY (SELECT TOP (1) x.ParentPartNo, x.PathText
                 FROM MES.FVN_ComponentDemandExpansion x
                 WHERE x.ComponentDemandId = dl.ComponentDemandId AND x.ComponentPartNo = dl.ComponentPartNo
                   AND x.Disposition = 'NO_TRACK_LEAF' ORDER BY x.NodeNo) e
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = dl.SiteCode AND ip.PartNo = dl.ComponentPartNo
    OUTER APPLY (SELECT SUM(b.OnHandQty - b.ReservedQty) AS PartAvailableQty
                 FROM MES.FVN_InventoryBalance b
                 JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
                      AND la.AreaCount = 1 AND la.AreaCode = 'PART'
                 WHERE b.SiteCode = dl.SiteCode AND b.PartNo = dl.ComponentPartNo AND b.StockState = 'AVAILABLE') pa
    WHERE dl.SiteCode = @SiteCode
      AND dl.NetRequiredQty - dl.IssuedQty > 0
      AND (@FromDate IS NULL OR ISNULL(pl.ProductionDate, p.PlanDate) >= @FromDate)
      AND (@ToDate IS NULL OR ISNULL(pl.ProductionDate, p.PlanDate) <= @ToDate)
    ORDER BY ISNULL(pl.ProductionDate, p.PlanDate), pl.ProductionLineCode, p.PlanNo, dl.ComponentPartNo;
END
GO

/* ===================== 6. Quet thung tra ve: thung dang con hang o WIP ===================== */
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_ResolveReturnCarton', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_ResolveReturnCarton;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_ResolveReturnCarton
    @SiteCode nvarchar(30), @HandlingUnitQrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @HuId bigint;
    SELECT @HuId = HandlingUnitId FROM MES.FVN_HandlingUnit WHERE SiteCode = @SiteCode AND QrPayload = @HandlingUnitQrPayload;
    IF @HuId IS NULL THROW 61140, N'QR thùng không tồn tại tại Site này.', 1;
    SELECT h.HandlingUnitId, h.ContainerCode, h.QrPayload, c.PartNo, ip.Description AS PartDescription,
           c.MaterialLotId, ml.LotNo, s.SlotId AS FromSlotId, s.WipAtSlotQty,
           CONCAT(ml.LotNo, N' | thùng ', h.ContainerCode, N' | WIP slot ', s.SlotId, N' | còn ',
                  CONVERT(nvarchar(40), s.WipAtSlotQty)) AS SourceDisplay
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = c.MaterialLotId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = h.SiteCode AND ip.PartNo = c.PartNo
    CROSS APPLY
    (
        SELECT q.SlotId, SUM(q.Q) AS WipAtSlotQty
        FROM
        (
            SELECT e.ToSlotId AS SlotId, e.Quantity AS Q FROM MES.FVN_HandlingUnitMaterialEvent e
            WHERE e.HandlingUnitId = h.HandlingUnitId AND e.EventType IN ('ISSUE_TO_WIP','OPENING_WIP','REPLACEMENT_ISSUE','DIRECT_ISSUE')
            UNION ALL
            SELECT e.FromSlotId, -e.Quantity FROM MES.FVN_HandlingUnitMaterialEvent e
            WHERE e.HandlingUnitId = h.HandlingUnitId AND e.EventType IN ('CONSUME_FROM_WIP','NG_RETURN','DIRECT_RETURN')
        ) q
        GROUP BY q.SlotId HAVING SUM(q.Q) > 0
    ) s
    WHERE h.HandlingUnitId = @HuId
    ORDER BY s.WipAtSlotQty DESC, s.SlotId;
    IF @@ROWCOUNT = 0 THROW 61141, N'Thùng không còn số lượng ở khu vực WIP để trả về PART.', 1;
END
GO

/* ===================== 7. GHI NHAN 1 THUNG len 1 dong chung tu (ghi ton ngay) ===================== */
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_PostCarton', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_PostCarton;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_PostCarton
    @VoucherLineId bigint, @HandlingUnitQrPayload nvarchar(120), @FromSlotId int, @ToSlotId int,
    @Quantity decimal(19,6), @ActorCode nvarchar(100), @IdempotencyKey nvarchar(170)
AS
BEGIN
    /* Voi NO_TRACK_ISSUE, thu tuc cap cu tra them 1 result set cua no; result set CUOI CUNG luon la ket qua cua thu tuc nay. */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Quantity IS NULL OR @Quantity <= 0 OR NULLIF(LTRIM(RTRIM(@HandlingUnitQrPayload)), N'') IS NULL
        THROW 61150, N'QR thùng và số lượng dương là bắt buộc.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL OR NULLIF(LTRIM(RTRIM(@IdempotencyKey)), N'') IS NULL
        THROW 61151, N'Người thao tác và IdempotencyKey là bắt buộc.', 1;
    IF @FromSlotId IS NULL OR @ToSlotId IS NULL OR @FromSlotId = @ToSlotId
        THROW 61152, N'Slot nguồn và Slot đích là bắt buộc và phải khác nhau.', 1;

    IF EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherPosting WHERE IdempotencyKey = @IdempotencyKey)
    BEGIN
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherPosting
                       WHERE IdempotencyKey = @IdempotencyKey AND VoucherLineId = @VoucherLineId AND Quantity = @Quantity
                         AND FromSlotId = @FromSlotId AND ToSlotId = @ToSlotId)
            THROW 61153, N'IdempotencyKey đã được dùng cho một lần ghi nhận khác.', 1;
        SELECT po.WhVoucherPostingId, po.VoucherId, v.VoucherNo, v.Status, l.PostedQty, l.PlannedQty, po.InventoryTransactionId
        FROM MES.FVN_WhComponentVoucherPosting po
        JOIN MES.FVN_WhComponentVoucher v ON v.VoucherId = po.VoucherId
        JOIN MES.FVN_WhComponentVoucherLine l ON l.VoucherLineId = po.VoucherLineId
        WHERE po.IdempotencyKey = @IdempotencyKey;
        RETURN;
    END;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @VoucherId bigint, @Site nvarchar(30), @VoucherNo nvarchar(80), @Type varchar(16), @PartNo nvarchar(100),
                @Planned decimal(19,6), @Posted decimal(19,6), @DemandLineId bigint, @LineSeq int;
        SELECT @VoucherId = l.VoucherId, @PartNo = l.PartNo, @Planned = l.PlannedQty, @Posted = l.PostedQty,
               @DemandLineId = l.ComponentDemandLineId, @LineSeq = l.LineSeq,
               @Type = v.VoucherType, @Site = v.SiteCode, @VoucherNo = v.VoucherNo
        FROM MES.FVN_WhComponentVoucherLine l WITH (UPDLOCK, HOLDLOCK)
        JOIN MES.FVN_WhComponentVoucher v ON v.VoucherId = l.VoucherId
        WHERE l.VoucherLineId = @VoucherLineId;
        IF @VoucherId IS NULL THROW 61154, N'Không tìm thấy dòng chứng từ.', 1;
        IF @Quantity > @Planned - @Posted
            THROW 61155, N'Số lượng vượt phần còn thiếu của dòng chứng từ.', 1;

        DECLARE @HuId bigint, @LotId bigint, @CartonPart nvarchar(100), @PackedQty decimal(19,6);
        SELECT @HuId = h.HandlingUnitId, @LotId = c.MaterialLotId, @CartonPart = c.PartNo, @PackedQty = c.PackedQty
        FROM MES.FVN_HandlingUnit h WITH (UPDLOCK, HOLDLOCK)
        JOIN MES.FVN_HandlingUnitContent c ON c.HandlingUnitId = h.HandlingUnitId
        WHERE h.SiteCode = @Site AND h.QrPayload = @HandlingUnitQrPayload AND h.HandlingUnitStatus = 'SEALED';
        IF @HuId IS NULL THROW 61156, N'Thùng không tồn tại, khác Site hoặc chưa SEALED.', 1;
        IF @CartonPart <> @PartNo
            THROW 61157, N'Thùng thuộc linh kiện khác với dòng chứng từ.', 1;

        DECLARE @TxnId bigint, @IssueLineId bigint = NULL, @PostKey nvarchar(180) = N'WHV:' + @IdempotencyKey,
                @FromLoc nvarchar(100), @Avail decimal(19,6), @PostingId bigint;

        IF @Type = 'NO_TRACK_ISSUE'
        BEGIN
            /* Dung CHINH thu tuc cap cu: cap nhat IssuedQty nhu cau, FIFO, vet thung ISSUE_TO_WIP. */
            EXEC MES.usp_FVN_ComponentIssue_PostHandlingUnit
                @SiteCode = @Site, @IssueNo = @VoucherNo, @ComponentDemandLineId = @DemandLineId,
                @HandlingUnitQrPayload = @HandlingUnitQrPayload, @FromSlotId = @FromSlotId, @ToSlotId = @ToSlotId,
                @Quantity = @Quantity, @IssuedBy = @ActorCode, @IdempotencyKey = @IdempotencyKey;
            SELECT @IssueLineId = ComponentIssueLineId, @TxnId = InventoryTransactionId
            FROM MES.FVN_ComponentIssueLine WHERE IdempotencyKey = @IdempotencyKey;
            IF @IssueLineId IS NULL OR @TxnId IS NULL THROW 61158, N'Không tìm thấy dòng cấp sau khi ghi sổ.', 1;
        END
        ELSE IF @Type = 'EXTRA_ISSUE'
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode = @Site AND SlotId = @FromSlotId AND AreaCode = 'PART' AND IsActive = 1)
                THROW 61159, N'Slot nguồn phải thuộc khu vực PART đang hoạt động.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode = @Site AND SlotId = @ToSlotId AND AreaCode = 'WIP' AND IsActive = 1)
                THROW 61160, N'Slot đích phải thuộc khu vực WIP đang hoạt động.', 1;
            DECLARE @IssuedQty decimal(19,6);
            SELECT @IssuedQty = ISNULL(SUM(CASE WHEN EventType = 'DIRECT_RETURN' THEN -Quantity ELSE Quantity END), 0)
            FROM MES.FVN_HandlingUnitMaterialEvent WITH (UPDLOCK, HOLDLOCK)
            WHERE HandlingUnitId = @HuId AND EventType IN ('ISSUE_TO_WIP','OPENING_WIP','DIRECT_ISSUE','DIRECT_RETURN');
            IF @Quantity > @PackedQty - @IssuedQty
                THROW 61161, N'Số lượng vượt số lượng còn lại của chính thùng này tại PART.', 1;
            SELECT @FromLoc = LocationNo FROM dbo.FVN_SlotMesLocation
            WHERE SiteCode = @Site AND SlotId = @FromSlotId AND IsPrimary = 1 AND IsActive = 1;
            IF @FromLoc IS NULL THROW 61162, N'Slot nguồn chưa map Location MES.', 1;
            SELECT @Avail = SUM(OnHandQty - ReservedQty) FROM MES.FVN_InventoryBalance
            WHERE SiteCode = @Site AND PartNo = @PartNo AND MaterialLotId = @LotId AND LocationNo = @FromLoc AND StockState = 'AVAILABLE';
            IF ISNULL(@Avail, 0) < @Quantity
                THROW 61163, N'Tồn khả dụng của LOT tại Slot nguồn thấp hơn số lượng cấp.', 1;

            /* FIFO tai ranh gioi SQL, giong cap theo nhu cau (186): con LOT cu hon kha dung o PART thi chan. */
            DECLARE @CandFifo datetime2(3), @CandLotNo nvarchar(120);
            SELECT @CandFifo = FifoAtUtc, @CandLotNo = LotNo FROM MES.vw_FVN_InventoryLotBalance
            WHERE SiteCode = @Site AND PartNo = @PartNo AND MaterialLotId = @LotId;
            IF @CandFifo IS NULL THROW 61164, N'Không xác định được khóa FIFO của LOT trên thùng.', 1;
            IF EXISTS
            (
                SELECT 1
                FROM MES.FVN_InventoryBalance b
                JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
                     AND la.AreaCount = 1 AND la.AreaCode = 'PART'
                JOIN MES.vw_FVN_InventoryLotBalance fifo ON fifo.SiteCode = b.SiteCode AND fifo.PartNo = b.PartNo
                     AND fifo.MaterialLotId = b.MaterialLotId
                WHERE b.SiteCode = @Site AND b.PartNo = @PartNo AND b.StockState = 'AVAILABLE' AND b.OnHandQty > b.ReservedQty
                  AND (fifo.FifoAtUtc < @CandFifo OR
                       (fifo.FifoAtUtc = @CandFifo AND (fifo.LotNo < @CandLotNo OR (fifo.LotNo = @CandLotNo AND fifo.MaterialLotId < @LotId))))
            )
                THROW 61165, N'Vi phạm FIFO: còn LOT cũ hơn khả dụng tại 20-PART. Hãy quét thùng thuộc LOT cũ nhất trước.', 1;

            EXEC dbo.usp_FVN_PCTP_PostStockMovement
                @SiteCode = @Site, @PartNo = @PartNo, @MaterialLotId = @LotId, @MovementType = 'MOVE', @Quantity = @Quantity,
                @ReferenceType = 'WH_VOUCHER_ISSUE', @IdempotencyKey = @PostKey, @ActorCode = @ActorCode,
                @InventoryTransactionId = @TxnId OUTPUT, @FromSlotId = @FromSlotId, @ToSlotId = @ToSlotId,
                @FromStockState = 'AVAILABLE', @ToStockState = 'WIP', @ReferenceNo = @VoucherNo, @ReferenceLineNo = @LineSeq;
            IF @TxnId IS NULL THROW 61166, N'Không nhận được InventoryTransactionId sau khi ghi sổ.', 1;
        END
        ELSE /* RETURN_TO_PART: tra linh kien THUA tu WIP ve PART */
        BEGIN
            IF NOT EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode = @Site AND SlotId = @FromSlotId AND AreaCode = 'WIP' AND IsActive = 1)
                THROW 61167, N'Slot nguồn phải thuộc khu vực WIP đang hoạt động.', 1;
            IF NOT EXISTS (SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode = @Site AND SlotId = @ToSlotId AND AreaCode = 'PART' AND IsActive = 1)
                THROW 61168, N'Slot đích phải thuộc khu vực PART đang hoạt động.', 1;
            DECLARE @WipAtSlot decimal(19,6);
            SELECT @WipAtSlot = ISNULL(SUM(CASE
                       WHEN EventType IN ('ISSUE_TO_WIP','OPENING_WIP','REPLACEMENT_ISSUE','DIRECT_ISSUE') AND ToSlotId = @FromSlotId THEN Quantity
                       WHEN EventType IN ('CONSUME_FROM_WIP','NG_RETURN','DIRECT_RETURN') AND FromSlotId = @FromSlotId THEN -Quantity
                       ELSE 0 END), 0)
            FROM MES.FVN_HandlingUnitMaterialEvent WITH (UPDLOCK, HOLDLOCK)
            WHERE HandlingUnitId = @HuId;
            IF @Quantity > @WipAtSlot
                THROW 61169, N'Số lượng trả vượt số lượng thùng này còn tại WIP ở Slot nguồn.', 1;
            SELECT @FromLoc = LocationNo FROM dbo.FVN_SlotMesLocation
            WHERE SiteCode = @Site AND SlotId = @FromSlotId AND IsPrimary = 1 AND IsActive = 1;
            IF @FromLoc IS NULL THROW 61170, N'Slot WIP nguồn chưa map Location MES.', 1;
            SELECT @Avail = SUM(OnHandQty - ReservedQty) FROM MES.FVN_InventoryBalance
            WHERE SiteCode = @Site AND PartNo = @PartNo AND MaterialLotId = @LotId AND LocationNo = @FromLoc AND StockState = 'WIP';
            IF ISNULL(@Avail, 0) < @Quantity
                THROW 61171, N'Tồn WIP của LOT tại Slot nguồn thấp hơn số lượng trả (đã tiêu hao hoặc đang giữ).', 1;

            EXEC dbo.usp_FVN_PCTP_PostStockMovement
                @SiteCode = @Site, @PartNo = @PartNo, @MaterialLotId = @LotId, @MovementType = 'MOVE', @Quantity = @Quantity,
                @ReferenceType = 'WH_VOUCHER_RETURN', @IdempotencyKey = @PostKey, @ActorCode = @ActorCode,
                @InventoryTransactionId = @TxnId OUTPUT, @FromSlotId = @FromSlotId, @ToSlotId = @ToSlotId,
                @FromStockState = 'WIP', @ToStockState = 'AVAILABLE', @ReferenceNo = @VoucherNo, @ReferenceLineNo = @LineSeq;
            IF @TxnId IS NULL THROW 61172, N'Không nhận được InventoryTransactionId sau khi ghi sổ.', 1;
        END

        INSERT MES.FVN_WhComponentVoucherPosting
            (VoucherId, VoucherLineId, HandlingUnitId, MaterialLotId, Quantity, FromSlotId, ToSlotId,
             InventoryTransactionId, ComponentIssueLineId, IdempotencyKey, ActorCode)
        VALUES (@VoucherId, @VoucherLineId, @HuId, @LotId, @Quantity, @FromSlotId, @ToSlotId,
                @TxnId, @IssueLineId, @IdempotencyKey, @ActorCode);
        SET @PostingId = SCOPE_IDENTITY();

        IF @Type IN ('EXTRA_ISSUE','RETURN_TO_PART')
            INSERT MES.FVN_HandlingUnitMaterialEvent
                (HandlingUnitId, SiteCode, PartNo, MaterialLotId, EventType, Quantity, FromSlotId, ToSlotId,
                 InventoryTransactionId, WhVoucherPostingId, ReferenceNo, IdempotencyKey, ActorCode)
            VALUES (@HuId, @Site, @PartNo, @LotId,
                    CASE WHEN @Type = 'EXTRA_ISSUE' THEN 'DIRECT_ISSUE' ELSE 'DIRECT_RETURN' END,
                    @Quantity, @FromSlotId, @ToSlotId, @TxnId, @PostingId, @VoucherNo, N'WHV-HU:' + @IdempotencyKey, @ActorCode);

        UPDATE MES.FVN_WhComponentVoucherLine SET PostedQty = PostedQty + @Quantity WHERE VoucherLineId = @VoucherLineId;
        UPDATE v
        SET LastPostedAtUtc = SYSUTCDATETIME(),
            Status = CASE WHEN EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherLine x
                                       WHERE x.VoucherId = v.VoucherId AND x.PostedQty < x.PlannedQty)
                          THEN 'POSTED_SHORT' ELSE 'POSTED_FULL' END
        FROM MES.FVN_WhComponentVoucher v WHERE v.VoucherId = @VoucherId;
        COMMIT;

        SELECT @PostingId AS WhVoucherPostingId, @VoucherId AS VoucherId, v.VoucherNo, v.Status,
               l.PostedQty, l.PlannedQty, @TxnId AS InventoryTransactionId
        FROM MES.FVN_WhComponentVoucher v
        JOIN MES.FVN_WhComponentVoucherLine l ON l.VoucherLineId = @VoucherLineId
        WHERE v.VoucherId = @VoucherId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH
END
GO

/* ===================== 8. Ghi chu giao bu, bo dong chua ghi ===================== */
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_SetLineNote', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_SetLineNote;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_SetLineNote
    @VoucherLineId bigint, @ShortageNote nvarchar(300), @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 61180, N'Người thao tác là bắt buộc.', 1;
    UPDATE MES.FVN_WhComponentVoucherLine SET ShortageNote = NULLIF(LTRIM(RTRIM(@ShortageNote)), N'')
    WHERE VoucherLineId = @VoucherLineId;
    IF @@ROWCOUNT = 0 THROW 61181, N'Không tìm thấy dòng chứng từ.', 1;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_RemoveLine', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_RemoveLine;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_RemoveLine
    @VoucherLineId bigint, @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 61182, N'Người thao tác là bắt buộc.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @VoucherId bigint, @Posted decimal(19,6);
        SELECT @VoucherId = VoucherId, @Posted = PostedQty FROM MES.FVN_WhComponentVoucherLine WITH (UPDLOCK, HOLDLOCK)
        WHERE VoucherLineId = @VoucherLineId;
        IF @VoucherId IS NULL THROW 61183, N'Không tìm thấy dòng chứng từ.', 1;
        IF @Posted > 0 OR EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherPosting WHERE VoucherLineId = @VoucherLineId)
            THROW 61184, N'Dòng đã có ghi nhận tồn kho, không được xóa. Hãy lập chứng từ trả để sửa.', 1;
        DELETE MES.FVN_WhComponentVoucherLine WHERE VoucherLineId = @VoucherLineId;
        UPDATE v
        SET Status = CASE WHEN NOT EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherPosting p WHERE p.VoucherId = v.VoucherId) THEN 'DRAFT'
                          WHEN EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherLine x WHERE x.VoucherId = v.VoucherId AND x.PostedQty < x.PlannedQty) THEN 'POSTED_SHORT'
                          ELSE 'POSTED_FULL' END
        FROM MES.FVN_WhComponentVoucher v WHERE v.VoucherId = @VoucherId;
        COMMIT;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK;
        THROW;
    END CATCH
END
GO

/* ===================== 9. Doc: danh sach, dong, ghi nhan, in ===================== */
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_List', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_List;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_List
    @SiteCode nvarchar(30), @Status varchar(12) = NULL, @VoucherType varchar(16) = NULL,
    @FromDate date = NULL, @ToDate date = NULL
AS
BEGIN
    SET NOCOUNT ON;
    SELECT v.VoucherId, v.VoucherNo, v.VoucherType, v.Status, v.Reason, v.ReceiverName, v.CreatedBy, v.CreatedAtUtc,
           v.LastPostedAtUtc, v.PrintCount, p.PlanNo, pl.ProductPartNo,
           ISNULL(ln.LineCount, 0) AS LineCount, ISNULL(ln.ShortLineCount, 0) AS ShortLineCount,
           ISNULL(po.PostingCount, 0) AS PostingCount
    FROM MES.FVN_WhComponentVoucher v
    LEFT JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = v.ProductionPlanLineId
    LEFT JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = pl.ProductionPlanId
    OUTER APPLY (SELECT COUNT(*) AS LineCount, SUM(CASE WHEN x.PostedQty < x.PlannedQty THEN 1 ELSE 0 END) AS ShortLineCount
                 FROM MES.FVN_WhComponentVoucherLine x WHERE x.VoucherId = v.VoucherId) ln
    OUTER APPLY (SELECT COUNT(*) AS PostingCount FROM MES.FVN_WhComponentVoucherPosting y WHERE y.VoucherId = v.VoucherId) po
    WHERE v.SiteCode = @SiteCode
      AND (@Status IS NULL OR v.Status = @Status)
      AND (@VoucherType IS NULL OR v.VoucherType = @VoucherType)
      AND (@FromDate IS NULL OR CONVERT(date, v.CreatedAtUtc) >= @FromDate)
      AND (@ToDate IS NULL OR CONVERT(date, v.CreatedAtUtc) <= @ToDate)
    ORDER BY v.VoucherId DESC;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_GetLines', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_GetLines;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_GetLines @VoucherId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SELECT l.VoucherLineId, l.LineSeq, l.PartNo, ip.Description AS PartDescription, ip.UnitMeas AS UomCode,
           l.ComponentDemandLineId, l.Condition, l.PlannedQty, l.PostedQty,
           l.PlannedQty - l.PostedQty AS RemainingQty,
           CASE WHEN l.PostedQty >= l.PlannedQty THEN 'DU' ELSE 'CHUA_DU' END AS Completeness,
           l.ShortageNote
    FROM MES.FVN_WhComponentVoucherLine l
    JOIN MES.FVN_WhComponentVoucher v ON v.VoucherId = l.VoucherId
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = v.SiteCode AND ip.PartNo = l.PartNo
    WHERE l.VoucherId = @VoucherId
    ORDER BY l.LineSeq;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_GetPostings', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_GetPostings;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_GetPostings @VoucherId bigint
AS
BEGIN
    SET NOCOUNT ON;
    SELECT po.WhVoucherPostingId, l.LineSeq, l.PartNo, h.ContainerCode, ml.LotNo, po.Quantity,
           CONCAT(wf.Name, N' / ', rf.RackName, N' / Slot ', sf.SlotNumber) AS FromSlotDisplay,
           CONCAT(wt.Name, N' / ', rt.RackName, N' / Slot ', st.SlotNumber) AS ToSlotDisplay,
           po.ActorCode, po.PostedAtUtc, po.InventoryTransactionId
    FROM MES.FVN_WhComponentVoucherPosting po
    JOIN MES.FVN_WhComponentVoucher v ON v.VoucherId = po.VoucherId
    JOIN MES.FVN_WhComponentVoucherLine l ON l.VoucherLineId = po.VoucherLineId
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId = po.HandlingUnitId
    JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId = po.MaterialLotId
    LEFT JOIN dbo.FVN_Slot sf ON sf.SiteCode = v.SiteCode AND sf.SlotId = po.FromSlotId
    LEFT JOIN dbo.FVN_Rack rf ON rf.SiteCode = sf.SiteCode AND rf.RackId = sf.RackId
    LEFT JOIN dbo.FVN_Warehouse wf ON wf.SiteCode = rf.SiteCode AND wf.WarehouseId = rf.WarehouseId
    LEFT JOIN dbo.FVN_Slot st ON st.SiteCode = v.SiteCode AND st.SlotId = po.ToSlotId
    LEFT JOIN dbo.FVN_Rack rt ON rt.SiteCode = st.SiteCode AND rt.RackId = st.RackId
    LEFT JOIN dbo.FVN_Warehouse wt ON wt.SiteCode = rt.SiteCode AND wt.WarehouseId = rt.WarehouseId
    WHERE po.VoucherId = @VoucherId
    ORDER BY po.WhVoucherPostingId;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_GetPrint', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_GetPrint;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_GetPrint
    @VoucherId bigint, @ActorCode nvarchar(100), @MarkPrinted bit = 1
AS
BEGIN
    /* Chi cho in khi DA ghi nhan thao tac tren phan mem. Dong chua du phai co ghi chu giao bu. Tra 3 result set: header, dong, thung. */
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucher WHERE VoucherId = @VoucherId)
        THROW 61190, N'Không tìm thấy chứng từ.', 1;
    IF NOT EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherPosting WHERE VoucherId = @VoucherId)
        THROW 61191, N'Chưa ghi nhận thao tác xuất / trả nào trên phần mềm nên chưa được in chứng từ.', 1;
    IF EXISTS (SELECT 1 FROM MES.FVN_WhComponentVoucherLine
               WHERE VoucherId = @VoucherId AND PostedQty < PlannedQty AND NULLIF(LTRIM(RTRIM(ShortageNote)), N'') IS NULL)
        THROW 61192, N'Còn dòng chưa đủ số lượng nhưng chưa có ghi chú giao bù. Nhập ghi chú trước khi in.', 1;
    IF @MarkPrinted = 1
        UPDATE MES.FVN_WhComponentVoucher
        SET PrintCount = PrintCount + 1, LastPrintedAtUtc = SYSUTCDATETIME(), LastPrintedBy = @ActorCode
        WHERE VoucherId = @VoucherId;
    SELECT v.VoucherId, v.SiteCode, v.VoucherNo, v.VoucherType, v.Status, v.Reason, v.ReceiverName, v.Note,
           v.CreatedBy, v.CreatedAtUtc, v.LastPostedAtUtc, v.PrintCount, p.PlanNo, pl.ProductPartNo, pl.ProductionLineCode
    FROM MES.FVN_WhComponentVoucher v
    LEFT JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = v.ProductionPlanLineId
    LEFT JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = pl.ProductionPlanId
    WHERE v.VoucherId = @VoucherId;
    EXEC MES.usp_FVN_WhVoucher_GetLines @VoucherId = @VoucherId;
    EXEC MES.usp_FVN_WhVoucher_GetPostings @VoucherId = @VoucherId;
END
GO

/* ===================== 10. Doi soat ton: tong nhap = PART + WIP + quarantine + da tieu hao / xuat ===================== */
IF OBJECT_ID(N'MES.vw_FVN_ComponentStockReconciliation', N'V') IS NOT NULL DROP VIEW MES.vw_FVN_ComponentStockReconciliation;
GO
CREATE VIEW MES.vw_FVN_ComponentStockReconciliation
AS
WITH ComponentParts AS
(
    SELECT DISTINCT b.SiteCode, b.PartNo
    FROM MES.FVN_InventoryBalance b
    JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo
         AND la.AreaCount = 1 AND la.AreaCode IN ('PART','WIP')
),
Bal AS
(
    SELECT b.SiteCode, b.PartNo,
           SUM(CASE WHEN b.StockState = 'AVAILABLE' AND la.AreaCode = 'PART' THEN b.OnHandQty ELSE 0 END) AS PartQty,
           SUM(CASE WHEN b.StockState = 'WIP' THEN b.OnHandQty ELSE 0 END) AS WipQty,
           SUM(CASE WHEN b.StockState = 'QUARANTINE' THEN b.OnHandQty ELSE 0 END) AS QuarantineQty,
           SUM(b.OnHandQty) AS OnHandQty
    FROM MES.FVN_InventoryBalance b
    LEFT JOIN MES.vw_FVN_LocationArea la ON la.SiteCode = b.SiteCode AND la.LocationNo = b.LocationNo AND la.AreaCount = 1
    GROUP BY b.SiteCode, b.PartNo
),
Led AS
(
    SELECT t.SiteCode, t.PartNo,
           SUM(CASE WHEN t.MovementType IN ('RECEIPT','RETURN','ADJUST_IN','PROD_RECEIPT') THEN t.Quantity ELSE 0 END) AS ReceivedQty,
           SUM(CASE WHEN t.MovementType = 'ISSUE' AND t.FromStockState = 'WIP' THEN t.Quantity ELSE 0 END) AS ConsumedQty,
           SUM(CASE WHEN t.MovementType = 'SCRAP' THEN t.Quantity ELSE 0 END) AS ScrapQty,
           SUM(CASE WHEN (t.MovementType = 'ISSUE' AND ISNULL(t.FromStockState, '') <> 'WIP') OR t.MovementType = 'ADJUST_OUT'
                    THEN t.Quantity ELSE 0 END) AS OtherOutQty
    FROM MES.FVN_InventoryTransaction t
    GROUP BY t.SiteCode, t.PartNo
)
SELECT cp.SiteCode, cp.PartNo,
       ISNULL(bal.PartQty, 0) AS PartQty, ISNULL(bal.WipQty, 0) AS WipQty, ISNULL(bal.QuarantineQty, 0) AS QuarantineQty,
       ISNULL(bal.OnHandQty, 0) AS OnHandQty,
       ISNULL(led.ReceivedQty, 0) AS ReceivedQty, ISNULL(led.ConsumedQty, 0) AS ConsumedQty,
       ISNULL(led.ScrapQty, 0) AS ScrapQty, ISNULL(led.OtherOutQty, 0) AS OtherOutQty,
       ISNULL(led.ReceivedQty, 0) - ISNULL(led.ConsumedQty, 0) - ISNULL(led.ScrapQty, 0) - ISNULL(led.OtherOutQty, 0) AS ExpectedOnHandQty,
       ISNULL(bal.OnHandQty, 0)
         - (ISNULL(led.ReceivedQty, 0) - ISNULL(led.ConsumedQty, 0) - ISNULL(led.ScrapQty, 0) - ISNULL(led.OtherOutQty, 0)) AS DiffQty
FROM ComponentParts cp
LEFT JOIN Bal bal ON bal.SiteCode = cp.SiteCode AND bal.PartNo = cp.PartNo
LEFT JOIN Led led ON led.SiteCode = cp.SiteCode AND led.PartNo = cp.PartNo;
GO
IF OBJECT_ID(N'MES.usp_FVN_WhVoucher_Reconcile', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_WhVoucher_Reconcile;
GO
CREATE PROCEDURE MES.usp_FVN_WhVoucher_Reconcile @SiteCode nvarchar(30), @OnlyMismatch bit = 1
AS
BEGIN
    SET NOCOUNT ON;
    SELECT r.SiteCode, r.PartNo, ip.Description AS PartDescription, r.PartQty, r.WipQty, r.QuarantineQty, r.OnHandQty,
           r.ReceivedQty, r.ConsumedQty, r.ScrapQty, r.OtherOutQty, r.ExpectedOnHandQty, r.DiffQty
    FROM MES.vw_FVN_ComponentStockReconciliation r
    LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = r.SiteCode AND ip.PartNo = r.PartNo
    WHERE r.SiteCode = @SiteCode AND (@OnlyMismatch = 0 OR r.DiffQty <> 0)
    ORDER BY ABS(r.DiffQty) DESC, r.PartNo;
END
GO

INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName)
VALUES ('196', N'Warehouse-owned component vouchers: NO_TRACK issue, extra issue, surplus return, print gate, stock reconciliation');
GO
SELECT MigrationVersion, MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '196';
GO