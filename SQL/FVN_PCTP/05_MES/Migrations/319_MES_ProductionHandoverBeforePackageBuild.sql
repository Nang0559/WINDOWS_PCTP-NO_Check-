/*
 Migration 319: confirm FG handover before creating physical cartons and labels.
 Prerequisites: 251 (package builder) and 254 (package state / handover / receipt guards).
 SQL Server 2016 compatible; procedures are altered in separate batches. No existing package or receipt rows are deleted.

 New sequence:
   1. Save output distribution (allocation only; no HU/package/label creation).
   2. Confirm handover to FG warehouse (recorded on distribution header).
   3. PackageBuild may create pallet/carton/HU identities only after handover.
   4. Print labels.
   5. Warehouse receives the handed-over packages through migration 252.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET ANSI_NULLS ON;
SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 61830,N'Migration 319 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 61831,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='251')
 OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='254')
    THROW 61832,N'Cần migrations 251 và 254 trước migration 319.',1;
IF OBJECT_ID(N'MES.FVN_ProductionOutputDistribution',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputPalletVoucher',N'U') IS NULL
 OR OBJECT_ID(N'MES.FVN_ProductionOutputDistributionLine',N'U') IS NULL
 OR OBJECT_ID(N'MES.usp_FVN_ProductionOutput_PackageState',N'P') IS NULL
    THROW 61833,N'Thiếu nền phân chia sản lượng / package.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='319')
    THROW 61834,N'Migration 319 đã được ghi nhận; không chạy lại.',1;
GO

IF COL_LENGTH(N'MES.FVN_ProductionOutputDistribution',N'HandedOverAtUtc') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputDistribution ADD HandedOverAtUtc datetime2(3) NULL;
GO
IF COL_LENGTH(N'MES.FVN_ProductionOutputDistribution',N'HandedOverBy') IS NULL
    ALTER TABLE MES.FVN_ProductionOutputDistribution ADD HandedOverBy nvarchar(100) NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints
              WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionOutputDistribution')
                AND name=N'CK_FVN_OutputDistribution_HandoverPair')
    ALTER TABLE MES.FVN_ProductionOutputDistribution WITH CHECK
        ADD CONSTRAINT CK_FVN_OutputDistribution_HandoverPair
        CHECK((HandedOverAtUtc IS NULL AND HandedOverBy IS NULL)
           OR (HandedOverAtUtc IS NOT NULL AND HandedOverBy IS NOT NULL));
GO

/* Backfill only when every existing package voucher has an explicit handover record. */
;WITH Evidence AS
(
    SELECT d.DistributionId,COUNT(*) AS LineCount,
           COUNT(v.VoucherId) AS VoucherCount,
           COUNT(v.HandedOverAtUtc) AS HandedOverCount,
           MIN(v.HandedOverAtUtc) AS HandedOverAtUtc,
           MAX(v.HandedOverAtUtc) AS MaxHandedOverAtUtc,
           MIN(v.HandedOverBy) AS HandedOverBy,
           MAX(v.HandedOverBy) AS MaxHandedOverBy
    FROM MES.FVN_ProductionOutputDistribution d
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
    LEFT JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.DistributionLineId=l.DistributionLineId
    WHERE d.Status='RECORDED'
    GROUP BY d.DistributionId
)
UPDATE d
   SET HandedOverAtUtc=e.HandedOverAtUtc,HandedOverBy=e.HandedOverBy
FROM MES.FVN_ProductionOutputDistribution d
JOIN Evidence e ON e.DistributionId=d.DistributionId
WHERE d.HandedOverAtUtc IS NULL
  AND e.LineCount>0
  AND e.VoucherCount=e.LineCount
  AND e.HandedOverCount=e.LineCount
  AND e.HandedOverAtUtc IS NOT NULL
  AND e.HandedOverBy IS NOT NULL
  AND e.HandedOverAtUtc=e.MaxHandedOverAtUtc
  AND e.HandedOverBy=e.MaxHandedOverBy;
GO

/* Package identities can no longer be created until the parent distribution is handed over. */
IF OBJECT_ID(N'MES.TR_FVN_OutputVoucher_RequireHandover',N'TR') IS NOT NULL
    DROP TRIGGER MES.TR_FVN_OutputVoucher_RequireHandover;
GO
CREATE TRIGGER MES.TR_FVN_OutputVoucher_RequireHandover
ON MES.FVN_ProductionOutputPalletVoucher
AFTER INSERT
AS
BEGIN
    SET NOCOUNT ON;

    IF EXISTS
    (
        SELECT 1
        FROM inserted i
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=i.DistributionLineId
        JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
        WHERE d.Status<>'RECORDED' OR d.HandedOverAtUtc IS NULL OR d.HandedOverBy IS NULL
    )
        THROW 61835,N'Chưa xác nhận bàn giao thành phẩm cho kho. Không được tạo thùng/HU hoặc tem trước bước bàn giao.',1;

    UPDATE v
       SET HandedOverAtUtc=d.HandedOverAtUtc,
           HandedOverBy=d.HandedOverBy
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN inserted i ON i.VoucherId=v.VoucherId
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId;
END;
GO

/* HANDOVER is now a production-to-warehouse event, not a post-print state. PRINTED remains post-build. */
ALTER PROCEDURE MES.usp_FVN_ProductionOutput_PackageState
    @OperationExecutionId bigint,
    @Action varchar(10),
    @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @Action=UPPER(LTRIM(RTRIM(ISNULL(@Action,''))));
    SET @ActorCode=NULLIF(LTRIM(RTRIM(@ActorCode)),N'');
    IF @OperationExecutionId IS NULL OR @OperationExecutionId<=0 OR @ActorCode IS NULL
        THROW 61836,N'OperationExecutionId và ActorCode là bắt buộc.',1;
    IF @Action NOT IN('PRINTED','HANDOVER')
        THROW 61837,N'Action chỉ nhận PRINTED hoặc HANDOVER.',1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @DistributionId bigint,@Status varchar(16),@Site nvarchar(30),
                @HandedOverAtUtc datetime2(3),@HandedOverBy nvarchar(100),
                @LineCount int,@VoucherCount int;

        SELECT @DistributionId=DistributionId,@Status=Status,@Site=SiteCode,
               @HandedOverAtUtc=HandedOverAtUtc,@HandedOverBy=HandedOverBy
        FROM MES.FVN_ProductionOutputDistribution WITH(UPDLOCK,HOLDLOCK)
        WHERE OperationExecutionId=@OperationExecutionId;

        IF @DistributionId IS NULL OR @Status<>'RECORDED'
            THROW 61838,N'Không tìm thấy phân chia sản lượng đang hoạt động để bàn giao/in.',1;

        SELECT @LineCount=COUNT(*)
        FROM MES.FVN_ProductionOutputDistributionLine WITH(UPDLOCK,HOLDLOCK)
        WHERE DistributionId=@DistributionId;

        IF ISNULL(@LineCount,0)=0
            THROW 61839,N'Phân chia không có dòng hàng; không thể bàn giao hoặc in tem.',1;

        IF @Action='HANDOVER'
        BEGIN
            IF @HandedOverAtUtc IS NULL
            BEGIN
                UPDATE MES.FVN_ProductionOutputDistribution
                   SET HandedOverAtUtc=SYSUTCDATETIME(),HandedOverBy=@ActorCode
                 WHERE DistributionId=@DistributionId AND Status='RECORDED'
                   AND HandedOverAtUtc IS NULL;
                IF @@ROWCOUNT<>1
                    THROW 61840,N'Không ghi nhận được sự kiện bàn giao; hãy tải lại chứng từ.',1;
            END;

            UPDATE v
               SET HandedOverAtUtc=COALESCE(v.HandedOverAtUtc,d.HandedOverAtUtc),
                   HandedOverBy=COALESCE(v.HandedOverBy,d.HandedOverBy)
            FROM MES.FVN_ProductionOutputPalletVoucher v
            JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
            JOIN MES.FVN_ProductionOutputDistribution d ON d.DistributionId=l.DistributionId
            WHERE d.DistributionId=@DistributionId;

            COMMIT TRANSACTION;
            SELECT @OperationExecutionId AS OperationExecutionId,'HANDED_OVER' AS ResultCode,
                   d.HandedOverAtUtc,d.HandedOverBy,d.SiteCode
            FROM MES.FVN_ProductionOutputDistribution d
            WHERE d.DistributionId=@DistributionId;
            RETURN;
        END;

        SELECT @VoucherCount=COUNT(*)
        FROM MES.FVN_ProductionOutputPalletVoucher v
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
        WHERE l.DistributionId=@DistributionId;

        IF @HandedOverAtUtc IS NULL OR @HandedOverBy IS NULL
            THROW 61841,N'Phải xác nhận bàn giao cho kho trước khi in tem thùng/pallet.',1;
        IF @VoucherCount<>@LineCount
            THROW 61842,N'Chưa tạo đủ package cho các dòng phân chia sau khi bàn giao.',1;
        IF EXISTS
        (
            SELECT 1
            FROM MES.FVN_ProductionOutputPalletVoucher v
            JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
            WHERE l.DistributionId=@DistributionId
              AND (v.PackageStatus='CANCELLED' OR v.HandedOverAtUtc IS NULL)
        )
            THROW 61843,N'Package đã hủy hoặc chưa ghi nhận bàn giao; không thể xác nhận in.',1;

        UPDATE v
           SET PackageStatus='PRINTED',PrintedAtUtc=SYSUTCDATETIME(),PrintedBy=@ActorCode
        FROM MES.FVN_ProductionOutputPalletVoucher v
        JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
        WHERE l.DistributionId=@DistributionId
          AND v.PackageStatus<>'CANCELLED';

        COMMIT TRANSACTION;
        SELECT @OperationExecutionId AS OperationExecutionId,'PRINTED' AS ResultCode,
               @VoucherCount AS VoucherCount,@Site AS SiteCode;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('319',N'Confirm FG handover before production package/HU creation and label printing');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='319';
GO
