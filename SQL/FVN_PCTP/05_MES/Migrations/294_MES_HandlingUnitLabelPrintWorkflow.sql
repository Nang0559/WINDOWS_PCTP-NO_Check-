/*
 Migration 294: controlled HU original/reprint request and print-result workflow.
 Depends on 293 (shared HU label audit table).
 SQL Server 2016 RTM / compatibility 130. No CREATE OR ALTER.
 This migration adds database procedures only. It does not change existing QR formats,
 create a new HU, change stock, or alter existing production/component print templates.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP'
    THROW 59400,N'Migration 294 chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_SchemaMigration',N'U') IS NULL
    THROW 59401,N'Thiếu MES.FVN_SchemaMigration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='293')
    THROW 59402,N'Cần migration 293 trước migration 294.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitLabelPrint',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL
    THROW 59403,N'Thiếu bảng HU hoặc bảng lịch sử in tem từ migration 293.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='294')
    THROW 59404,N'Migration 294 đã được ghi nhận; không chạy lại.',1;
GO

/* Create a durable print request. Reprint always snapshots the existing HU QR. */
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_LabelPrintRequest',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintRequest AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintRequest
    @QrPayload nvarchar(120),
    @PrintPurpose varchar(8),
    @ReprintReason varchar(20)=NULL,
    @PreviousLabelDisposition varchar(16)=NULL,
    @ReplacesLabelPrintId bigint=NULL,
    @LabelTemplateCode nvarchar(80),
    @LabelTemplateVersion nvarchar(40),
    @CopyCount int=1,
    @RequestedBy nvarchar(128),
    @IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;

    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    SET @LabelTemplateCode=NULLIF(LTRIM(RTRIM(@LabelTemplateCode)),N'');
    SET @LabelTemplateVersion=NULLIF(LTRIM(RTRIM(@LabelTemplateVersion)),N'');
    SET @RequestedBy=NULLIF(LTRIM(RTRIM(@RequestedBy)),N'');
    SET @IdempotencyKey=NULLIF(LTRIM(RTRIM(@IdempotencyKey)),N'');
    SET @PrintPurpose=UPPER(LTRIM(RTRIM(ISNULL(@PrintPurpose,''))));
    SET @ReprintReason=UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@ReprintReason,''))),''));
    SET @PreviousLabelDisposition=UPPER(NULLIF(LTRIM(RTRIM(ISNULL(@PreviousLabelDisposition,''))),''));

    IF @QrPayload IS NULL OR @LabelTemplateCode IS NULL OR @LabelTemplateVersion IS NULL
       OR @RequestedBy IS NULL OR @IdempotencyKey IS NULL OR @CopyCount IS NULL OR @CopyCount<=0
        THROW 59405,N'Thiếu QR, mẫu tem, phiên bản, người yêu cầu, khóa chống lặp hoặc số bản in không hợp lệ.',1;
    IF @PrintPurpose NOT IN('ORIGINAL','REPRINT')
        THROW 59406,N'PrintPurpose chỉ nhận ORIGINAL hoặc REPRINT.',1;
    IF @PrintPurpose='ORIGINAL' AND
       (@ReprintReason IS NOT NULL OR @PreviousLabelDisposition IS NOT NULL OR @ReplacesLabelPrintId IS NOT NULL)
        THROW 59407,N'Tem ORIGINAL không được khai báo lý do/thay thế tem cũ.',1;
    IF @PrintPurpose='REPRINT' AND
       (@ReprintReason NOT IN('DAMAGED','FADED','UNREADABLE','LOST','PRINT_ERROR','OTHER')
        OR @PreviousLabelDisposition NOT IN('REMOVED','DESTROYED','LOST','NOT_PRESENT'))
        THROW 59408,N'Tem REPRINT bắt buộc có lý do và cách xử lý tem cũ.',1;

    DECLARE @HandlingUnitId bigint;
    SELECT @HandlingUnitId=h.HandlingUnitId
    FROM MES.FVN_HandlingUnit h
    WHERE h.QrPayload=@QrPayload;

    IF @HandlingUnitId IS NULL
        THROW 59409,N'QR không ánh xạ tới Handling Unit hiện có. Không được tạo HU mới trong thao tác in lại.',1;

    IF @ReplacesLabelPrintId IS NOT NULL AND NOT EXISTS
    (
        SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint p
        WHERE p.LabelPrintId=@ReplacesLabelPrintId
          AND p.HandlingUnitId=@HandlingUnitId
          AND p.QrPayloadSnapshot=@QrPayload
          AND p.PrintStatus='PRINTED'
    )
        THROW 59410,N'Tem được thay thế không phải tem đã in thành công của cùng HU/QR.',1;

    BEGIN TRY
        BEGIN TRANSACTION;

        DECLARE @ExistingId bigint;
        SELECT @ExistingId=LabelPrintId
        FROM MES.FVN_HandlingUnitLabelPrint WITH(UPDLOCK,HOLDLOCK)
        WHERE IdempotencyKey=@IdempotencyKey;

        IF @ExistingId IS NOT NULL
        BEGIN
            IF NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_HandlingUnitLabelPrint
                WHERE LabelPrintId=@ExistingId
                  AND HandlingUnitId=@HandlingUnitId
                  AND QrPayloadSnapshot=@QrPayload
                  AND PrintPurpose=@PrintPurpose
                  AND ISNULL(ReprintReason,'')=ISNULL(@ReprintReason,'')
                  AND ISNULL(PreviousLabelDisposition,'')=ISNULL(@PreviousLabelDisposition,'')
                  AND ISNULL(ReplacesLabelPrintId,0)=ISNULL(@ReplacesLabelPrintId,0)
                  AND LabelTemplateCode=@LabelTemplateCode
                  AND LabelTemplateVersion=@LabelTemplateVersion
                  AND CopyCount=@CopyCount
                  AND RequestedBy=@RequestedBy
            )
                THROW 59411,N'IdempotencyKey đã được dùng cho yêu cầu in khác.',1;

            COMMIT TRANSACTION;
            SELECT p.*,h.SiteCode,h.ContainerCode,h.HandlingUnitStatus
            FROM MES.FVN_HandlingUnitLabelPrint p
            JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=p.HandlingUnitId
            WHERE p.LabelPrintId=@ExistingId;
            RETURN;
        END;

        INSERT MES.FVN_HandlingUnitLabelPrint
        (
            HandlingUnitId,PrintPurpose,ReprintReason,PreviousLabelDisposition,
            ReplacesLabelPrintId,QrPayloadSnapshot,LabelTemplateCode,LabelTemplateVersion,
            CopyCount,PrintStatus,RequestedBy,IdempotencyKey
        )
        VALUES
        (
            @HandlingUnitId,@PrintPurpose,@ReprintReason,@PreviousLabelDisposition,
            @ReplacesLabelPrintId,@QrPayload,@LabelTemplateCode,@LabelTemplateVersion,
            @CopyCount,'REQUESTED',@RequestedBy,@IdempotencyKey
        );

        DECLARE @LabelPrintId bigint=SCOPE_IDENTITY();
        COMMIT TRANSACTION;

        SELECT p.*,h.SiteCode,h.ContainerCode,h.HandlingUnitStatus
        FROM MES.FVN_HandlingUnitLabelPrint p
        JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=p.HandlingUnitId
        WHERE p.LabelPrintId=@LabelPrintId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* Complete exactly one pending request after the printer reports its result. */
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_LabelPrintComplete',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintComplete AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintComplete
    @LabelPrintId bigint,
    @PrintStatus varchar(12),
    @PrinterName nvarchar(128)=NULL,
    @WorkstationName nvarchar(128)=NULL,
    @FailureReason nvarchar(400)=NULL
AS
BEGIN
    SET NOCOUNT ON;
    SET XACT_ABORT ON;
    SET @PrintStatus=UPPER(LTRIM(RTRIM(ISNULL(@PrintStatus,''))));
    SET @PrinterName=NULLIF(LTRIM(RTRIM(@PrinterName)),N'');
    SET @WorkstationName=NULLIF(LTRIM(RTRIM(@WorkstationName)),N'');
    SET @FailureReason=NULLIF(LTRIM(RTRIM(@FailureReason)),N'');

    IF @LabelPrintId<=0 OR @PrintStatus NOT IN('PRINTED','FAILED','CANCELLED')
        THROW 59412,N'Thông tin kết quả in không hợp lệ.',1;
    IF @PrintStatus='PRINTED' AND @PrinterName IS NULL
        THROW 59413,N'Phải ghi nhận máy in khi xác nhận in thành công.',1;
    IF @PrintStatus='FAILED' AND @FailureReason IS NULL
        THROW 59414,N'Phải ghi nhận nguyên nhân khi in thất bại.',1;

    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @CurrentStatus varchar(12);
        SELECT @CurrentStatus=PrintStatus
        FROM MES.FVN_HandlingUnitLabelPrint WITH(UPDLOCK,HOLDLOCK)
        WHERE LabelPrintId=@LabelPrintId;
        IF @CurrentStatus IS NULL
            THROW 59415,N'Không tìm thấy yêu cầu in tem.',1;

        IF @CurrentStatus<> 'REQUESTED'
        BEGIN
            IF @CurrentStatus=@PrintStatus
            BEGIN
                COMMIT TRANSACTION;
                SELECT * FROM MES.FVN_HandlingUnitLabelPrint WHERE LabelPrintId=@LabelPrintId;
                RETURN;
            END;
            THROW 59416,N'Yêu cầu in đã kết thúc với trạng thái khác; không được ghi đè kết quả.',1;
        END;

        UPDATE MES.FVN_HandlingUnitLabelPrint
           SET PrintStatus=@PrintStatus,
               PrintedAtUtc=CASE WHEN @PrintStatus='PRINTED' THEN SYSUTCDATETIME() ELSE NULL END,
               PrinterName=@PrinterName,
               WorkstationName=@WorkstationName,
               FailureReason=CASE WHEN @PrintStatus='FAILED' THEN @FailureReason ELSE NULL END
         WHERE LabelPrintId=@LabelPrintId AND PrintStatus='REQUESTED';
        IF @@ROWCOUNT<>1
            THROW 59417,N'Trạng thái yêu cầu in đã thay đổi đồng thời; hãy tải lại lịch sử tem.',1;

        COMMIT TRANSACTION;
        SELECT * FROM MES.FVN_HandlingUnitLabelPrint WHERE LabelPrintId=@LabelPrintId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO

/* Read the audit history by the existing QR; this is not a QR-generation endpoint. */
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_LabelPrintHistory',N'P') IS NULL
    EXEC(N'CREATE PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintHistory AS BEGIN SET NOCOUNT ON; END;');
GO
ALTER PROCEDURE MES.usp_FVN_HandlingUnit_LabelPrintHistory
    @QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SET @QrPayload=NULLIF(LTRIM(RTRIM(@QrPayload)),N'');
    IF @QrPayload IS NULL THROW 59418,N'QR là bắt buộc.',1;

    SELECT p.LabelPrintId,p.PrintBatchUid,p.HandlingUnitId,p.PrintPurpose,p.ReprintReason,
           p.PreviousLabelDisposition,p.ReplacesLabelPrintId,p.QrPayloadSnapshot,
           p.LabelTemplateCode,p.LabelTemplateVersion,p.CopyCount,p.PrintStatus,
           p.RequestedBy,p.RequestedAtUtc,p.PrintedAtUtc,p.PrinterName,p.WorkstationName,
           p.FailureReason,p.IdempotencyKey
    FROM MES.FVN_HandlingUnitLabelPrint p
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=p.HandlingUnitId
    WHERE h.QrPayload=@QrPayload
    ORDER BY p.RequestedAtUtc DESC,p.LabelPrintId DESC;
END;
GO

INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
VALUES('294',N'Handling Unit original/reprint label request, completion and history procedures');
GO

SELECT MigrationVersion,MigrationName
FROM MES.FVN_SchemaMigration
WHERE MigrationVersion='294';
GO
