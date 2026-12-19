/*
 Migration 372: permit multiple source HUs for the same LOT in a shared MERGE,
 but only when every source carton for that LOT is partial (< active pack size).
 Keep the one-LOT-per-source-HU and exact source-content guards from migration 315.
 Applies to FG and component HU merges using the same pack-spec resolution as C#.
 SQL Server 2016 compatible. Forward-only schema/data-safe patch with exact backups.
 Requires migration 315 (objects it creates are patched here) and migration 371 (and therefore the HU lifecycle cutover chain).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65200,N'Migration 372 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='372') RETURN;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='371')
 THROW 65201,N'Cần áp dụng migration 371 trước migration 372.',1;
/* Báo đúng đối tượng nào thiếu thay vì một thông báo chung. 372 vá chồng lên 315, nên 315 phải đã chạy đủ. */
DECLARE @Missing nvarchar(1500)=N'', @Msg nvarchar(2000);
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='315') SET @Missing+=N' [chưa ghi nhận migration 315]';
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P') IS NULL SET @Missing+=N' [proc usp_FVN_HandlingUnitOperation_AddLine]';
IF OBJECT_ID(N'MES.FVN_HandlingUnitOperationLine',N'U') IS NULL SET @Missing+=N' [bảng FVN_HandlingUnitOperationLine]';
IF OBJECT_ID(N'MES.FVN_HandlingUnitOperation',N'U') IS NULL SET @Missing+=N' [bảng FVN_HandlingUnitOperation]';
IF OBJECT_ID(N'MES.FVN_HandlingUnitContent',N'U') IS NULL SET @Missing+=N' [bảng FVN_HandlingUnitContent]';
IF OBJECT_ID(N'MES.FVN_MaterialLot',N'U') IS NULL SET @Missing+=N' [bảng FVN_MaterialLot]';
IF OBJECT_ID(N'MES.FVN_HandlingUnitMergeSourceGuardBackup',N'U') IS NULL SET @Missing+=N' [bảng backup FVN_HandlingUnitMergeSourceGuardBackup của 315]';
IF OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard',N'TR') IS NULL SET @Missing+=N' [trigger tr_FVN_HUOperation_MergeSourceGuard của 315]';
IF OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard',N'TR') IS NULL SET @Missing+=N' [trigger tr_FVN_HUOperation_MergePostGuard của 315]';
IF @Missing<>N''
BEGIN
    SET @Msg=N'Thiếu migration 315 hoặc đối tượng của nó:'+@Missing
        +N'. Chạy Diagnostics/372_PRECHECK_READONLY.sql để xem chuỗi migration còn thiếu. Nếu 315 chưa ghi nhận: chạy 315_MES_HandlingUnitMergeSourceLotGuard.sql (cần 300, 308, 313, 314) rồi chạy lại 372. '
        +N'Nếu 315 đã ghi nhận nhưng thiếu đối tượng: chạy Rollback/315_ROLLBACK.sql, chạy lại 315, rồi 372.';
    THROW 65203,@Msg,1;
END;
IF OBJECT_ID(N'MES.FVN_HandlingUnitMergeSourceGuard372Backup',N'U') IS NOT NULL
 THROW 65204,N'Đã tồn tại backup migration 372; dừng để đối soát.',1;

DECLARE @AddLine nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P')),
        @SourceTrigger nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard',N'TR')),
        @PostTrigger nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard',N'TR'));
IF @AddLine IS NULL OR CHARINDEX(N'/* 315 */',@AddLine)=0
 OR CHARINDEX(N'63158',@AddLine)=0 OR CHARINDEX(N'63157',@AddLine)=0
 THROW 65205,N'AddLine không đúng định nghĩa sau migration 315; không tự vá.',1;
IF @SourceTrigger IS NULL OR CHARINDEX(N'63164',@SourceTrigger)=0
 OR @PostTrigger IS NULL OR CHARINDEX(N'63166',@PostTrigger)=0
 THROW 65206,N'Trigger không đúng định nghĩa sau migration 315; không tự vá.',1;

/* Existing DRAFT rows must still have one source HU = one exact LOT content.
   Duplicate source HUs per LOT are no longer malformed; migration 372 makes them legal when partial. */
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
 THROW 65207,N'Còn MERGE DRAFT có HU nguồn không khớp đúng một LOT; xử lý/hủy DRAFT trước migration 372.',1;

BEGIN TRY
 BEGIN TRANSACTION;

 CREATE TABLE MES.FVN_HandlingUnitMergeSourceGuard372Backup
 (
     ObjectName sysname NOT NULL CONSTRAINT PK_FVN_HUMergeSourceGuard372Backup PRIMARY KEY,
     Definition nvarchar(max) NOT NULL,
     AppliedDefinition nvarchar(max) NULL,
     CapturedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_HUMergeSourceGuard372Backup_At DEFAULT SYSUTCDATETIME()
 );

 INSERT MES.FVN_HandlingUnitMergeSourceGuard372Backup(ObjectName,Definition)
 VALUES
 (N'MES.usp_FVN_HandlingUnitOperation_AddLine',@AddLine),
 (N'MES.tr_FVN_HUOperation_MergeSourceGuard',@SourceTrigger),
 (N'MES.tr_FVN_HUOperation_MergePostGuard',@PostTrigger);

 /* Replace only the exact 315 duplicate-LOT prohibition. Keep its single-LOT/content guard. */
 DECLARE @OldGuard nvarchar(max)=N'IF @LineRole=''SOURCE'' AND EXISTS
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
        ',
        @NewGuard nvarchar(max)=N'IF @LineRole=''SOURCE'' AND EXISTS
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
                SELECT 1
                FROM MES.FVN_HandlingUnitOperationLine l
                JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=l.MaterialLotId
                OUTER APPLY
                (
                    SELECT CASE WHEN ml.LotType=''FG''
                        THEN (SELECT TOP(1) NULLIF(ic.MinCloseQty,0)
                              FROM dbo.vFVN_PCTP_ItemCatalog ic
                              WHERE ic.SiteCode=ml.SiteCode AND ic.Code=ml.PartNo)
                        ELSE (SELECT MAX(s.PackQty)
                              FROM MES.FVN_ComponentPackSpec s
                              WHERE s.SiteCode=ml.SiteCode AND s.PartNo=ml.PartNo AND s.IsActive=1)
                    END AS PackQty
                ) p
                WHERE l.OperationId=@OperationId AND l.LineRole=''SOURCE''
                  AND l.MaterialLotId=@MaterialLotId AND l.HandlingUnitId<>@HandlingUnitId
                  AND (p.PackQty IS NULL OR p.PackQty<=0 OR l.Quantity>=p.PackQty OR @Quantity>=p.PackQty)
            )
                THROW 63158,N''Cùng LOT chỉ được MERGE nhiều thùng lẻ: mọi HU nguồn phải nhỏ hơn quy cách đóng gói; không được ghép thùng nguyên.'',1;
        END;
        ';
 IF CHARINDEX(@OldGuard,@AddLine)=0
    THROW 65208,N'Không tìm thấy chính xác guard 315 trong AddLine; không thay đổi procedure.',1;
 SET @AddLine=REPLACE(@AddLine,@OldGuard,@NewGuard+N' /* 372 */'+NCHAR(10)+N'        ');
 IF CHARINDEX(N'/* 372 */',@AddLine)=0
    THROW 65209,N'Không gắn được marker 372 vào AddLine.',1;
 /* OBJECT_DEFINITION trả đúng câu lệnh tạo/sửa gần nhất; proc đã tồn tại nên phải chạy bằng ALTER (như 313/315). */
 IF CHARINDEX(N'CREATE PROCEDURE',@AddLine)>0
    SET @AddLine=STUFF(@AddLine,CHARINDEX(N'CREATE PROCEDURE',@AddLine),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@AddLine)=0
    THROW 65211,N'Không xác định được CREATE/ALTER AddLine để vá.',1;
 EXEC sys.sp_executesql @AddLine;

 DROP TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard;
 EXEC(N'
CREATE TRIGGER MES.tr_FVN_HUOperation_MergeSourceGuard
ON MES.FVN_HandlingUnitOperationLine
AFTER INSERT, UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    DECLARE @MergeOperationId bigint,@LockResult int,@LockResource nvarchar(255);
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
            THROW 63168,N''Không khóa được chứng từ MERGE để kiểm tra nguồn.'',1;
        FETCH NEXT FROM merge_lock_cursor INTO @MergeOperationId;
    END;
    CLOSE merge_lock_cursor;
    DEALLOCATE merge_lock_cursor;

    IF EXISTS
    (
        SELECT 1 FROM inserted i
        JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=i.OperationId
        WHERE o.OperationType=''MERGE'' AND i.LineRole=''SOURCE'' AND o.OperationStatus<>''DRAFT''
    )
        THROW 63169,N''Không được thêm/sửa thùng nguồn của MERGE sau khi chứng từ rời DRAFT.'',1;

    IF EXISTS
    (
        SELECT 1 FROM inserted i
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
        SELECT 1
        FROM
        (
            SELECT l.OperationId,l.MaterialLotId
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=l.OperationId
            JOIN (SELECT DISTINCT OperationId FROM inserted) a ON a.OperationId=l.OperationId
            WHERE o.OperationType=''MERGE'' AND l.LineRole=''SOURCE''
            GROUP BY l.OperationId,l.MaterialLotId
            HAVING COUNT(DISTINCT l.HandlingUnitId)>1
        ) g
        JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=g.OperationId AND l.MaterialLotId=g.MaterialLotId AND l.LineRole=''SOURCE''
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=l.MaterialLotId
        OUTER APPLY
        (
            SELECT CASE WHEN ml.LotType=''FG''
                THEN (SELECT TOP(1) NULLIF(ic.MinCloseQty,0)
                      FROM dbo.vFVN_PCTP_ItemCatalog ic
                      WHERE ic.SiteCode=ml.SiteCode AND ic.Code=ml.PartNo)
                ELSE (SELECT MAX(s.PackQty)
                      FROM MES.FVN_ComponentPackSpec s
                      WHERE s.SiteCode=ml.SiteCode AND s.PartNo=ml.PartNo AND s.IsActive=1)
            END AS PackQty
        ) p
        WHERE p.PackQty IS NULL OR p.PackQty<=0 OR l.Quantity>=p.PackQty
    )
        THROW 63164,N''Cùng LOT chỉ được MERGE nhiều thùng lẻ; mọi HU nguồn phải nhỏ hơn quy cách đóng gói.'',1;
END;');

 DROP TRIGGER MES.tr_FVN_HUOperation_MergePostGuard;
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
        SELECT 1
        FROM MES.FVN_HandlingUnitOperationLine l
        JOIN inserted i ON i.OperationId=l.OperationId
        JOIN deleted d ON d.OperationId=i.OperationId
        JOIN MES.FVN_HandlingUnitOperation o ON o.OperationId=i.OperationId
        WHERE i.OperationType=''MERGE'' AND d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED''
          AND l.LineRole=''SOURCE''
        GROUP BY l.OperationId,l.MaterialLotId
        HAVING COUNT(DISTINCT l.HandlingUnitId)>1
    )
    AND EXISTS
    (
        SELECT 1
        FROM
        (
            SELECT l.OperationId,l.MaterialLotId
            FROM MES.FVN_HandlingUnitOperationLine l
            JOIN inserted i ON i.OperationId=l.OperationId
            JOIN deleted d ON d.OperationId=i.OperationId
            WHERE i.OperationType=''MERGE'' AND d.OperationStatus=''DRAFT'' AND i.OperationStatus=''POSTED''
              AND l.LineRole=''SOURCE''
            GROUP BY l.OperationId,l.MaterialLotId
            HAVING COUNT(DISTINCT l.HandlingUnitId)>1
        ) g
        JOIN MES.FVN_HandlingUnitOperationLine l ON l.OperationId=g.OperationId AND l.MaterialLotId=g.MaterialLotId AND l.LineRole=''SOURCE''
        JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=l.MaterialLotId
        OUTER APPLY
        (
            SELECT CASE WHEN ml.LotType=''FG''
                THEN (SELECT TOP(1) NULLIF(ic.MinCloseQty,0)
                      FROM dbo.vFVN_PCTP_ItemCatalog ic
                      WHERE ic.SiteCode=ml.SiteCode AND ic.Code=ml.PartNo)
                ELSE (SELECT MAX(s.PackQty)
                      FROM MES.FVN_ComponentPackSpec s
                      WHERE s.SiteCode=ml.SiteCode AND s.PartNo=ml.PartNo AND s.IsActive=1)
            END AS PackQty
        ) p
        WHERE p.PackQty IS NULL OR p.PackQty<=0 OR l.Quantity>=p.PackQty
    )
        THROW 63166,N''Không thể POST MERGE: cùng LOT chỉ được có nhiều HU nguồn khi tất cả đều là thùng lẻ.'',1;
END;');

 UPDATE MES.FVN_HandlingUnitMergeSourceGuard372Backup
 SET AppliedDefinition=CASE ObjectName
     WHEN N'MES.usp_FVN_HandlingUnitOperation_AddLine'
       THEN OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_AddLine',N'P'))
     WHEN N'MES.tr_FVN_HUOperation_MergeSourceGuard'
       THEN OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard',N'TR'))
     WHEN N'MES.tr_FVN_HUOperation_MergePostGuard'
       THEN OBJECT_DEFINITION(OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard',N'TR'))
 END;

 IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitMergeSourceGuard372Backup WHERE AppliedDefinition IS NULL)
    THROW 65210,N'Không lưu được định nghĩa sau migration 372.',1;

 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('372',N'HU MERGE: allow same-LOT partial source cartons only');

 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration WHERE MigrationVersion='372';
IF OBJECT_ID(N'MES.FVN_HandlingUnitMergeSourceGuard372Backup',N'U') IS NOT NULL
BEGIN
    SELECT ObjectName,LEN(Definition) AS BackupDefinitionLength,LEN(AppliedDefinition) AS AppliedDefinitionLength
    FROM MES.FVN_HandlingUnitMergeSourceGuard372Backup
    ORDER BY ObjectName;
END
ELSE
BEGIN
    PRINT N'Migration 372 chưa hoàn tất; không có bảng backup 372. Xem lỗi phía trên và không coi migration đã áp dụng.';
END;
SELECT name,is_disabled
FROM sys.triggers
WHERE object_id IN(OBJECT_ID(N'MES.tr_FVN_HUOperation_MergeSourceGuard'),OBJECT_ID(N'MES.tr_FVN_HUOperation_MergePostGuard'));
GO
