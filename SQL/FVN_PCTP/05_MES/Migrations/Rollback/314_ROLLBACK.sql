/* Rollback 314: restore exact original multi-LOT delivery scan procedure definition.
   No business data is changed by migration 314; it only changes cursor ordering. */
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 63120,N'Rollback 314 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='314')
 THROW 63121,N'Migration 314 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_DeliveryMultiLotFifoBackup',N'U') IS NULL
 OR COL_LENGTH(N'MES.FVN_DeliveryMultiLotFifoBackup',N'AppliedDefinition') IS NULL
 OR (SELECT COUNT(*) FROM MES.FVN_DeliveryMultiLotFifoBackup WHERE ObjectName=N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit')<>1
 THROW 63122,N'Thiếu backup gốc của thủ tục quét HU nhiều LOT; từ chối rollback.',1;
BEGIN TRY
 BEGIN TRANSACTION;
 DECLARE @Current nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',N'P')),
         @Original nvarchar(max)=(SELECT Definition FROM MES.FVN_DeliveryMultiLotFifoBackup
                                  WHERE ObjectName=N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit'),
         @Applied nvarchar(max)=(SELECT AppliedDefinition FROM MES.FVN_DeliveryMultiLotFifoBackup
                                 WHERE ObjectName=N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit');
 IF @Current IS NULL OR @Applied IS NULL OR @Current<>@Applied OR CHARINDEX(N'/* 314 */',@Current)=0
    THROW 63123,N'Thủ tục hiện tại không còn đúng bản vá 314; từ chối ghi đè.',1;
 IF @Original IS NULL THROW 63124,N'Không đọc được định nghĩa gốc từ backup 314.',1;
 IF CHARINDEX(N'CREATE PROCEDURE',@Original)>0
    SET @Original=STUFF(@Original,CHARINDEX(N'CREATE PROCEDURE',@Original),6,N'ALTER');
 ELSE IF CHARINDEX(N'ALTER PROCEDURE',@Original)=0
    THROW 63125,N'Backup 314 không chứa CREATE/ALTER PROCEDURE hợp lệ.',1;
 EXEC sys.sp_executesql @Original;
 DROP TABLE MES.FVN_DeliveryMultiLotFifoBackup;
 DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='314';
 COMMIT TRANSACTION;
END TRY
BEGIN CATCH
 IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
 THROW;
END CATCH;
GO
