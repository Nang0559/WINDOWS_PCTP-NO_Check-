/*
 Migration 176: MES delivery scan follows the 3-layer part model and keeps the scanned customer label.
 SQL Server 2016 RTM / compatibility level 130. Apply after 175 in FVN_PCTP.

 1. MES.usp_FVN_Delivery_ScanAndAllocate: the customer-label PartNo is also accepted when it equals the line CustomerPartNo
    ignoring '-' and spaces, or when MES.fn_FVN_DeliveryPartCheck (Cross Reference -> Sales Part -> Inventory Part, migration 104)
    returns MATCH for the line FactoryPartNo. Every previously accepted value stays accepted; error 58347 is unchanged.
    The procedure is patched in place so the LOT filters of 166/172 are preserved.
 2. MES.FVN_DeliveryScan.CustomerQrPayload + MES.usp_FVN_Delivery_SetScanCustomerLabel: the scan grid shows what was read.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 59300,N'Migration 176 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='104') THROW 59301,N'Phải có migration 104 trước migration 176.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='172') THROW 59302,N'Phải có migration 172 trước migration 176.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='175') THROW 59303,N'Phải có migration 175 trước migration 176.',1;
GO
IF COL_LENGTH(N'MES.FVN_DeliveryScan',N'CustomerQrPayload') IS NULL
    ALTER TABLE MES.FVN_DeliveryScan ADD CustomerQrPayload nvarchar(1000) NULL;
GO
IF OBJECT_ID(N'MES.usp_FVN_Delivery_SetScanCustomerLabel',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_Delivery_SetScanCustomerLabel AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Delivery_SetScanCustomerLabel
    @DeliverySessionId uniqueidentifier,
    @DeliveryScanId bigint,
    @CustomerQrPayload nvarchar(1000)
AS
BEGIN
    SET NOCOUNT ON;
    /* First label wins: an idempotent retry of the same FCC QR must not rewrite the trace. */
    UPDATE MES.FVN_DeliveryScan
       SET CustomerQrPayload=@CustomerQrPayload
     WHERE DeliverySessionId=@DeliverySessionId AND DeliveryScanId=@DeliveryScanId AND CustomerQrPayload IS NULL;
END;
GO
BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @Definition nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P')),
            @Needle nvarchar(100)=N'IF @ParsedPartNo IS NOT NULL',
            @Replacement nvarchar(max);

    IF @Definition IS NULL THROW 59304,N'Không đọc được định nghĩa Delivery_ScanAndAllocate.',1;

    IF CHARINDEX(N'fn_FVN_DeliveryPartCheck',@Definition)=0
    BEGIN
        IF (DATALENGTH(@Definition)-DATALENGTH(REPLACE(@Definition,@Needle,N'')))/DATALENGTH(@Needle)<>1
           OR CHARINDEX(N'THROW 58347',@Definition)=0
            THROW 59305,N'Không khớp anchor kiểm PartNo tem khách (migration 162). Dừng để tránh sửa nhầm procedure.',1;

        SET @Replacement=N'IF @ParsedPartNo IS NOT NULL
           AND UPPER(REPLACE(REPLACE(@ParsedPartNo,N''-'',N''''),N'' '',N''''))
               <> UPPER(REPLACE(REPLACE(ISNULL(@CustomerPartNo,N''''),N''-'',N''''),N'' '',N''''))
           AND NOT EXISTS
               (
                   SELECT 1
                   FROM MES.FVN_DeliverySession sTier
                   CROSS APPLY MES.fn_FVN_DeliveryPartCheck(sTier.SiteCode,sTier.CustomerNo,@ParsedPartNo,@PartNo) kTier
                   WHERE sTier.DeliverySessionId=@DeliverySessionId AND kTier.CheckStatus=''MATCH''
               )';
        SET @Definition=REPLACE(@Definition,@Needle,@Replacement);

        IF CHARINDEX(N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)>0
            SET @Definition=REPLACE(@Definition,N'CREATE PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
        ELSE IF CHARINDEX(N'CREATE   PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)>0
            SET @Definition=REPLACE(@Definition,N'CREATE   PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate');
        IF CHARINDEX(N'ALTER PROCEDURE MES.usp_FVN_Delivery_ScanAndAllocate',@Definition)=0
            THROW 59306,N'Không chuyển được định nghĩa sang ALTER PROCEDURE.',1;

        EXEC sys.sp_executesql @Definition;
    END;

    IF CHARINDEX(N'fn_FVN_DeliveryPartCheck',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_Delivery_ScanAndAllocate',N'P')))=0
        THROW 59307,N'Post-check migration 176 thất bại; không ghi ledger.',1;

    IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='176')
        INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
        VALUES('176',N'Delivery scan: 3-layer customer part check and stored customer label');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='176';
GO
