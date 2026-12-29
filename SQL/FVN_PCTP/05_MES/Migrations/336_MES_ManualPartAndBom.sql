/*
 Migration 336: IFS-independent internal Part master + manually maintained multi-level BOM.
 Scope: authoring, approval and recursive preview only. It deliberately does NOT alter IFS snapshots,
 existing IFS demand generation, inventory posting, production orders, labels or genealogy.
 Planning/inventory integration is a later, separately guarded migration.
 SQL Server 2016 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;

IF DB_NAME()<>N'FVN_PCTP'
    THROW 59600,N'Migration 336 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 59601,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='335A')
    THROW 59602,N'Cần migration 335A trước migration 336.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='336')
    RETURN;

BEGIN TRY
BEGIN TRANSACTION;

/* 1. Internal item master. No FK or write path to IFS. */
IF OBJECT_ID(N'MES.FVN_ManualPart',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ManualPart
    (
        SiteCode nvarchar(30) NOT NULL,
        PartNo nvarchar(100) NOT NULL,
        Description nvarchar(500) NOT NULL,
        UnitMeas nvarchar(40) NOT NULL,
        PartKind varchar(16) NOT NULL,
        SupplyMode varchar(8) NOT NULL,
        TrackingMode varchar(12) NOT NULL CONSTRAINT DF_FVN_ManualPart_Tracking DEFAULT('TRACKED'),
        IsActive bit NOT NULL CONSTRAINT DF_FVN_ManualPart_Active DEFAULT(1),
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ManualPart_Created DEFAULT(SYSUTCDATETIME()),
        CreatedBy nvarchar(100) NOT NULL,
        ModifiedAtUtc datetime2(3) NULL,
        ModifiedBy nvarchar(100) NULL,
        RowVer rowversion NOT NULL,
        CONSTRAINT PK_FVN_ManualPart PRIMARY KEY(SiteCode,PartNo),
        CONSTRAINT CK_FVN_ManualPart_Kind CHECK(PartKind IN('FG','SFG','RAW','OTHER')),
        CONSTRAINT CK_FVN_ManualPart_Supply CHECK(SupplyMode IN('MAKE','BUY')),
        CONSTRAINT CK_FVN_ManualPart_Tracking CHECK(TrackingMode IN('TRACKED','NO_TRACK'))
    );
END;

IF OBJECT_ID(N'MES.FVN_ManualBomRevision',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ManualBomRevision
    (
        ManualBomRevisionId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ManualBomRevision PRIMARY KEY,
        SiteCode nvarchar(30) NOT NULL,
        ParentPartNo nvarchar(100) NOT NULL,
        RevisionCode nvarchar(40) NOT NULL,
        AlternateNo nvarchar(40) NOT NULL CONSTRAINT DF_FVN_ManualBomRevision_Alt DEFAULT(N'*'),
        BomStatus varchar(16) NOT NULL CONSTRAINT DF_FVN_ManualBomRevision_Status DEFAULT('DRAFT'),
        EffectiveFrom date NOT NULL,
        EffectiveTo date NULL,
        SourceKind varchar(12) NOT NULL CONSTRAINT DF_FVN_ManualBomRevision_Source DEFAULT('MANUAL'),
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ManualBomRevision_Created DEFAULT(SYSUTCDATETIME()),
        CreatedBy nvarchar(100) NOT NULL,
        ApprovedAtUtc datetime2(3) NULL,
        ApprovedBy nvarchar(100) NULL,
        RowVer rowversion NOT NULL,
        CONSTRAINT UQ_FVN_ManualBomRevision_Business UNIQUE(SiteCode,ParentPartNo,RevisionCode,AlternateNo),
        CONSTRAINT FK_FVN_ManualBomRevision_Parent FOREIGN KEY(SiteCode,ParentPartNo)
            REFERENCES MES.FVN_ManualPart(SiteCode,PartNo),
        CONSTRAINT CK_FVN_ManualBomRevision_Status CHECK(BomStatus IN('DRAFT','APPROVED','RETIRED')),
        CONSTRAINT CK_FVN_ManualBomRevision_Source CHECK(SourceKind='MANUAL'),
        CONSTRAINT CK_FVN_ManualBomRevision_Dates CHECK(EffectiveTo IS NULL OR EffectiveTo>=EffectiveFrom)
    );
END;

IF OBJECT_ID(N'MES.FVN_ManualBomComponent',N'U') IS NULL
BEGIN
    CREATE TABLE MES.FVN_ManualBomComponent
    (
        ManualBomComponentId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_ManualBomComponent PRIMARY KEY,
        ManualBomRevisionId bigint NOT NULL,
        SiteCode nvarchar(30) NOT NULL,
        [LineNo] int NOT NULL,
        ComponentPartNo nvarchar(100) NOT NULL,
        QtyPer decimal(19,6) NOT NULL,
        UomCode nvarchar(40) NOT NULL,
        OperationNo nvarchar(40) NULL,
        ScrapFactor decimal(9,6) NOT NULL CONSTRAINT DF_FVN_ManualBomComponent_Scrap DEFAULT(0),
        CreatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_ManualBomComponent_Created DEFAULT(SYSUTCDATETIME()),
        CONSTRAINT FK_FVN_ManualBomComponent_Revision FOREIGN KEY(ManualBomRevisionId)
            REFERENCES MES.FVN_ManualBomRevision(ManualBomRevisionId),
        CONSTRAINT FK_FVN_ManualBomComponent_Part FOREIGN KEY(SiteCode,ComponentPartNo)
            REFERENCES MES.FVN_ManualPart(SiteCode,PartNo),
        CONSTRAINT UQ_FVN_ManualBomComponent_Line UNIQUE(ManualBomRevisionId,[LineNo]),
        CONSTRAINT CK_FVN_ManualBomComponent_Line CHECK([LineNo]>0),
        CONSTRAINT CK_FVN_ManualBomComponent_Qty CHECK(QtyPer>0),
        CONSTRAINT CK_FVN_ManualBomComponent_Scrap CHECK(ScrapFactor>=0)
    );
    CREATE INDEX IX_FVN_ManualBomComponent_Child
        ON MES.FVN_ManualBomComponent(SiteCode,ComponentPartNo)
        INCLUDE(ManualBomRevisionId,QtyPer,UomCode);
END;

/* 2. Controlled Part upsert. This creates only PCTP-owned identities. */
EXEC(N'
CREATE PROCEDURE MES.usp_FVN_ManualPart_Save
    @SiteCode nvarchar(30), @PartNo nvarchar(100), @Description nvarchar(500),
    @UnitMeas nvarchar(40), @PartKind varchar(16), @SupplyMode varchar(8),
    @TrackingMode varchar(12), @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SELECT @SiteCode=NULLIF(LTRIM(RTRIM(@SiteCode)),N''''),
           @PartNo=NULLIF(LTRIM(RTRIM(@PartNo)),N''''),
           @Description=NULLIF(LTRIM(RTRIM(@Description)),N''''),
           @UnitMeas=NULLIF(LTRIM(RTRIM(@UnitMeas)),N''''),
           @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'''');
    IF @SiteCode IS NULL OR @PartNo IS NULL OR @Description IS NULL OR @UnitMeas IS NULL OR @ActorCode IS NULL
        THROW 59610,N''Site, Part, Description, UOM và Actor là bắt buộc.'',1;
    IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1)
        THROW 59612,N''Site chưa được đăng ký hoặc đang ngừng hoạt động trong PCTP.'',1;
    IF @PartKind IS NULL OR @PartKind NOT IN(''FG'',''SFG'',''RAW'',''OTHER'') OR @SupplyMode IS NULL OR @SupplyMode NOT IN(''MAKE'',''BUY'')
       OR @TrackingMode IS NULL OR @TrackingMode NOT IN(''TRACKED'',''NO_TRACK'')
        THROW 59611,N''PartKind, SupplyMode hoặc TrackingMode không hợp lệ.'',1;
    BEGIN TRANSACTION;
    IF EXISTS(SELECT 1 FROM MES.FVN_ManualPart WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
        UPDATE MES.FVN_ManualPart
           SET Description=@Description,UnitMeas=@UnitMeas,PartKind=@PartKind,
               SupplyMode=@SupplyMode,TrackingMode=@TrackingMode,IsActive=1,
               ModifiedAtUtc=SYSUTCDATETIME(),ModifiedBy=@ActorCode
         WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
    ELSE
        INSERT MES.FVN_ManualPart(SiteCode,PartNo,Description,UnitMeas,PartKind,SupplyMode,TrackingMode,CreatedBy)
        VALUES(@SiteCode,@PartNo,@Description,@UnitMeas,@PartKind,@SupplyMode,@TrackingMode,@ActorCode);
    COMMIT;
    SELECT SiteCode,PartNo,Description,UnitMeas,PartKind,SupplyMode,TrackingMode,IsActive
    FROM MES.FVN_ManualPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
END');

/* 3. Save/replace a DRAFT revision and its lines atomically. JSON is a typed input contract. */
EXEC(N'
CREATE PROCEDURE MES.usp_FVN_ManualBom_SaveDraft
    @SiteCode nvarchar(30), @ParentPartNo nvarchar(100), @RevisionCode nvarchar(40),
    @AlternateNo nvarchar(40)=N''*'', @EffectiveFrom date, @EffectiveTo date=NULL,
    @LinesJson nvarchar(max), @ActorCode nvarchar(100), @ManualBomRevisionId bigint OUTPUT
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    SET @ManualBomRevisionId=NULL;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)),N'''') IS NULL OR NULLIF(LTRIM(RTRIM(@ParentPartNo)),N'''') IS NULL
       OR NULLIF(LTRIM(RTRIM(@RevisionCode)),N'''') IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL
       OR @EffectiveFrom IS NULL OR (@EffectiveTo IS NOT NULL AND @EffectiveTo<@EffectiveFrom)
       OR ISJSON(@LinesJson)<>1
        THROW 59620,N''Thông tin BOM hoặc JSON dòng BOM không hợp lệ.'',1;
    CREATE TABLE #Line([LineNo] int NOT NULL PRIMARY KEY,ComponentPartNo nvarchar(100) NOT NULL,
                       QtyPer decimal(19,6) NOT NULL,UomCode nvarchar(40) NOT NULL,
                       OperationNo nvarchar(40) NULL,ScrapFactor decimal(9,6) NOT NULL);
    INSERT #Line([LineNo],ComponentPartNo,QtyPer,UomCode,OperationNo,ScrapFactor)
    SELECT [LineNo],ComponentPartNo,QtyPer,UomCode,OperationNo,ISNULL(ScrapFactor,0)
    FROM OPENJSON(@LinesJson)
    WITH([LineNo] int ''$.[lineNo]'',ComponentPartNo nvarchar(100) ''$.componentPartNo'',
         QtyPer decimal(19,6) ''$.qtyPer'',UomCode nvarchar(40) ''$.uomCode'',
         OperationNo nvarchar(40) ''$.operationNo'',ScrapFactor decimal(9,6) ''$.scrapFactor'');
    IF NOT EXISTS(SELECT 1 FROM #Line) THROW 59621,N''BOM phải có ít nhất một dòng.'',1;
    IF EXISTS(SELECT 1 FROM #Line WHERE [LineNo]<=0 OR NULLIF(LTRIM(RTRIM(ComponentPartNo)),N'''') IS NULL
              OR QtyPer<=0 OR NULLIF(LTRIM(RTRIM(UomCode)),N'''') IS NULL OR ScrapFactor<0)
        THROW 59622,N''Dòng BOM có [LineNo], Part, Qty, UOM hoặc ScrapFactor không hợp lệ.'',1;
    BEGIN TRY
      BEGIN TRANSACTION;
      IF NOT EXISTS(SELECT 1 FROM MES.FVN_ManualPart WITH(UPDLOCK,HOLDLOCK)
                    WHERE SiteCode=@SiteCode AND PartNo=@ParentPartNo AND IsActive=1 AND SupplyMode=''MAKE'')
          THROW 59623,N''Part cha phải tồn tại, đang hoạt động và có SupplyMode MAKE trong Manual Part master.'',1;
      IF EXISTS(SELECT 1 FROM #Line l LEFT JOIN MES.FVN_ManualPart p
                ON p.SiteCode=@SiteCode AND p.PartNo=l.ComponentPartNo AND p.IsActive=1
                WHERE p.PartNo IS NULL OR UPPER(LTRIM(RTRIM(p.UnitMeas)))<>UPPER(LTRIM(RTRIM(l.UomCode))))
          THROW 59624,N''Linh kiện phải tồn tại, đang hoạt động trong cùng Site và UOM dòng BOM phải trùng UOM cơ sở của Part.'',1;
      SELECT @ManualBomRevisionId=ManualBomRevisionId
      FROM MES.FVN_ManualBomRevision WITH(UPDLOCK,HOLDLOCK)
      WHERE SiteCode=@SiteCode AND ParentPartNo=@ParentPartNo AND RevisionCode=@RevisionCode
        AND AlternateNo=ISNULL(@AlternateNo,N''*'');
      IF @ManualBomRevisionId IS NULL
      BEGIN
        INSERT MES.FVN_ManualBomRevision(SiteCode,ParentPartNo,RevisionCode,AlternateNo,EffectiveFrom,EffectiveTo,CreatedBy)
        VALUES(@SiteCode,@ParentPartNo,@RevisionCode,ISNULL(@AlternateNo,N''*''),@EffectiveFrom,@EffectiveTo,@ActorCode);
        SET @ManualBomRevisionId=SCOPE_IDENTITY();
      END
      ELSE
      BEGIN
        IF EXISTS(SELECT 1 FROM MES.FVN_ManualBomRevision WHERE ManualBomRevisionId=@ManualBomRevisionId AND BomStatus<>''DRAFT'')
            THROW 59625,N''Chỉ được sửa BOM ở trạng thái DRAFT.'',1;
        UPDATE MES.FVN_ManualBomRevision SET EffectiveFrom=@EffectiveFrom,EffectiveTo=@EffectiveTo
        WHERE ManualBomRevisionId=@ManualBomRevisionId;
        DELETE MES.FVN_ManualBomComponent WHERE ManualBomRevisionId=@ManualBomRevisionId;
      END;
      INSERT MES.FVN_ManualBomComponent(ManualBomRevisionId,SiteCode,[LineNo],ComponentPartNo,QtyPer,UomCode,OperationNo,ScrapFactor)
      SELECT @ManualBomRevisionId,@SiteCode,[LineNo],ComponentPartNo,QtyPer,UomCode,OperationNo,ScrapFactor FROM #Line;
      COMMIT;
      SELECT @ManualBomRevisionId AS ManualBomRevisionId;
    END TRY
    BEGIN CATCH
      IF XACT_STATE()<>0 ROLLBACK;
      THROW;
    END CATCH;
END');

/* 4. Approve only a complete revision; prevent overlapping approved alternatives for same parent. */
EXEC(N'
CREATE PROCEDURE MES.usp_FVN_ManualBom_Approve
    @ManualBomRevisionId bigint, @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    DECLARE @Site nvarchar(30),@Parent nvarchar(100),@Alt nvarchar(40),@From date,@To date;
    SELECT @Site=SiteCode,@Parent=ParentPartNo,@Alt=AlternateNo,@From=EffectiveFrom,@To=EffectiveTo
    FROM MES.FVN_ManualBomRevision WITH(UPDLOCK,HOLDLOCK)
    WHERE ManualBomRevisionId=@ManualBomRevisionId AND BomStatus=''DRAFT'';
    IF @Site IS NULL THROW 59630,N''Không tìm thấy BOM DRAFT để duyệt.'',1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'''') IS NULL THROW 59631,N''ActorCode là bắt buộc.'',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent WHERE ManualBomRevisionId=@ManualBomRevisionId)
        THROW 59632,N''Không thể duyệt BOM không có dòng.'',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ManualPart WHERE SiteCode=@Site AND PartNo=@Parent AND IsActive=1 AND SupplyMode=''MAKE'')
        THROW 59635,N''Part cha đã ngừng hoạt động hoặc không còn là MAKE; không thể duyệt BOM.'',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent c JOIN MES.FVN_ManualPart p
              ON p.SiteCode=c.SiteCode AND p.PartNo=c.ComponentPartNo
              WHERE c.ManualBomRevisionId=@ManualBomRevisionId AND (p.IsActive=0 OR UPPER(LTRIM(RTRIM(p.UnitMeas)))<>UPPER(LTRIM(RTRIM(c.UomCode)))))
        THROW 59636,N''Có Part linh kiện đã ngừng hoạt động hoặc UOM không còn khớp; không thể duyệt BOM.'',1;
    BEGIN TRY
      BEGIN TRANSACTION;
      DECLARE @LockResult int,@LockResource nvarchar(255);
      SET @LockResource=CONCAT(N''ManualBomApprove|'',@Site,N''|'',@Parent,N''|'',@Alt);
      EXEC @LockResult=sys.sp_getapplock @Resource=@LockResource,
           @LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
      IF @LockResult<0 THROW 59634,N''Không thể khóa phạm vi duyệt BOM; hãy thử lại.'',1;
    IF EXISTS
    (
      SELECT 1 FROM MES.FVN_ManualBomRevision r
      WHERE r.SiteCode=@Site AND r.ParentPartNo=@Parent AND r.AlternateNo=@Alt
        AND r.BomStatus=''APPROVED'' AND r.ManualBomRevisionId<>@ManualBomRevisionId
        AND r.EffectiveFrom<=ISNULL(@To,CONVERT(date,''99991231''))
        AND ISNULL(r.EffectiveTo,CONVERT(date,''99991231''))>=@From
    )
        THROW 59633,N''Khoảng hiệu lực bị chồng lấn với BOM APPROVED khác cùng Alternative.'',1;
    UPDATE MES.FVN_ManualBomRevision
       SET BomStatus=''APPROVED'',ApprovedAtUtc=SYSUTCDATETIME(),ApprovedBy=@ActorCode
     WHERE ManualBomRevisionId=@ManualBomRevisionId AND BomStatus=''DRAFT'';
      COMMIT;
      SELECT ManualBomRevisionId,BomStatus,ApprovedAtUtc,ApprovedBy
      FROM MES.FVN_ManualBomRevision WHERE ManualBomRevisionId=@ManualBomRevisionId;
    END TRY
    BEGIN CATCH
      IF XACT_STATE()<>0 ROLLBACK;
      THROW;
    END CATCH;
END');

/* 5. Recursive explosion preview. MAKE subassemblies with their own approved BOM are expanded;
      BUY components remain purchase leaves. The result is read-only and is not a demand posting. */
EXEC(N'
CREATE PROCEDURE MES.usp_FVN_ManualBom_ExplodePreview
    @SiteCode nvarchar(30), @ParentPartNo nvarchar(100), @AsOf date,
    @PlannedQty decimal(19,6), @MaxDepth int=10, @AlternateNo nvarchar(40)=N''*''
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PlannedQty<=0 OR @MaxDepth<1 OR @MaxDepth>20 OR @AsOf IS NULL
        THROW 59640,N''Ngày, số lượng hoặc MaxDepth không hợp lệ.'',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_ManualPart WHERE SiteCode=@SiteCode AND PartNo=@ParentPartNo AND IsActive=1)
        THROW 59641,N''Part gốc không tồn tại trong Manual Part master.'',1;
    DECLARE @RootRevisionId bigint,@RootCount int;
    SELECT @RootCount=COUNT(*),@RootRevisionId=MIN(ManualBomRevisionId)
    FROM MES.FVN_ManualBomRevision
    WHERE SiteCode=@SiteCode AND ParentPartNo=@ParentPartNo AND BomStatus=''APPROVED''
      AND AlternateNo=@AlternateNo AND EffectiveFrom<=@AsOf AND (EffectiveTo IS NULL OR EffectiveTo>=@AsOf);
    IF @RootCount=0 THROW 59642,N''Không có BOM MANUAL APPROVED hiệu lực cho Part gốc/ngày đã chọn.'',1;
    IF @RootCount>1 THROW 59643,N''Có nhiều BOM MANUAL hiệu lực cho Part gốc; cần chọn Alternative/Revision.'',1;

    CREATE TABLE #Node
    (
      NodeNo int IDENTITY(1,1) NOT NULL PRIMARY KEY,
      BomLevel int NOT NULL, ParentPartNo nvarchar(100) NOT NULL, ComponentPartNo nvarchar(100) NOT NULL,
      QtyPerParent decimal(19,6) NOT NULL, RequiredQty decimal(19,6) NOT NULL,
      UomCode nvarchar(40) NOT NULL, SupplyMode varchar(8) NOT NULL, TrackingMode varchar(12) NOT NULL,
      OperationNo nvarchar(40) NULL, ManualBomRevisionId bigint NOT NULL,
      PathText nvarchar(2000) NOT NULL
    );
    INSERT #Node(BomLevel,ParentPartNo,ComponentPartNo,QtyPerParent,RequiredQty,UomCode,SupplyMode,TrackingMode,
                 OperationNo,ManualBomRevisionId,PathText)
    SELECT 1,@ParentPartNo,c.ComponentPartNo,c.QtyPer,c.QtyPer*(1+c.ScrapFactor)*@PlannedQty,c.UomCode,
           p.SupplyMode,p.TrackingMode,c.OperationNo,@RootRevisionId,
           CAST(N''|''+@ParentPartNo+N''|''+c.ComponentPartNo+N''|'' AS nvarchar(2000))
    FROM MES.FVN_ManualBomComponent c
    JOIN MES.FVN_ManualPart p ON p.SiteCode=c.SiteCode AND p.PartNo=c.ComponentPartNo AND p.IsActive=1
    WHERE c.ManualBomRevisionId=@RootRevisionId;

    DECLARE @Level int=1,@Added int=1,@RevisionId bigint,@Count int,@Part nvarchar(100),@Path nvarchar(2000),@NodeNo int;
    WHILE @Added>0
    BEGIN
      IF @Level>=@MaxDepth AND EXISTS
      (
        SELECT 1 FROM #Node n
        WHERE n.BomLevel=@Level AND n.SupplyMode=''MAKE''
          AND EXISTS(SELECT 1 FROM MES.FVN_ManualBomRevision r
                     WHERE r.SiteCode=@SiteCode AND r.ParentPartNo=n.ComponentPartNo AND r.BomStatus=''APPROVED''
                       AND r.AlternateNo=N''*'' AND r.EffectiveFrom<=@AsOf AND (r.EffectiveTo IS NULL OR r.EffectiveTo>=@AsOf))
      )
        THROW 59644,N''BOM MANUAL vượt quá giới hạn độ sâu.'',1;

      DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
        SELECT n.NodeNo,n.ComponentPartNo,n.PathText
        FROM #Node n
        WHERE n.BomLevel=@Level AND n.SupplyMode=''MAKE''
        ORDER BY n.NodeNo;
      OPEN cur;
      FETCH NEXT FROM cur INTO @NodeNo,@Part,@Path;
      WHILE @@FETCH_STATUS=0
      BEGIN
        SELECT @Count=COUNT(*),@RevisionId=MIN(ManualBomRevisionId)
        FROM MES.FVN_ManualBomRevision
        WHERE SiteCode=@SiteCode AND ParentPartNo=@Part AND AlternateNo=N''*'' AND BomStatus=''APPROVED''
          AND EffectiveFrom<=@AsOf AND (EffectiveTo IS NULL OR EffectiveTo>=@AsOf);
        IF @Count>1 THROW 59645,N''Có nhiều BOM APPROVED hiệu lực cho bán thành phẩm Alternative *.'',1;
        IF @Count=0 THROW 59647,N''Bán thành phẩm MAKE không có BOM APPROVED Alternative * hiệu lực.'',1;
        IF @Count=1
        BEGIN
          IF EXISTS(SELECT 1 FROM MES.FVN_ManualBomComponent c
                    WHERE c.ManualBomRevisionId=@RevisionId AND CHARINDEX(N''|''+c.ComponentPartNo+N''|'',@Path)>0)
              THROW 59646,N''Phát hiện BOM vòng lặp trong cấu trúc MANUAL.'',1;
          INSERT #Node(BomLevel,ParentPartNo,ComponentPartNo,QtyPerParent,RequiredQty,UomCode,SupplyMode,TrackingMode,
                       OperationNo,ManualBomRevisionId,PathText)
          SELECT @Level+1,@Part,c.ComponentPartNo,c.QtyPer,n.RequiredQty*c.QtyPer*(1+c.ScrapFactor),c.UomCode,
                 p.SupplyMode,p.TrackingMode,c.OperationNo,@RevisionId,
                 CAST(@Path+c.ComponentPartNo+N''|'' AS nvarchar(2000))
          FROM MES.FVN_ManualBomComponent c
          JOIN MES.FVN_ManualPart p ON p.SiteCode=c.SiteCode AND p.PartNo=c.ComponentPartNo AND p.IsActive=1
          JOIN #Node n ON n.NodeNo=@NodeNo
          WHERE c.ManualBomRevisionId=@RevisionId;
        END
        FETCH NEXT FROM cur INTO @NodeNo,@Part,@Path;
      END
      CLOSE cur; DEALLOCATE cur;
      SET @Added=@@ROWCOUNT;
      /* @@ROWCOUNT after cursor is not reliable; count nodes at next level explicitly. */
      SELECT @Added=COUNT(*) FROM #Node WHERE BomLevel=@Level+1;
      SET @Level=@Level+1;
    END;

    SELECT n.BomLevel,n.ParentPartNo,n.ComponentPartNo,p.Description,p.PartKind,n.SupplyMode,n.TrackingMode,
           n.QtyPerParent,n.RequiredQty,n.UomCode,n.OperationNo,n.ManualBomRevisionId,n.PathText
    FROM #Node n
    JOIN MES.FVN_ManualPart p ON p.SiteCode=@SiteCode AND p.PartNo=n.ComponentPartNo
    ORDER BY n.BomLevel,n.NodeNo;
END');

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('336',N'IFS-independent Manual Part master and controlled multi-level BOM authoring/preview');

COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK;
    THROW;
END CATCH;
