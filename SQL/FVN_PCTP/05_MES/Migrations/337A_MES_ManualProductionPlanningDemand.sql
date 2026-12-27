/*
 Migration 337A: connect PCTP-owned Manual Part/BOM to the existing MES production-plan FIRM workflow.
 IFS plans keep the existing demand generator and IFS inventory FK unchanged.
 MANUAL plans create a separate, traceable demand snapshot. They are deliberately blocked from
 production-order release / stock issue until the internal inventory and LOT adapters are implemented.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 59700,N'Migration 337 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL THROW 59701,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='336')
    THROW 59702,N'Cần migration 336 trước migration 337.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='337A') RETURN;
/* File này từng mang số 337, trùng với 337_MES_ComponentPoTemListShowsPreIssuedTag nên ledger '337' không chứng minh được nó đã chạy.
   Toàn bộ nội dung nằm trong một transaction: thủ tục dưới đây tồn tại nghĩa là đã áp dụng đủ, chỉ cần ghi sổ 337A. */
IF OBJECT_ID(N'MES.usp_FVN_GenerateManualComponentDemand',N'P') IS NOT NULL
BEGIN
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('337A',N'MANUAL Part/BOM production-plan import and separate multi-level demand snapshot');
    RETURN;
END;
IF OBJECT_ID(N'MES.FVN_ProductionPlanLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ComponentDemandHeader',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionPlan_Firm',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionPlan_ImportRow',N'P') IS NULL
 THROW 59703,N'Thiếu đối tượng MES Planning nền (migration 181/336).',1;

BEGIN TRY
BEGIN TRANSACTION;

/* Keep the existing plan aggregate/workflow. Source is explicit and defaults to IFS for every old file/row. */
IF COL_LENGTH(N'MES.FVN_ProductionPlanLine',N'ProductPartSource') IS NULL
    ALTER TABLE MES.FVN_ProductionPlanLine ADD ProductPartSource varchar(8) NOT NULL
        CONSTRAINT DF_FVN_ProductionPlanLine_ProductPartSource DEFAULT('IFS') WITH VALUES;
/* Match the existing MES policy: TRACKED MAKE remains a WIP demand leaf; only VIRTUAL explodes. */
IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_ManualPart_Tracking')
    ALTER TABLE MES.FVN_ManualPart DROP CONSTRAINT CK_FVN_ManualPart_Tracking;
ALTER TABLE MES.FVN_ManualPart WITH CHECK ADD CONSTRAINT CK_FVN_ManualPart_Tracking
    CHECK(TrackingMode IN('TRACKED','NO_TRACK','VIRTUAL'));
IF EXISTS(SELECT 1 FROM MES.FVN_ManualPart WHERE (TrackingMode='VIRTUAL' AND SupplyMode<>'MAKE') OR (TrackingMode='NO_TRACK' AND SupplyMode<>'BUY'))
    THROW 59735,N'Có Manual Part hiện hữu không khớp TrackingMode/SupplyMode; cần rà soát trước khi áp migration 337.',1;
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_ManualPart_TrackingSupply')
    ALTER TABLE MES.FVN_ManualPart WITH CHECK ADD CONSTRAINT CK_FVN_ManualPart_TrackingSupply
        CHECK((TrackingMode<>'VIRTUAL' OR SupplyMode='MAKE') AND (TrackingMode<>'NO_TRACK' OR SupplyMode='BUY'));

IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_ProductionPlanLine_ProductPartSource')
    /* EXEC: the column is added by this same batch, so a direct reference fails to compile (Msg 207). */
    EXEC(N'ALTER TABLE MES.FVN_ProductionPlanLine WITH CHECK ADD CONSTRAINT CK_FVN_ProductionPlanLine_ProductPartSource
        CHECK(ProductPartSource IN(''IFS'',''MANUAL''));');

/* The legacy plan-line FK only accepts IFS items. Replace it with a source-aware guard:
   IFS rows must still resolve to IFS master; MANUAL rows must resolve to PCTP Manual Part. */
IF EXISTS(SELECT 1 FROM sys.foreign_keys
          WHERE name=N'FK_MES_PlanLine_Part'
            AND parent_object_id=OBJECT_ID(N'MES.FVN_ProductionPlanLine'))
    ALTER TABLE MES.FVN_ProductionPlanLine DROP CONSTRAINT FK_MES_PlanLine_Part;
IF OBJECT_ID(N'MES.tr_FVN_ProductionPlanLine_PartSourceGuard',N'TR') IS NULL
EXEC(N'
CREATE TRIGGER MES.tr_FVN_ProductionPlanLine_PartSourceGuard
ON MES.FVN_ProductionPlanLine
AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        WHERE i.ProductPartSource=''IFS''
          AND (NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart p
                          WHERE p.SiteCode=i.SiteCode AND p.PartNo=i.ProductPartNo AND p.UnitMeas=i.UomCode)
               OR NOT EXISTS(SELECT 1 FROM MES.FVN_IfsInventoryPart p
                             WHERE p.SiteCode=i.SiteCode AND p.PartNo=i.ProductPartNo))
    )
        THROW 59716,N''Plan IFS phải tham chiếu Part/UOM đang tồn tại trong IFS Inventory Part.'',1;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        WHERE i.ProductPartSource=''MANUAL''
          AND NOT EXISTS(SELECT 1 FROM MES.FVN_ManualPart p
                         WHERE p.SiteCode=i.SiteCode AND p.PartNo=i.ProductPartNo
                           AND p.UnitMeas=i.UomCode AND p.SupplyMode=''MAKE'' AND p.IsActive=1)
    )
        THROW 59717,N''Plan MANUAL phải tham chiếu Part MAKE nội bộ đang hoạt động và đúng UOM.'',1;
END');


/* Separate demand ledger: no FK to IFS.FVN_InventoryPart and no writes to IFS. */
IF OBJECT_ID(N'MES.FVN_ManualComponentDemandHeader',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ManualComponentDemandHeader
    (
        ManualComponentDemandId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ManualComponentDemandHeader PRIMARY KEY,
        ComponentDemandId bigint NOT NULL,
        ProductionPlanLineId bigint NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        ProductPartNo nvarchar(100) NOT NULL,
        PlannedQty decimal(19,6) NOT NULL,
        PlanDate date NOT NULL,
        RootManualBomRevisionId bigint NOT NULL,
        AlternateNo nvarchar(40) NOT NULL,
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ManualDemandHeader_Created DEFAULT(SYSUTCDATETIME()),
        CreatedBy nvarchar(100) NOT NULL,
        CONSTRAINT UQ_FVN_ManualDemandHeader_ComponentDemand UNIQUE(ComponentDemandId),
        CONSTRAINT UQ_FVN_ManualDemandHeader_PlanLine UNIQUE(ProductionPlanLineId),
        CONSTRAINT UQ_FVN_ManualDemandHeader_IdSite UNIQUE(ManualComponentDemandId,SiteCode),
        CONSTRAINT FK_FVN_ManualDemandHeader_Demand FOREIGN KEY(ComponentDemandId)
            REFERENCES MES.FVN_ComponentDemandHeader(ComponentDemandId),
        CONSTRAINT FK_FVN_ManualDemandHeader_PlanLine FOREIGN KEY(ProductionPlanLineId)
            REFERENCES MES.FVN_ProductionPlanLine(ProductionPlanLineId),
        CONSTRAINT FK_FVN_ManualDemandHeader_Product FOREIGN KEY(SiteCode,ProductPartNo)
            REFERENCES MES.FVN_ManualPart(SiteCode,PartNo),
        CONSTRAINT FK_FVN_ManualDemandHeader_RootBom FOREIGN KEY(RootManualBomRevisionId)
            REFERENCES MES.FVN_ManualBomRevision(ManualBomRevisionId),
        CONSTRAINT CK_FVN_ManualDemandHeader_Qty CHECK(PlannedQty>0)
    );
END;
IF OBJECT_ID(N'MES.FVN_ManualComponentDemandLine',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ManualComponentDemandLine
    (
        ManualComponentDemandLineId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ManualComponentDemandLine PRIMARY KEY,
        ManualComponentDemandId bigint NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        NodeNo int NOT NULL,
        ParentPartNo nvarchar(100) NOT NULL,
        VirtualParentPartNo nvarchar(100) NULL,
        ComponentPartNo nvarchar(100) NOT NULL,
        BomLevel int NOT NULL,
        QtyPerParent decimal(19,6) NOT NULL,
        RequiredQty decimal(19,6) NOT NULL,
        UomCode nvarchar(40) NOT NULL,
        SupplyMode varchar(8) NOT NULL,
        TrackingMode varchar(12) NOT NULL,
        OperationNo nvarchar(40) NULL,
        ManualBomRevisionId bigint NOT NULL,
        Disposition varchar(20) NOT NULL,
        PathText nvarchar(2000) NOT NULL,
        CONSTRAINT FK_FVN_ManualDemandLine_HeaderSite FOREIGN KEY(ManualComponentDemandId,SiteCode)
            REFERENCES MES.FVN_ManualComponentDemandHeader(ManualComponentDemandId,SiteCode),
        CONSTRAINT FK_FVN_ManualDemandLine_ParentPartSite FOREIGN KEY(SiteCode,ParentPartNo)
            REFERENCES MES.FVN_ManualPart(SiteCode,PartNo),
        CONSTRAINT FK_FVN_ManualDemandLine_PartSite FOREIGN KEY(SiteCode,ComponentPartNo)
            REFERENCES MES.FVN_ManualPart(SiteCode,PartNo),
        CONSTRAINT FK_FVN_ManualDemandLine_Bom FOREIGN KEY(ManualBomRevisionId)
            REFERENCES MES.FVN_ManualBomRevision(ManualBomRevisionId),
        CONSTRAINT UQ_FVN_ManualDemandLine_Node UNIQUE(ManualComponentDemandId,NodeNo),
        CONSTRAINT CK_FVN_ManualDemandLine_Values CHECK(BomLevel>0 AND QtyPerParent>0 AND RequiredQty>0),
        CONSTRAINT CK_FVN_ManualDemandLine_Supply CHECK(SupplyMode IN('MAKE','BUY')),
        CONSTRAINT CK_FVN_ManualDemandLine_Tracking CHECK(TrackingMode IN('TRACKED','NO_TRACK','VIRTUAL')),
        CONSTRAINT CK_FVN_ManualDemandLine_Disposition CHECK(Disposition IN('BUY_LEAF','MAKE_TRACKED','NO_TRACK_LEAF'))
    );
    CREATE INDEX IX_FVN_ManualDemandLine_Part ON MES.FVN_ManualComponentDemandLine(SiteCode,ComponentPartNo,ManualComponentDemandId)
        INCLUDE(RequiredQty,UomCode,SupplyMode,BomLevel);
END;
IF OBJECT_ID(N'MES.FVN_ManualComponentDemandExpansion',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ManualComponentDemandExpansion
    (
        ManualComponentDemandExpansionId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ManualComponentDemandExpansion PRIMARY KEY,
        ManualComponentDemandId bigint NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        NodeNo int NOT NULL,
        ParentNodeNo int NULL,
        BomLevel int NOT NULL,
        ParentPartNo nvarchar(100) NOT NULL,
        VirtualParentPartNo nvarchar(100) NULL,
        ComponentPartNo nvarchar(100) NOT NULL,
        OperationNo nvarchar(40) NULL,
        QtyPerParent decimal(19,6) NOT NULL,
        RequiredQty decimal(19,6) NOT NULL,
        TrackingMode varchar(12) NOT NULL,
        SupplyMode varchar(8) NOT NULL,
        Disposition varchar(20) NOT NULL,
        ManualBomRevisionId bigint NOT NULL,
        PathText nvarchar(2000) NOT NULL,
        CONSTRAINT FK_FVN_ManualDemandExpansion_HeaderSite FOREIGN KEY(ManualComponentDemandId,SiteCode)
            REFERENCES MES.FVN_ManualComponentDemandHeader(ManualComponentDemandId,SiteCode),
        CONSTRAINT FK_FVN_ManualDemandExpansion_ParentPart FOREIGN KEY(SiteCode,ParentPartNo)
            REFERENCES MES.FVN_ManualPart(SiteCode,PartNo),
        CONSTRAINT FK_FVN_ManualDemandExpansion_ComponentPart FOREIGN KEY(SiteCode,ComponentPartNo)
            REFERENCES MES.FVN_ManualPart(SiteCode,PartNo),
        CONSTRAINT FK_FVN_ManualDemandExpansion_Bom FOREIGN KEY(ManualBomRevisionId)
            REFERENCES MES.FVN_ManualBomRevision(ManualBomRevisionId),
        CONSTRAINT UQ_FVN_ManualDemandExpansion_Node UNIQUE(ManualComponentDemandId,NodeNo),
        CONSTRAINT CK_FVN_ManualDemandExpansion_Disposition CHECK(Disposition IN('BUY_LEAF','MAKE_TRACKED','VIRTUAL_EXPLODED','NO_TRACK_LEAF')),
        CONSTRAINT CK_FVN_ManualDemandExpansion_Level CHECK(BomLevel>0 AND QtyPerParent>0 AND RequiredQty>0)
    );
    CREATE INDEX IX_FVN_ManualDemandExpansion_Virtual ON MES.FVN_ManualComponentDemandExpansion(ManualComponentDemandId,VirtualParentPartNo)
        INCLUDE(ComponentPartNo,RequiredQty,OperationNo,Disposition);
END;

/* New import endpoint preserves the old IFS endpoint and accepts ProductPartSource=MANUAL explicitly. */
DECLARE @ImportDef nvarchar(max)=REPLACE(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionPlan_ImportRow')),CHAR(13),N'');
IF @ImportDef IS NULL THROW 59704,N'Không đọc được định nghĩa ProductionPlan_ImportRow.',1;
/* The source procedure may be CREATE or ALTER (migration 075 hardens it by ALTER). Normalize the header,
   then clone it under a new name so the existing IFS endpoint remains untouched. */
DECLARE @ImportProcPos int=PATINDEX(N'%PROC%',@ImportDef COLLATE Latin1_General_100_CI_AS);
IF @ImportProcPos=0 THROW 59705,N'Không nhận diện được header ImportRow.',1;
SET @ImportDef=STUFF(@ImportDef,1,@ImportProcPos-1,N'CREATE ');
DECLARE @ImportNamePos int=CHARINDEX(N'usp_FVN_ProductionPlan_ImportRow',@ImportDef);
IF @ImportNamePos=0 THROW 59706,N'Không tìm thấy tên ImportRow trong định nghĩa.',1;
SET @ImportDef=STUFF(@ImportDef,@ImportNamePos,LEN(N'usp_FVN_ProductionPlan_ImportRow'),
                     N'usp_FVN_ProductionPlan_ImportRowV2');
SET @ImportDef=REPLACE(@ImportDef,N'@CreatedBy nvarchar(100)',N'@CreatedBy nvarchar(100),@ProductPartSource varchar(8)=''IFS''');
SET @ImportDef=REPLACE(@ImportDef,
REPLACE(N'IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@ProductPartNo AND UnitMeas=@UomCode)
   THROW 53313,''Product part or UOM does not match the IFS site master.'',1;',CHAR(13),N''),
REPLACE(N'IF @ProductPartSource NOT IN(''IFS'',''MANUAL'') THROW 59710,''ProductPartSource must be IFS or MANUAL.'',1;
  IF @ProductPartSource=''IFS'' AND NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@ProductPartNo AND UnitMeas=@UomCode)
   THROW 53313,''Product part or UOM does not match the IFS site master.'',1;
  IF @ProductPartSource=''MANUAL'' AND NOT EXISTS(SELECT 1 FROM MES.FVN_ManualPart WHERE SiteCode=@SiteCode AND PartNo=@ProductPartNo AND UnitMeas=@UomCode AND SupplyMode=''MAKE'' AND IsActive=1)
   THROW 59711,''Manual product must be an active MAKE Part with matching UOM.'',1;',CHAR(13),N''));
SET @ImportDef=REPLACE(@ImportDef,
REPLACE(N'INSERT MES.FVN_ProductionPlanLine(ProductionPlanId,[LineNo],SiteCode,ProductPartNo,PlannedQty,UomCode,
    PlannedStartUtc,PlannedEndUtc,ShiftCode,ProductionLineCode,ProductionDate)
   VALUES(@PlanId,@LineNo,@SiteCode,@ProductPartNo,@PlannedQty,@UomCode,
    @PlannedStartUtc,@PlannedEndUtc,@ShiftCode,@ProductionLineCode,@PlanDate);',CHAR(13),N''),
REPLACE(N'INSERT MES.FVN_ProductionPlanLine(ProductionPlanId,[LineNo],SiteCode,ProductPartNo,PlannedQty,UomCode,
    PlannedStartUtc,PlannedEndUtc,ShiftCode,ProductionLineCode,ProductionDate,ProductPartSource)
   VALUES(@PlanId,@LineNo,@SiteCode,@ProductPartNo,@PlannedQty,@UomCode,
    @PlannedStartUtc,@PlannedEndUtc,@ShiftCode,@ProductionLineCode,@PlanDate,@ProductPartSource);',CHAR(13),N''));
IF CHARINDEX(N'@ProductPartSource',@ImportDef)=0
 OR CHARINDEX(N'ProductPartSource)',@ImportDef)=0
 THROW 59706,N'ImportRow V2 không được biến đổi đầy đủ; migration bị hủy an toàn.',1;
IF CHARINDEX(N'59711',@ImportDef)=0
    THROW 59707,N'ImportRow V2 chưa có validation Manual Part; migration bị hủy an toàn.',1;
EXEC(@ImportDef);

/* Protect approved Manual BOMs from being invalidated by later Part master edits. */
DECLARE @PartSaveDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ManualPart_Save'));
IF @PartSaveDef IS NULL THROW 59708,N'Không đọc được ManualPart_Save.',1;
SET @PartSaveDef=REPLACE(@PartSaveDef,N'@TrackingMode NOT IN(''TRACKED'',''NO_TRACK'')',
                                        N'@TrackingMode NOT IN(''TRACKED'',''NO_TRACK'',''VIRTUAL'')');
IF CHARINDEX(N'VIRTUAL',@PartSaveDef)=0 THROW 59726,N'Không thể mở rộng TrackingMode VIRTUAL trong ManualPart_Save.',1;
DECLARE @PartSaveGuard nvarchar(max)=N'
    IF EXISTS(SELECT 1 FROM MES.FVN_ManualPart old
              WHERE old.SiteCode=@SiteCode AND old.PartNo=@PartNo
                AND UPPER(LTRIM(RTRIM(old.UnitMeas)))<>UPPER(LTRIM(RTRIM(@UnitMeas)))
                AND (EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent c
                            JOIN MES.FVN_ManualBomRevision r ON r.ManualBomRevisionId=c.ManualBomRevisionId
                            WHERE c.SiteCode=@SiteCode AND c.ComponentPartNo=@PartNo AND r.BomStatus=''APPROVED'')
                     OR EXISTS(SELECT 1 FROM MES.FVN_ManualBomRevision r
                               WHERE r.SiteCode=@SiteCode AND r.ParentPartNo=@PartNo AND r.BomStatus=''APPROVED'')))
        THROW 59712,N''Không thể đổi UOM của Part đang được dùng trong BOM APPROVED.'',1;
    IF @TrackingMode=''VIRTUAL'' AND @SupplyMode<>''MAKE''
        THROW 59725,N''VIRTUAL Part phải có SupplyMode MAKE.'',1;
    IF @TrackingMode=''NO_TRACK'' AND @SupplyMode<>''BUY''
        THROW 59727,N''NO_TRACK Part phải có SupplyMode BUY.'',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ManualPart old
              WHERE old.SiteCode=@SiteCode AND old.PartNo=@PartNo AND old.SupplyMode<>@SupplyMode
                AND (EXISTS(SELECT 1 FROM MES.FVN_ManualBomRevision r
                            WHERE r.SiteCode=@SiteCode AND r.ParentPartNo=@PartNo AND r.BomStatus=''APPROVED'')
                     OR EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent c
                               JOIN MES.FVN_ManualBomRevision r ON r.ManualBomRevisionId=c.ManualBomRevisionId
                               WHERE c.SiteCode=@SiteCode AND c.ComponentPartNo=@PartNo AND r.BomStatus=''APPROVED'')))
        THROW 59730,N''Không thể đổi SupplyMode của Part đang được dùng trong BOM APPROVED.'',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ManualPart old
              WHERE old.SiteCode=@SiteCode AND old.PartNo=@PartNo AND old.TrackingMode<>@TrackingMode
                AND (EXISTS(SELECT 1 FROM MES.FVN_ManualBomRevision r
                            WHERE r.SiteCode=@SiteCode AND r.ParentPartNo=@PartNo AND r.BomStatus=''APPROVED'')
                     OR EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent c
                               JOIN MES.FVN_ManualBomRevision r ON r.ManualBomRevisionId=c.ManualBomRevisionId
                               WHERE c.SiteCode=@SiteCode AND c.ComponentPartNo=@PartNo AND r.BomStatus=''APPROVED'')
                     OR EXISTS(SELECT 1 FROM MES.FVN_ProductionPlanLine l
                               WHERE l.SiteCode=@SiteCode AND l.ProductPartNo=@PartNo AND l.ProductPartSource=''MANUAL'')))
        THROW 59731,N''Không thể đổi TrackingMode của Part đang được dùng trong BOM APPROVED hoặc kế hoạch MANUAL.'',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ManualPart old
              WHERE old.SiteCode=@SiteCode AND old.PartNo=@PartNo AND old.SupplyMode=''MAKE''
                AND @SupplyMode=''BUY''
                AND EXISTS(SELECT 1 FROM MES.FVN_ManualBomRevision r
                           WHERE r.SiteCode=@SiteCode AND r.ParentPartNo=@PartNo AND r.BomStatus=''APPROVED''))
        THROW 59713,N''Không thể đổi Part MAKE sang BUY khi còn BOM APPROVED.'',1;
';
SET @PartSaveDef=STUFF(@PartSaveDef,CHARINDEX(N'BEGIN',@PartSaveDef),0,@PartSaveGuard);
IF PATINDEX(N'%PROC%',@PartSaveDef COLLATE Latin1_General_100_CI_AS)=0
    THROW 59709,N'Không nhận diện được header usp_FVN_ManualPart_Save.',1;
SET @PartSaveDef=STUFF(@PartSaveDef,1,PATINDEX(N'%PROC%',@PartSaveDef COLLATE Latin1_General_100_CI_AS)-1,N'ALTER ');
EXEC(@PartSaveDef);

/* Root preview is only valid for a MAKE parent; a BUY Part cannot own a BOM. */
DECLARE @PreviewDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ManualBom_ExplodePreview'));
IF @PreviewDef IS NULL THROW 59714,N'Không đọc được Manual BOM preview.',1;
SET @PreviewDef=REPLACE(@PreviewDef,
N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_ManualPart WHERE SiteCode=@SiteCode AND PartNo=@ParentPartNo AND IsActive=1)',
N'IF NOT EXISTS(SELECT 1 FROM MES.FVN_ManualPart WHERE SiteCode=@SiteCode AND PartNo=@ParentPartNo AND IsActive=1 AND SupplyMode=''MAKE'')');
IF PATINDEX(N'%PROC%',@PreviewDef COLLATE Latin1_General_100_CI_AS)=0
    THROW 59715,N'Không nhận diện được header usp_FVN_ManualBom_ExplodePreview.',1;
SET @PreviewDef=STUFF(@PreviewDef,1,PATINDEX(N'%PROC%',@PreviewDef COLLATE Latin1_General_100_CI_AS)-1,N'ALTER ');
IF CHARINDEX(N'SupplyMode=''MAKE''',@PreviewDef)=0
    THROW 59715,N'Không thể tăng cường điều kiện Part gốc của preview.',1;
EXEC(@PreviewDef);

/* Approve only a BOM graph that can be completely exploded at its effective start date.
   This catches cycles, missing nested MAKE BOMs and depth overflow before the revision is approved. */
DECLARE @ApproveDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ManualBom_Approve'));
IF @ApproveDef IS NULL THROW 59718,N'Không đọc được thủ tục duyệt Manual BOM.',1;
DECLARE @ValidationCode nvarchar(max)=N'
    DECLARE @ManualBomValidation TABLE
    (
        BomLevel int, ParentPartNo nvarchar(100), ComponentPartNo nvarchar(100),
        Description nvarchar(500), PartKind varchar(16), SupplyMode varchar(8), TrackingMode varchar(12),
        QtyPerParent decimal(19,6), RequiredQty decimal(19,6), UomCode nvarchar(40),
        OperationNo nvarchar(40) NULL, ManualBomRevisionId bigint, PathText nvarchar(2000)
    );
    INSERT INTO @ManualBomValidation
    EXEC MES.usp_FVN_ManualBom_ExplodePreview
        @SiteCode=@Site,@ParentPartNo=@Parent,@AsOf=@From,@PlannedQty=1,@MaxDepth=10,@AlternateNo=@Alt;
';
DECLARE @CommitPos int=CHARINDEX(N'COMMIT;',@ApproveDef);
IF @CommitPos=0 THROW 59719,N'Không tìm thấy COMMIT trong thủ tục duyệt Manual BOM.',1;
SET @ApproveDef=STUFF(@ApproveDef,@CommitPos,0,@ValidationCode);
IF PATINDEX(N'%PROC%',@ApproveDef COLLATE Latin1_General_100_CI_AS)=0
    THROW 59720,N'Không nhận diện được header usp_FVN_ManualBom_Approve.',1;
SET @ApproveDef=STUFF(@ApproveDef,1,PATINDEX(N'%PROC%',@ApproveDef COLLATE Latin1_General_100_CI_AS)-1,N'ALTER ');
EXEC(@ApproveDef);

/* Generate immutable, multi-level MANUAL demand and a common plan-demand anchor.
   The common header intentionally stays OPEN: production-order release remains blocked until
   internal stock/LOT issue is implemented. */
EXEC(N'
CREATE PROCEDURE MES.usp_FVN_GenerateManualComponentDemand
    @ProductionPlanLineId bigint, @CreatedBy nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Site nvarchar(30),@Product nvarchar(100),@Qty decimal(19,6),@PlanDate date,
            @Source varchar(8),@Actor nvarchar(100),@RootRevisionId bigint,@RootCount int,
            @RevisionCode nvarchar(40),@DemandId bigint,@ManualDemandId bigint,@Level int=1,
            @Added int=1,@NodeNo int,@Part nvarchar(100),@Path nvarchar(2000),@RevisionId bigint,@Count int;
    SELECT @Site=l.SiteCode,@Product=l.ProductPartNo,@Qty=l.PlannedQty,
           @PlanDate=ISNULL(l.ProductionDate,p.PlanDate),@Source=l.ProductPartSource
    FROM MES.FVN_ProductionPlanLine l
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId=l.ProductionPlanId
    WHERE l.ProductionPlanLineId=@ProductionPlanLineId;
    IF @Site IS NULL THROW 59720,N''Không tìm thấy dòng kế hoạch sản xuất.'',1;
    IF ISNULL(@Source,''IFS'')<>''MANUAL'' THROW 59721,N''Dòng kế hoạch không dùng Part MANUAL.'',1;
    SET @Actor=NULLIF(LTRIM(RTRIM(@CreatedBy)),N'''');
    IF @Actor IS NULL THROW 59722,N''CreatedBy là bắt buộc.'',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ManualComponentDemandHeader WHERE ProductionPlanLineId=@ProductionPlanLineId)
    BEGIN
        SELECT @DemandId=ComponentDemandId,@ManualDemandId=ManualComponentDemandId
        FROM MES.FVN_ManualComponentDemandHeader WHERE ProductionPlanLineId=@ProductionPlanLineId;
        SELECT @DemandId AS ComponentDemandId,COUNT(*) AS ComponentCount
        FROM MES.FVN_ManualComponentDemandLine WHERE ManualComponentDemandId=@ManualDemandId;
        RETURN;
    END;
    IF EXISTS(SELECT 1 FROM MES.FVN_ComponentDemandHeader WHERE ProductionPlanLineId=@ProductionPlanLineId)
        THROW 59723,N''Dòng kế hoạch đã có demand khác nguồn; không thể tạo MANUAL demand.'',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ManualPart WHERE SiteCode=@Site AND PartNo=@Product
                  AND IsActive=1 AND SupplyMode=''MAKE'' AND UnitMeas=(SELECT UomCode FROM MES.FVN_ProductionPlanLine WHERE ProductionPlanLineId=@ProductionPlanLineId))
        THROW 59724,N''Thành phẩm MANUAL phải là Part MAKE đang hoạt động và đúng UOM.'',1;
    SELECT @RootCount=COUNT(*),@RootRevisionId=MIN(ManualBomRevisionId)
    FROM MES.FVN_ManualBomRevision
    WHERE SiteCode=@Site AND ParentPartNo=@Product AND AlternateNo=N''*'' AND BomStatus=''APPROVED''
      AND EffectiveFrom<=@PlanDate AND (EffectiveTo IS NULL OR EffectiveTo>=@PlanDate);
    IF @RootCount=0 THROW 59725,N''Không có BOM MANUAL Alternative * đã duyệt và hiệu lực cho thành phẩm.'',1;
    IF @RootCount>1 THROW 59726,N''Có nhiều BOM MANUAL hiệu lực cho thành phẩm; cần xử lý revision/alternative.'',1;
    SELECT @RevisionCode=RevisionCode FROM MES.FVN_ManualBomRevision WHERE ManualBomRevisionId=@RootRevisionId;

    BEGIN TRY
      BEGIN TRANSACTION;
      CREATE TABLE #Node
      (
        NodeNo int IDENTITY(1,1) NOT NULL PRIMARY KEY,
        ParentNodeNo int NULL, BomLevel int NOT NULL,ParentPartNo nvarchar(100) NOT NULL,VirtualParentPartNo nvarchar(100) NULL,ComponentPartNo nvarchar(100) NOT NULL,
        QtyPerParent decimal(19,6) NOT NULL,RequiredQty decimal(19,6) NOT NULL,UomCode nvarchar(40) NOT NULL,
        SupplyMode varchar(8) NOT NULL,TrackingMode varchar(12) NOT NULL,OperationNo nvarchar(40) NULL,
        ManualBomRevisionId bigint NOT NULL,PathText nvarchar(2000) NOT NULL
      );
      INSERT #Node(ParentNodeNo,BomLevel,ParentPartNo,VirtualParentPartNo,ComponentPartNo,QtyPerParent,RequiredQty,UomCode,SupplyMode,TrackingMode,
                   OperationNo,ManualBomRevisionId,PathText)
      SELECT NULL,1,@Product,NULL,c.ComponentPartNo,c.QtyPer,c.QtyPer*(1+c.ScrapFactor)*@Qty,c.UomCode,
             p.SupplyMode,p.TrackingMode,c.OperationNo,@RootRevisionId,
             CAST(N''|''+@Product+N''|''+c.ComponentPartNo+N''|'' AS nvarchar(2000))
      FROM MES.FVN_ManualBomComponent c
      JOIN MES.FVN_ManualPart p ON p.SiteCode=c.SiteCode AND p.PartNo=c.ComponentPartNo AND p.IsActive=1
      WHERE c.ManualBomRevisionId=@RootRevisionId
        AND UPPER(LTRIM(RTRIM(p.UnitMeas)))=UPPER(LTRIM(RTRIM(c.UomCode)));
      IF NOT EXISTS(SELECT 1 FROM #Node) THROW 59727,N''BOM gốc không có dòng linh kiện hợp lệ.'',1;
      IF EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent c
                LEFT JOIN MES.FVN_ManualPart p ON p.SiteCode=c.SiteCode AND p.PartNo=c.ComponentPartNo AND p.IsActive=1
                WHERE c.ManualBomRevisionId=@RootRevisionId AND (p.PartNo IS NULL OR UPPER(LTRIM(RTRIM(p.UnitMeas)))<>UPPER(LTRIM(RTRIM(c.UomCode)))))
        THROW 59728,N''BOM gốc có Part ngừng hoạt động hoặc UOM không khớp.'',1;

      WHILE @Added>0
      BEGIN
        IF @Level>=10 AND EXISTS(SELECT 1 FROM #Node WHERE BomLevel=@Level AND TrackingMode=''VIRTUAL'')
            THROW 59729,N''BOM MANUAL vượt quá 10 cấp.'',1;
        DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
          SELECT NodeNo,ComponentPartNo,PathText FROM #Node
          WHERE BomLevel=@Level AND TrackingMode=''VIRTUAL'' ORDER BY NodeNo;
        OPEN cur;
        FETCH NEXT FROM cur INTO @NodeNo,@Part,@Path;
        WHILE @@FETCH_STATUS=0
        BEGIN
          SELECT @Count=COUNT(*),@RevisionId=MIN(ManualBomRevisionId)
          FROM MES.FVN_ManualBomRevision
          WHERE SiteCode=@Site AND ParentPartNo=@Part AND AlternateNo=N''*'' AND BomStatus=''APPROVED''
            AND EffectiveFrom<=@PlanDate AND (EffectiveTo IS NULL OR EffectiveTo>=@PlanDate);
          IF @Count=0 THROW 59730,N''VIRTUAL Part không có BOM MANUAL Alternative * hiệu lực.'',1;
          IF @Count>1 THROW 59731,N''VIRTUAL Part có nhiều BOM MANUAL Alternative * hiệu lực.'',1;
          IF EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent c
                    WHERE c.ManualBomRevisionId=@RevisionId AND CHARINDEX(N''|''+c.ComponentPartNo+N''|'',@Path)>0)
              THROW 59732,N''Phát hiện BOM MANUAL vòng lặp.'',1;
          IF EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent c
                    LEFT JOIN MES.FVN_ManualPart p ON p.SiteCode=c.SiteCode AND p.PartNo=c.ComponentPartNo AND p.IsActive=1
                    WHERE c.ManualBomRevisionId=@RevisionId AND (p.PartNo IS NULL OR UPPER(LTRIM(RTRIM(p.UnitMeas)))<>UPPER(LTRIM(RTRIM(c.UomCode)))))
              THROW 59733,N''BOM bán thành phẩm có Part ngừng hoạt động hoặc UOM không khớp.'',1;
          INSERT #Node(ParentNodeNo,BomLevel,ParentPartNo,VirtualParentPartNo,ComponentPartNo,QtyPerParent,RequiredQty,UomCode,SupplyMode,TrackingMode,
                       OperationNo,ManualBomRevisionId,PathText)
          SELECT @NodeNo,@Level+1,@Part,@Part,c.ComponentPartNo,c.QtyPer,n.RequiredQty*c.QtyPer*(1+c.ScrapFactor),c.UomCode,
                 p.SupplyMode,p.TrackingMode,c.OperationNo,@RevisionId,
                 CAST(@Path+c.ComponentPartNo+N''|'' AS nvarchar(2000))
          FROM MES.FVN_ManualBomComponent c
          JOIN MES.FVN_ManualPart p ON p.SiteCode=c.SiteCode AND p.PartNo=c.ComponentPartNo AND p.IsActive=1
          JOIN #Node n ON n.NodeNo=@NodeNo
          WHERE c.ManualBomRevisionId=@RevisionId;
          FETCH NEXT FROM cur INTO @NodeNo,@Part,@Path;
        END;
        CLOSE cur; DEALLOCATE cur;
        SELECT @Added=COUNT(*) FROM #Node WHERE BomLevel=@Level+1;
        SET @Level=@Level+1;
      END;

      INSERT MES.FVN_ComponentDemandHeader(SiteCode,ProductionPlanLineId,ProductPartNo,PlannedQty,
                                           BomEngChgLevel,BomTypeDb,AlternativeNo,CreatedBy)
      VALUES(@Site,@ProductionPlanLineId,@Product,@Qty,LEFT(@RevisionCode,24),N''MANUAL'',N''*'',@Actor);
      SET @DemandId=SCOPE_IDENTITY();
      INSERT MES.FVN_ManualComponentDemandHeader(ComponentDemandId,ProductionPlanLineId,SiteCode,ProductPartNo,
                                                  PlannedQty,PlanDate,RootManualBomRevisionId,AlternateNo,CreatedBy)
      VALUES(@DemandId,@ProductionPlanLineId,@Site,@Product,@Qty,@PlanDate,@RootRevisionId,N''*'',@Actor);
      SET @ManualDemandId=SCOPE_IDENTITY();
      INSERT MES.FVN_ManualComponentDemandExpansion(ManualComponentDemandId,SiteCode,NodeNo,ParentNodeNo,BomLevel,
          ParentPartNo,VirtualParentPartNo,ComponentPartNo,OperationNo,QtyPerParent,RequiredQty,TrackingMode,
          SupplyMode,Disposition,ManualBomRevisionId,PathText)
      SELECT @ManualDemandId,@Site,NodeNo,ParentNodeNo,BomLevel,ParentPartNo,VirtualParentPartNo,ComponentPartNo,
          OperationNo,QtyPerParent,RequiredQty,TrackingMode,SupplyMode,
          CASE WHEN TrackingMode=''NO_TRACK'' THEN ''NO_TRACK_LEAF''
               WHEN TrackingMode=''VIRTUAL'' THEN ''VIRTUAL_EXPLODED''
               WHEN SupplyMode=''MAKE'' THEN ''MAKE_TRACKED'' ELSE ''BUY_LEAF'' END,
          ManualBomRevisionId,PathText
      FROM #Node ORDER BY NodeNo;

      /* VIRTUAL parents are trace-only. TRACKED MAKE remains a WIP demand leaf and is planned separately. */
      INSERT MES.FVN_ManualComponentDemandLine(ManualComponentDemandId,SiteCode,NodeNo,ParentPartNo,VirtualParentPartNo,
          ComponentPartNo,BomLevel,QtyPerParent,RequiredQty,UomCode,SupplyMode,TrackingMode,OperationNo,
          ManualBomRevisionId,Disposition,PathText)
      SELECT @ManualDemandId,@Site,NodeNo,ParentPartNo,VirtualParentPartNo,ComponentPartNo,BomLevel,QtyPerParent,
          RequiredQty,UomCode,SupplyMode,TrackingMode,OperationNo,ManualBomRevisionId,
          CASE WHEN TrackingMode=''NO_TRACK'' THEN ''NO_TRACK_LEAF''
               WHEN SupplyMode=''MAKE'' THEN ''MAKE_TRACKED'' ELSE ''BUY_LEAF'' END,
          PathText
      FROM #Node WHERE TrackingMode<>''VIRTUAL'' ORDER BY NodeNo;
      IF @@ROWCOUNT=0 THROW 59728,N''BOM không tạo ra demand leaf có thể mua hoặc theo dõi.'',1;
      /* OPEN is deliberate: no MANUAL stock balance or LOT issue adapter exists in this phase. */
      UPDATE MES.FVN_ComponentDemandHeader SET Status=''OPEN'' WHERE ComponentDemandId=@DemandId;
      COMMIT;
      SELECT @DemandId AS ComponentDemandId,COUNT(*) AS ComponentCount
      FROM MES.FVN_ManualComponentDemandLine WHERE ManualComponentDemandId=@ManualDemandId;
    END TRY
    BEGIN CATCH
      IF XACT_STATE()<>0 ROLLBACK;
      THROW;
    END CATCH;
END');

DECLARE @V2Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_GenerateComponentDemandV2'));
IF @V2Def IS NULL THROW 59740,N'Không đọc được demand generator V2.',1;
DECLARE @Inject nvarchar(max)=N'
    DECLARE @ProductPartSource varchar(8);
    SELECT @ProductPartSource=ISNULL(ProductPartSource,''IFS'')
    FROM MES.FVN_ProductionPlanLine WHERE ProductionPlanLineId=@ProductionPlanLineId;
    IF @ProductPartSource=''MANUAL''
    BEGIN
        EXEC MES.usp_FVN_GenerateManualComponentDemand
            @ProductionPlanLineId=@ProductionPlanLineId,@CreatedBy=@CreatedBy;
        RETURN;
    END;
';
SET @V2Def=STUFF(@V2Def,CHARINDEX(N'BEGIN',@V2Def),0,@Inject);
IF PATINDEX(N'%PROC%',@V2Def COLLATE Latin1_General_100_CI_AS)=0
    THROW 59741,N'Không nhận diện được header usp_FVN_GenerateComponentDemandV2.',1;
SET @V2Def=STUFF(@V2Def,1,PATINDEX(N'%PROC%',@V2Def COLLATE Latin1_General_100_CI_AS)-1,N'ALTER ');
EXEC(@V2Def);

/* FIRM generates demand BEFORE the status transition, so it cannot call V2 (V2 throws 53813 until the plan is FIRM).
   IFS lines keep the base generator; only MANUAL lines are routed to the manual generator. */
DECLARE @FirmDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionPlan_Firm'));
IF @FirmDef IS NULL THROW 59742,N'Không đọc được thủ tục FIRM kế hoạch.',1;
IF CHARINDEX(N'EXEC MES.usp_FVN_GenerateComponentDemand',@FirmDef)=0
    THROW 59743,N'Không tìm thấy lời gọi demand generator trong FIRM wrapper.',1;
SET @FirmDef=REPLACE(@FirmDef,N'EXEC MES.usp_FVN_GenerateComponentDemand',
    N'IF EXISTS(SELECT 1 FROM MES.FVN_ProductionPlanLine WHERE ProductionPlanLineId=@LineId AND ProductPartSource=''MANUAL'')
                        EXEC MES.usp_FVN_GenerateManualComponentDemand @ProductionPlanLineId=@LineId,@CreatedBy=@ActorCode;
                    ELSE
                        EXEC MES.usp_FVN_GenerateComponentDemand');
IF PATINDEX(N'%PROC%',@FirmDef COLLATE Latin1_General_100_CI_AS)=0
    THROW 59742,N'Không nhận diện được header usp_FVN_ProductionPlan_Firm.',1;
SET @FirmDef=STUFF(@FirmDef,1,PATINDEX(N'%PROC%',@FirmDef COLLATE Latin1_General_100_CI_AS)-1,N'ALTER ');
EXEC(@FirmDef);

/* Production-order creation is still IFS-backed (order and material tables retain IFS Part FKs).
   Fail with a clear business error before the legacy IFS BOM/routing reads. */
DECLARE @OrderCreateDef nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOrder_CreateFromPlan'));
IF @OrderCreateDef IS NULL THROW 59721,N'Không đọc được thủ tục tạo lệnh sản xuất.',1;
DECLARE @OrderGuard nvarchar(max)=N'
    DECLARE @PlanProductSource varchar(8);
    SELECT @PlanProductSource=ProductPartSource
    FROM MES.FVN_ProductionPlanLine
    WHERE ProductionPlanLineId=@ProductionPlanLineId;
    IF @PlanProductSource=''MANUAL''
        THROW 59722,N''Chưa thể tạo lệnh sản xuất cho Part MANUAL: cần hoàn thiện tồn kho nội bộ, cấp phát WIP, LOT và genealogy trước.'',1;
';
SET @OrderCreateDef=STUFF(@OrderCreateDef,CHARINDEX(N'BEGIN',@OrderCreateDef),0,@OrderGuard);
DECLARE @OrderProcPos int=PATINDEX(N'%PROC%',@OrderCreateDef COLLATE Latin1_General_100_CI_AS);
IF @OrderProcPos=0 THROW 59723,N'Không nhận diện được header CreateFromPlan.',1;
SET @OrderCreateDef=STUFF(@OrderCreateDef,1,@OrderProcPos-1,N'ALTER ');
EXEC(@OrderCreateDef);

IF OBJECT_ID(N'MES.tr_FVN_ProductionOrder_BlockManualPart',N'TR') IS NULL
EXEC(N'
CREATE TRIGGER MES.tr_FVN_ProductionOrder_BlockManualPart
ON MES.FVN_ProductionOrder
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_ProductionPlanLine l ON l.ProductionPlanLineId=i.ProductionPlanLineId
        WHERE l.ProductPartSource=''MANUAL''
    )
        THROW 59724,N''Không cho phép tạo ProductionOrder IFS cho dòng kế hoạch MANUAL.'',1;
END');

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('337A',N'MANUAL Part/BOM production-plan import and separate multi-level demand snapshot');

COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK;
    THROW;
END CATCH;
