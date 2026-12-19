/*
 Migration 315 - enforce manual FG MERGE source rule in SQL.
 Business rule (same as FormGhepLotThuCong):
   - each source HU in a MERGE contains exactly one LOT;
   - a LOT may be represented by only one source HU in the same MERGE;
   - output HU may contain multiple distinct LOTs (308/313 gate still controls that).
 Defense in depth:
   - AddLine rejects invalid source rows before insert;
   - line trigger rejects direct INSERT/UPDATE bypasses;
   - operation trigger rechecks immediately before DRAFT -> POSTED.
 SQL Server 2016 RTM compatible. No CREATE OR ALTER.
 Requires 300, 308, 313 and 314. Does not change existing business data or feature flags.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 63150,N'Migration 315 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='300')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='308')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='313')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='314')
 THROW 63151,N'Cần migration 300, 308, 313 và 314 trước migration 315.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='315')
 THROW 63152,N'Migration 315 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NULL
 THROW 63153,N'Thiếu bảng/procedure chứng từ HU cần thiết.',1;
IF OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard',N'TR') IS NOT NULL
 OR OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard',N'TR') IS NOT NULL
 OR OBJECT_ID(N'MES.FVN_HandlingUnitMergeSourceGuardBackup',N'U') IS NOT NULL
 THROW 63154,N'Đã tồn tại một phần đối tượng migration 315; dừng để kiểm tra.',1;

/* Do not install the guard over a malformed, still-open MERGE draft. */
IF EXISTS
(
    SELECT l.OperationId,l.MaterialLotId
    FROM MES.FVN_HandlingUnitOperationLine l
    JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId
    WHERE o.OperationType='MERGE' AND o.OperationStatus='DRAFT' AND l.LineRole='SOURCE'
    GROUP BY l.OperationId,l.MaterialLotId
    HAVING COUNT(DISTINCT l.HandlingUnitId)>1
)
 THROW 63155,N'Còn MERGE DRAFT có nhiều thùng nguồn cùng LOT; xử lý/hủy DRAFT trước migration 315.',1;
IF EXISTS
(
    SELECT 1
    FROM MES.FVN_HandlingUnitOperationLine l
    JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId
    WHERE o.OperationType='MERGE' AND o.OperationStatus='DRAFT' AND l.LineRole='SOURCE'
      AND
      (
          (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=l.HandlingUnitId)<>1
          OR NOT EXISTS
          (
              SELECT 1 FROM MES.FVN_HandlingUnitContent c
              WHERE c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
                AND c.PartNo=l.PartNo AND c.PackedQty=l.Quantity
          )
      )
)
 THROW 63156,N'Còn MERGE DRAFT dùng HU nguồn nhiều LOT; xử lý/hủy DRAFT trước migration 315.',1;
GO

BEGIN TRY
 BEGIN TRANSACTION;

 CREATE TABLE MES.FVN_HandlingUnitMergeSourceGuardBackup
 (
     ObjectName sysname NOT NULL CONSTRAINT PK_FVN_HUMergeSourceGuardBackup PRIMARY KEY,
     Definition nvarchar(max) NOT NULL,
     AppliedDefinition nvarchar(max) NULL,
     CapturedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUMergeSourceGuardBackup_At DEFAULT SYSUTCDATETIME()
 );

 DECLARE @AddLine nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P')),
         @Anchor nvarchar(200)=N'INSERT MES.FVN_HandlingUnitOperationLine',
         @Guard nvarchar(max)=N'IF @LineRole=''SOURCE'' AND EXISTS
        (SELECT 1 FROM MES.FVN_HandlingUnitOperation WHERE OperationId=@OperationId AND OperationType=''MERGE'')
        BEGIN
            IF (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitContent WHERE HandlingUnitId=@HandlingUnitId)<>1
               OR NOT EXISTS
               (
                   SELECT 1 FROM MES.FVN_HandlingUnitContent
                   WHERE HandlingUnitId=@HandlingUnitId AND MaterialLotId=@MaterialLotId
                     AND PartNo=@PartNo AND PackedQty=@Quantity
               )
                THROW 63157,N''MERGE chỉ nhận thùng nguồn có đúng một LOT và dòng chứng từ phải khớp chính xác nội dung HU.'',1;
            IF EXISTS
            (
                SELECT 1 FROM MES.FVN_HandlingUnitOperationLine
                WHERE OperationId=@OperationId AND LineRole=''SOURCE''
                  AND MaterialLotId=@MaterialLotId AND HandlingUnitId<>@HandlingUnitId
            )
                THROW 63158,N''Mỗi LOT chỉ được có một thùng nguồn trong cùng chứng từ MERGE.'',1;
        END;
        ';

 IF @AddLine IS NULL OR CHARINDEX(N'/* 315 */',@AddLine)>0
    THROW 63159,N'AddLine không đúng phiên bản nền hoặc đã được vá 315.',1;
 IF (DATALENGTH(@AddLine)-DATALENGTH(REPLACE(@AddLine,@Anchor,N'')))/DATALENGTH(@Anchor)<>1
    THROW 63160,N'Không tìm thấy đúng một điểm neo INSERT trong AddLine.',1;

 INSERT MES.FVN_HandlingUnitMergeSourceGuardBackup(ObjectName,Definition)
 VALUES(N'MES.usp_FVN_HandlingUnitOperation_AddLine',@AddLine);

 SET @AddLine=REPLACE(@AddLine,@Anchor,@Guard+@Anchor+N' /* 315 */');
 IF CHARINDEX(N'/* 315 */',@AddLine)=0
    THROW 63161,N'Không chèn được guard vào AddLine.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@AddLine)>0
    SET @AddLine=STUFF(@AddLine,CHARINDEX(N'CREATE PROCEDURE',@AddLine),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@AddLine)=0
    THROW 63162,N'Không xác định được CREATE/ALTER AddLine.',1;
 EXEC sys.sp_executesql @AddLine;

 EXEC(N'
CREATE TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard
ON MES.FVN_HandlingUnitOperationLine
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @MergeOperationId bigint,@LockResult int,@LockResource nvarchar(255);
    /* Transaction-owned application locks serialize both AddLine and direct DML
       without relying on lock conversion of the FK parent row. */
    DECLARE merge_lock_cursor CURSOR LOCAL FAST_FORWARD FOR
        SELECT DISTINCT i.OperationId
        FROM inserted i
        JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=i.OperationId
        WHERE o.OperationType=''MERGE'' AND i.LineRole=''SOURCE''
        ORDER BY i.OperationId;
    OPEN merge_lock_cursor;
    FETCH NEXT FROM merge_lock_cursor INTO @MergeOperationId;
    WHILE @@FETCH_STATUS=0
    BEGIN
        SET @LockResource=N''FVN_HU_MERGE_SOURCE:''+CONVERT(nvarchar(20),@MergeOperationId);
        EXEC @LockResult=sys.sp_getapplock
            @Resource=@LockResource,@LockMode=''Exclusive'',@LockOwner=''Transaction'',@LockTimeout=15000;
        IF @LockResult<0
            THROW 63168,N''Không khóa được chứng từ MERGE để kiểm tra duy nhất LOT nguồn.'',1;
        FETCH NEXT FROM merge_lock_cursor INTO @MergeOperationId;
    END;
    CLOSE merge_lock_cursor;
    DEALLOCATE merge_lock_cursor;

    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=i.OperationId
        WHERE o.OperationType=''MERGE'' AND i.LineRole=''SOURCE''
          AND o.OperationStatus<>''DRAFT''
    )
        THROW 63169,N''Không được thêm/sửa thùng nguồn của MERGE sau khi chứng từ rời DRAFT.'',1;

    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=i.OperationId
        WHERE o.OperationType=''MERGE'' AND i.LineRole=''SOURCE''
          AND
          (
              (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=i.HandlingUnitId)<>1
              OR NOT EXISTS
              (
                  SELECT 1 FROM MES.FVN_HandlingUnitContent c
                  WHERE c.HandlingUnitId=i.HandlingUnitId AND c.MaterialLotId=i.MaterialLotId
                    AND c.PartNo=i.PartNo AND c.PackedQty=i.Quantity
              )
          )
    )
        THROW 63163,N''MERGE chỉ nhận thùng nguồn có đúng một LOT và dòng chứng từ phải khớp chính xác nội dung HU.'',1;

    IF EXISTS
    (
        SELECT l.OperationId,l.MaterialLotId
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId
        JOIN (SELECT DISTINCT OperationId FROM inserted) a ON a.OperationId=l.OperationId
        WHERE o.OperationType=''MERGE'' AND l.LineRole=''SOURCE''
        GROUP BY l.OperationId,l.MaterialLotId
        HAVING COUNT(DISTINCT l.HandlingUnitId)>1
    )
        THROW 63164,N''Mỗi LOT chỉ được có một thùng nguồn trong cùng chứng từ MERGE.'',1;
END;');

 EXEC(N'
CREATE TRIGGER MES.tr_FVN_HUOperation_MergePostGuard
ON MES.FVN_HandlingUnitOperation
AFTER UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT EXISTS
    (
        SELECT 1 FROM inserted i JOIN deleted d ON d.OperationId=i.OperationId
        WHERE i.OperationType=''MERGE'' AND d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED''
    ) RETURN;

    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN deleted d ON d.OperationId=i.OperationId
        JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=i.OperationId AND l.LineRole=''SOURCE''
        WHERE i.OperationType=''MERGE'' AND d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED''
          AND
          (
              (SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnitContent c WHERE c.HandlingUnitId=l.HandlingUnitId)<>1
              OR NOT EXISTS
              (
                  SELECT 1 FROM MES.FVN_HandlingUnitContent c
                  WHERE c.HandlingUnitId=l.HandlingUnitId AND c.MaterialLotId=l.MaterialLotId
                    AND c.PartNo=l.PartNo AND c.PackedQty=l.Quantity
              )
          )
    )
        THROW 63165,N''Không thể POST MERGE: thùng nguồn không phải một LOT hoặc dòng chứng từ không khớp nội dung HU.'',1;

    IF EXISTS
    (
        SELECT l.OperationId,l.MaterialLotId
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN inserted i ON i.OperationId=l.OperationId
        JOIN deleted d ON d.OperationId=i.OperationId
        WHERE i.OperationType=''MERGE'' AND d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED''
          AND l.LineRole=''SOURCE''
        GROUP BY l.OperationId,l.MaterialLotId
        HAVING COUNT(DISTINCT l.HandlingUnitId)>1
    )
        THROW 63166,N''Không thể POST MERGE: một LOT đang có nhiều thùng nguồn.'',1;
END;');

 UPDATE MES.FVN_HandlingUnitMergeSourceGuardBackup
 SET AppliedDefinition=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P'))
 WHERE ObjectName=N'MES.usp_FVN_HandlingUnitOperation_AddLine';
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMergeSourceGuardBackup WHERE AppliedDefinition IS NOT NULL)
    THROW 63167,N'Không lưu được định nghĩa AddLine sau khi vá.',1;

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('315',N'DB guard: one source HU per LOT in manual HU MERGE');
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='315';
SELECT ObjectName,LEN(Definition) AS BackupDefinitionLength,LEN(AppliedDefinition) AS AppliedDefinitionLength
FROM MES.FVN_HandlingUnitMergeSourceGuardBackup;
SELECT name,is_disabled
FROM sys.triggers
WHERE object_id IN(OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard'),OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard'));
GO
