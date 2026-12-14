/*
 Migration 313 - scoped multi-LOT enablement for finished goods.
 Prerequisites: 308 reader registry, 300 Phase 1 control, and 312 FG delivery merge flow.
 SQL Server 2016 RTM compatible. No CREATE OR ALTER.
 Safety:
   - BLOCK remains the default and still blocks all multi-LOT HUs.
   - ALLOW_FG permits multi-LOT only when every LOT in the HU is LotType='FG'.
   - ALLOW_FG gate checks only readers explicitly scoped FG; NON_FG readers remain fail-closed
     for non-FG flows and are not silently promoted.
   - ALLOW retains the original full-system gate (every reader must be READY/NOT_USED).
   - No data rows, reader statuses, Phase 1 state, or feature-flag value are changed to ALLOW.
 Backups of modified module definitions are stored for deterministic rollback.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 61300,N'Migration 313 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='308')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='312')
 THROW 61301,N'Cần migration 300, 308 và 312 trước 313.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='313')
 THROW 61302,N'Migration 313 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotReader',N'U') IS NULL
 OR OBJECT_ID(N'MES.tr_FVN_HUContent_Guard',N'TR') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_SetMultiLotMode',N'P') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnit_MultiLotReaderSet',N'P') IS NULL
 THROW 61303,N'Thiếu đối tượng nền 308; không thể áp dụng 313.',1;
GO
BEGIN TRY
 BEGIN TRANSACTION;

 /* Save exact live definitions before touching any module. */
 IF OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotFgModeBackup',N'U') IS NOT NULL
    THROW 61304,N'Bảng backup 313 đã tồn tại nhưng migration chưa ghi nhận; cần rà soát thủ công.',1;
 CREATE TABLE MES.FVN_HandlingUnitMultiLotFgModeBackup
 (
   ObjectName sysname NOT NULL CONSTRAINT PK_FVN_HUMultiLotFgModeBackup PRIMARY KEY,
   ObjectType char(2) NOT NULL,
   Definition nvarchar(max) NOT NULL,
   CapturedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUMultiLotFgModeBackup_At DEFAULT SYSUTCDATETIME()
 );
 INSERT MES.FVN_HandlingUnitMultiLotFgModeBackup(ObjectName,ObjectType,Definition)
 SELECT v.ObjectName,v.ObjectType,OBJECT_DEFINITION(OBJECT_ID(v.ObjectName,v.ObjectType))
 FROM (VALUES
   (N'MES.tr_FVN_HUContent_Guard','TR'),
   (N'MES.usp_FVN_HandlingUnitOperation_AddLine','P'),
   (N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot','P'),
   (N'MES.usp_FVN_HandlingUnit_SetMultiLotMode','P'),
   (N'MES.usp_FVN_HandlingUnit_MultiLotReaderSet','P')
 ) v(ObjectName,ObjectType);
 IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotFgModeBackup WHERE Definition IS NULL)
    THROW 61305,N'Không đọc được đầy đủ định nghĩa module; dừng trước khi sửa.',1;

 /* Scope defaults to ALL: existing records are never implicitly treated as FG-safe. */
 IF COL_LENGTH(N'MES.FVN_HandlingUnitMultiLotReader',N'ReaderScope') IS NULL
 BEGIN
   ALTER TABLE MES.FVN_HandlingUnitMultiLotReader
     ADD ReaderScope varchar(8) NOT NULL CONSTRAINT DF_FVN_HUMultiLotReader_Scope DEFAULT('NON_FG') WITH VALUES;
 END;
 IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitMultiLotReader') AND name=N'CK_FVN_HUMultiLotReader_Scope')
   ALTER TABLE MES.FVN_HandlingUnitMultiLotReader ADD CONSTRAINT CK_FVN_HUMultiLotReader_Scope CHECK(ReaderScope IN('FG','NON_FG'));

 /* Conservative classification: component issue/receipt readers are NON_FG; FG label, carton,
    delivery and generic HU operation readers are FG-scoped because the SQL guards below
    constrain the multi-LOT path to FG LOTs. WIP and legacy component sync remain ALL. */
 UPDATE MES.FVN_HandlingUnitMultiLotReader
 SET ReaderScope=CASE
   WHEN ReaderName IN
    (N'MES.vw_FVN_HandlingUnitLabel',
     N'MES.vw_FVN_ProductionOutputPackagePrint',
     N'MES.vw_FVN_FgCartonBalance',
     N'MES.vw_FVN_ProductionOutputReceiptStatus',
     N'MES.usp_FVN_ProductionOutput_ReceiptClaim',
     N'MES.usp_FVN_Delivery_Confirm',
     N'PCTP.Modules.MesPlanning.UI.FormHandlingUnitPacking (C#)',
     N'MES.tr_FVN_HUContent_Guard',
     N'MES.usp_FVN_HandlingUnitOperation_AddLine',
     N'MES.usp_FVN_HandlingUnitOperation_CreateOutput',
     N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',
     N'MES.usp_FVN_HandlingUnitOperation_Post',
     N'MES.usp_FVN_HandlingUnitOperation_Cancel',
     N'MES.usp_FVN_HandlingUnit_Phase1Activate',
     N'MES.usp_FVN_HandlingUnit_Transition',
     N'MES.vw_FVN_HandlingUnitInventoryReconciliation',
     N'MES.vw_FVN_HandlingUnitLegacyEvidence')
   THEN 'FG' ELSE 'NON_FG' END;

 /* Expand only the feature-flag constraint; preserve legacy transform values. */
 IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag') AND name=N'CK_FVN_HUFeatureFlag_Value')
   ALTER TABLE MES.FVN_HandlingUnitFeatureFlag DROP CONSTRAINT CK_FVN_HUFeatureFlag_Value;
 IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag') AND name=N'CK_FVN_HUFeatureFlag_Mode')
   ALTER TABLE MES.FVN_HandlingUnitFeatureFlag DROP CONSTRAINT CK_FVN_HUFeatureFlag_Mode;
 ALTER TABLE MES.FVN_HandlingUnitFeatureFlag ADD CONSTRAINT CK_FVN_HUFeatureFlag_Value CHECK
   ((FlagCode='LEGACY_HU_TRANSFORM_MODE' AND FlagValue IN('OFF','WARN','BLOCK'))
    OR (FlagCode='MULTILOT_HU_MODE' AND FlagValue IN('BLOCK','ALLOW_FG','ALLOW'))
    OR FlagCode NOT IN('LEGACY_HU_TRANSFORM_MODE','MULTILOT_HU_MODE'));

 /* Trigger: ALLOW_FG permits >1 content row only if every contained LOT is FG.
    Preserve RETIRED, one-PartNo, and existing ALLOW semantics. */
 DECLARE @Trg nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUContent_Guard',N'TR')),
         @OldGate nvarchar(500)=N'AND ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'')<>''ALLOW''',
         @NewGate nvarchar(max)=N'';
 IF @Trg IS NULL OR CHARINDEX(N'/* 313 */',@Trg)>0
    THROW 61306,N'Trigger HU không đúng phiên bản nền hoặc đã được vá 313.',1;
 IF (DATALENGTH(@Trg)-DATALENGTH(REPLACE(@Trg,@OldGate,N'')))/DATALENGTH(@OldGate)<>1
    THROW 61307,N'Không tìm thấy đúng một điều kiện ALLOW trong trigger HU.',1;
 SET @Trg=REPLACE(@Trg,@OldGate,@NewGate);
 SET @Trg=REPLACE(@Trg,N'THROW 59714,N''HU nhiều LOT chưa được bật (MULTILOT_HU_MODE=BLOCK); tách/gộp LOT phải tạo HU riêng.'',1;',
 N'BEGIN
              IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'')=''ALLOW_FG''
                 AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent c LEFT JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
                            JOIN @hu h ON h.HandlingUnitId=c.HandlingUnitId WHERE ISNULL(ml.LotType,'''')<>''FG'')
                 THROW 61308,N''ALLOW_FG chỉ cho phép HU nhiều LOT có toàn bộ LOTType=FG.'',1;
              IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'') NOT IN(''ALLOW'',''ALLOW_FG'')
                 THROW 59714,N''HU nhiều LOT chưa được bật (MULTILOT_HU_MODE=BLOCK); tách/gộp LOT phải tạo HU riêng.'',1;
            END;
            /* 313 */');
 IF CHARINDEX(N'/* 313 */',@Trg)=0 THROW 61309,N'Không chèn được điều kiện FG vào trigger HU.',1;
 IF CHARINDEX(N'CREATE TRIGGER',@Trg)>0
   SET @Trg=STUFF(@Trg,CHARINDEX(N'CREATE TRIGGER',@Trg),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER TRIGGER',@Trg)=0
   THROW 61326,N'Không xác định được CREATE/ALTER TRIGGER để vá.',1;
 EXEC sys.sp_executesql @Trg;

 /* AddLine: a MERGE operation under ALLOW_FG may use FG LOTs only.
    This runs in SQL before the line is inserted, independent of the C# form. */
 DECLARE @AddLine nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P')),
         @LineAnchor nvarchar(300)=N'IF @Status<>''DRAFT'' THROW 60022,N''Chỉ được thêm dòng khi chứng từ còn DRAFT.'',1;';
 IF @AddLine IS NULL OR CHARINDEX(N'/* 313 */',@AddLine)>0
    THROW 61310,N'AddLine không đúng phiên bản nền hoặc đã được vá 313.',1;
 IF (DATALENGTH(@AddLine)-DATALENGTH(REPLACE(@AddLine,@LineAnchor,N'')))/DATALENGTH(@LineAnchor)<>1
    THROW 61311,N'Không tìm thấy đúng một điểm neo trạng thái DRAFT trong AddLine.',1;
 SET @AddLine=REPLACE(@AddLine,@LineAnchor,@LineAnchor+N'
        IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'')=''ALLOW_FG''
           AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId AND OperationType=''MERGE'')
           AND NOT EXISTS(SELECT 1 FROM MES.FVN_MaterialLot WHERE MaterialLotId=@MaterialLotId AND LotType=''FG'')
            THROW 61312,N''ALLOW_FG: chứng từ MERGE chỉ nhận LOT thành phẩm (LotType=FG).'',1;
        /* 313 */');
 IF CHARINDEX(N'CREATE PROCEDURE',@AddLine)>0
   SET @AddLine=STUFF(@AddLine,CHARINDEX(N'CREATE PROCEDURE',@AddLine),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@AddLine)=0
   THROW 61327,N'Không xác định được CREATE/ALTER AddLine để vá.',1;
 EXEC sys.sp_executesql @AddLine;

 /* AddOutputLot: accept ALLOW_FG, but reject every non-FG LOT in SQL. */
 DECLARE @AddOutput nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',N'P')),
         @OutputGate nvarchar(400)=N'IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'')<>''ALLOW''';
 IF @AddOutput IS NULL OR CHARINDEX(N'/* 313 */',@AddOutput)>0
    THROW 61313,N'AddOutputLot không đúng phiên bản nền hoặc đã được vá 313.',1;
 IF (DATALENGTH(@AddOutput)-DATALENGTH(REPLACE(@AddOutput,@OutputGate,N'')))/DATALENGTH(@OutputGate)<>1
    THROW 61314,N'Không tìm thấy đúng một cổng BLOCK/ALLOW trong AddOutputLot.',1;
 SET @AddOutput=REPLACE(@AddOutput,@OutputGate,
 N'IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'') NOT IN(''ALLOW'',''ALLOW_FG'')');
 SET @AddOutput=REPLACE(@AddOutput,
 N'IF @LotType=''FG'' AND @Registered IS NULL THROW 60823,N''FG LOT chưa đăng ký ProductionLotCode; không thể phát hành tem HU.'',1;',
 N'IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE''),''BLOCK'')=''ALLOW_FG'' AND ISNULL(@LotType,'''')<>''FG''
            THROW 61315,N''ALLOW_FG chỉ cho phép thêm LOT thành phẩm (LotType=FG).'',1;
        IF @LotType=''FG'' AND @Registered IS NULL THROW 60823,N''FG LOT chưa đăng ký ProductionLotCode; không thể phát hành tem HU.'',1;
        /* 313 */');
 IF CHARINDEX(N'/* 313 */',@AddOutput)=0 THROW 61316,N'Không chèn được kiểm tra LotType trong AddOutputLot.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@AddOutput)>0
   SET @AddOutput=STUFF(@AddOutput,CHARINDEX(N'CREATE PROCEDURE',@AddOutput),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@AddOutput)=0
   THROW 61328,N'Không xác định được CREATE/ALTER AddOutputLot để vá.',1;
 EXEC sys.sp_executesql @AddOutput;

 /* ReaderSet gains an optional scope argument. Existing C# callers remain compatible. */
 DECLARE @ReaderSet nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_MultiLotReaderSet',N'P'));
 IF @ReaderSet IS NULL OR CHARINDEX(N'/* 313 */',@ReaderSet)>0
    THROW 61317,N'ReaderSet không đúng phiên bản nền hoặc đã được vá 313.',1;
 SET @ReaderSet=REPLACE(@ReaderSet,
 N'@ReaderName nvarchar(200),@Status varchar(14),@Evidence nvarchar(400),@ActorCode nvarchar(128)',
 N'@ReaderName nvarchar(200),@Status varchar(14),@Evidence nvarchar(400),@ActorCode nvarchar(128),@ReaderScope varchar(8)=NULL');
 SET @ReaderSet=REPLACE(@ReaderSet,
 N'IF @ReaderName IS NULL OR @ActorCode IS NULL OR @Status NOT IN(''GUARDED'',''REVIEW'',''MULTILOT_READY'',''NOT_USED'')',
 N'IF @ReaderName IS NULL OR @ActorCode IS NULL OR @Status NOT IN(''GUARDED'',''REVIEW'',''MULTILOT_READY'',''NOT_USED'') OR (@ReaderScope IS NOT NULL AND @ReaderScope NOT IN(''FG'',''NON_FG''))');
 SET @ReaderSet=REPLACE(@ReaderSet,
 N'UPDATE MES.FVN_HandlingUnitMultiLotReader SET Status=@Status,Evidence=@Evidence,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()',
 N'UPDATE MES.FVN_HandlingUnitMultiLotReader SET Status=@Status,Evidence=@Evidence,ReaderScope=COALESCE(@ReaderScope,ReaderScope),UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()');
 IF CHARINDEX(N'@ReaderScope varchar(8)=NULL',@ReaderSet)=0 OR CHARINDEX(N'COALESCE(@ReaderScope,ReaderScope)',@ReaderSet)=0
    THROW 61318,N'Không vá được ReaderSet với ReaderScope.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@ReaderSet)>0
   SET @ReaderSet=STUFF(@ReaderSet,CHARINDEX(N'CREATE PROCEDURE',@ReaderSet),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@ReaderSet)=0
   THROW 61329,N'Không xác định được CREATE/ALTER ReaderSet để vá.',1;
 EXEC sys.sp_executesql @ReaderSet;

 /* Mode gate: ALLOW_FG checks FG scope only; ALLOW still checks every reader. */
 DECLARE @SetMode nvarchar(max)=N'
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_SetMultiLotMode @Mode varchar(12),@ActorCode nvarchar(128)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
 IF @Mode NOT IN(''BLOCK'',''ALLOW_FG'',''ALLOW'') THROW 61320,N''Mode chỉ nhận BLOCK, ALLOW_FG hoặc ALLOW.'',1;
 IF @ActorCode IS NULL THROW 60841,N''ActorCode là bắt buộc.'',1;
 IF @Mode IN(''ALLOW_FG'',''ALLOW'')
 BEGIN
   IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitPhase1Control WHERE ControlId=1 AND PhaseStatus=''ACTIVE'')
      THROW 60842,N''Phải kích hoạt Giai đoạn 1 (PhaseStatus=ACTIVE) trước khi bật HU nhiều LOT.'',1;
   IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMultiLotReader
             WHERE (@Mode=''ALLOW'' OR ReaderScope=''FG'') AND Status IN(''GUARDED'',''REVIEW''))
   BEGIN
     SELECT ReaderName,ReaderScope,ReaderGroup,Status
     FROM MES.FVN_HandlingUnitMultiLotReader
     WHERE (@Mode=''ALLOW'' OR ReaderScope=''FG'') AND Status IN(''GUARDED'',''REVIEW'')
     ORDER BY ReaderScope,ReaderGroup,ReaderName;
     THROW 61321,N''Còn reader thuộc phạm vi được mở chưa sẵn sàng (GUARDED/REVIEW). Danh sách ở result set trước.'',1;
   END;
 END;
 UPDATE MES.FVN_HandlingUnitFeatureFlag SET FlagValue=@Mode,UpdatedBy=@ActorCode,UpdatedAtUtc=SYSUTCDATETIME()
 WHERE FlagCode=''MULTILOT_HU_MODE'';
 IF @@ROWCOUNT<>1 THROW 60844,N''Thiếu cờ MULTILOT_HU_MODE.'',1;
 SELECT FlagCode,FlagValue,UpdatedBy,UpdatedAtUtc FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode=''MULTILOT_HU_MODE'';
END;';
 EXEC sys.sp_executesql @SetMode;

 /* Fail-closed postchecks. Migration does not change BLOCK to ALLOW_FG. */
 IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitFeatureFlag') AND name=N'CK_FVN_HUFeatureFlag_Value')
    THROW 61322,N'Thiếu constraint cờ sau khi cập nhật.',1;
 IF CHARINDEX(N'ALLOW_FG',OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUContent_Guard',N'TR')))=0
    OR CHARINDEX(N'LotType',OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUContent_Guard',N'TR')))=0
    THROW 61323,N'Trigger chưa có kiểm tra FG.',1;
 IF CHARINDEX(N'61312',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P')))=0
    OR CHARINDEX(N'61315',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddOutputLot',N'P')))=0
    OR CHARINDEX(N'ALLOW_FG',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_SetMultiLotMode',N'P')))=0
    THROW 61324,N'Thiếu một trong các guard AddLine/AddOutputLot/SetMode.',1;
 IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE'),'BLOCK')<>'BLOCK'
    THROW 61325,N'Migration không được tự bật cờ; giá trị phải vẫn BLOCK.',1;

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('313',N'Scoped HU multi-LOT mode ALLOW_FG; SQL LotType=FG guards; reader scope gate; exact module backups');
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO

SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='313';
SELECT FlagCode,FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='MULTILOT_HU_MODE';
SELECT ReaderScope,ReaderGroup,Status,COUNT(*) AS ReaderCount
FROM MES.FVN_HandlingUnitMultiLotReader GROUP BY ReaderScope,ReaderGroup,Status ORDER BY ReaderScope,ReaderGroup,Status;
SELECT ObjectName,ObjectType,LEN(Definition) AS BackupDefinitionLength
FROM MES.FVN_HandlingUnitMultiLotFgModeBackup ORDER BY ObjectName;
GO
