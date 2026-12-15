/* Rollback 314: restore exact original definitions of both WP5 FIFO procedures.
   No business data is changed by migration 314; it only changes pairing guards and cursor ordering. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63120,N'Rollback 314 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='314')
 THROW 63121,N'Migration 314 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryMultiLotFifoBackup',N'U') IS NULL
 OR COL_LENGTH(N'MES.FVN_DeliveryMultiLotFifoBackup',N'AppliedDefinition') IS NULL
 OR (SELECT COUNT(*) FROM MES.FVN_DeliveryMultiLotFifoBackup
     WHERE ObjectName IN(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'MES.usp_FVN_Delivery_FgCombinePicks'))<>2
 OR (SELECT COUNT(*) FROM MES.FVN_DeliveryMultiLotFifoBackup)<>2
 THROW 63122,N'Thiếu backup gốc của hai thủ tục WP5; từ chối rollback.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @CurrentScan nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P')),
         @OriginalScan nvarchar(max)=(SELECT Definition FROM MES.FVN_DeliveryMultiLotFifoBackup
                                      WHERE ObjectName=N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit'),
         @AppliedScan nvarchar(max)=(SELECT AppliedDefinition FROM MES.FVN_DeliveryMultiLotFifoBackup
                                     WHERE ObjectName=N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit'),
         @CurrentPicks nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_FgCombinePicks',N'P')),
         @OriginalPicks nvarchar(max)=(SELECT Definition FROM MES.FVN_DeliveryMultiLotFifoBackup
                                       WHERE ObjectName=N'MES.usp_FVN_Delivery_FgCombinePicks'),
         @AppliedPicks nvarchar(max)=(SELECT AppliedDefinition FROM MES.FVN_DeliveryMultiLotFifoBackup
                                      WHERE ObjectName=N'MES.usp_FVN_Delivery_FgCombinePicks');

 IF @CurrentScan IS NULL OR @AppliedScan IS NULL OR @CurrentScan<>@AppliedScan
    OR CHARINDEX(N'/* 314 */',@CurrentScan)=0
    THROW 63123,N'Thủ tục ScanMultiLot hiện tại không còn đúng bản vá 314; từ chối ghi đè.',1;
 IF @CurrentPicks IS NULL OR @AppliedPicks IS NULL OR @CurrentPicks<>@AppliedPicks
    OR CHARINDEX(N'/* 314 */',@CurrentPicks)=0
    THROW 63124,N'Thủ tục FgCombinePicks hiện tại không còn đúng bản vá 314; từ chối ghi đè.',1;
 IF @OriginalScan IS NULL OR @OriginalPicks IS NULL
    THROW 63125,N'Không đọc được đủ hai định nghĩa gốc từ backup 314.',1;

 IF CHARINDEX(N'CREATE PROCEDURE',@OriginalScan)>0
    SET @OriginalScan=STUFF(@OriginalScan,CHARINDEX(N'CREATE PROCEDURE',@OriginalScan),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@OriginalScan)=0
    THROW 63126,N'Backup ScanMultiLot không chứa CREATE/ALTER PROCEDURE hợp lệ.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@OriginalPicks)>0
    SET @OriginalPicks=STUFF(@OriginalPicks,CHARINDEX(N'CREATE PROCEDURE',@OriginalPicks),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@OriginalPicks)=0
    THROW 63127,N'Backup FgCombinePicks không chứa CREATE/ALTER PROCEDURE hợp lệ.',1;

 EXEC sys.sp_executesql @OriginalScan;
 EXEC sys.sp_executesql @OriginalPicks;
 DROP TABLE MES.FVN_DeliveryMultiLotFifoBackup;
 DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='314';
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
