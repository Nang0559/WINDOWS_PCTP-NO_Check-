/* Migration 257: hủy/đổi đích phiếu phân chia; kiểu in tem FULL / CARTON / SINGLE.
   QtyPerCarton = MinCloseQty (thùng), QtyPerPallet = MaxCloseQty (pallet). Chạy sau 256. SQL Server 2016. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET QUOTED_IDENTIFIER ON; SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58800,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='256') THROW 58801,N'Cần chạy 256 trước.',1;
GO
IF COL_LENGTH(N'MES.FVN_ProductionOutputDistributionLine',N'LabelMode') IS NULL
BEGIN
    ALTER TABLE MES.FVN_ProductionOutputDistributionLine ADD LabelMode varchar(10) NOT NULL
        CONSTRAINT DF_FVN_OutputLine_LabelMode DEFAULT('FULL') WITH VALUES;
    ALTER TABLE MES.FVN_ProductionOutputDistribution ADD CancelledAtUtc datetime2(3) NULL, CancelledBy nvarchar(100) NULL, CancelReason nvarchar(400) NULL;
    ALTER TABLE MES.FVN_ProductionOutputDistributionLine DROP CONSTRAINT CK_FVN_OutputDistributionLine_Qty;
    EXEC(N'ALTER TABLE MES.FVN_ProductionOutputDistributionLine ADD CONSTRAINT CK_FVN_OutputDistributionLine_Qty CHECK
        ([LineNo]>0 AND Qty>0 AND QtyPerCarton>0 AND QtyPerPallet>0 AND LabelMode IN(''FULL'',''CARTON'',''SINGLE'')
         AND (LabelMode<>''FULL'' OR (QtyPerCarton<=9999 AND QtyPerPallet<=9999)))');
    ALTER TABLE MES.FVN_ProductionOutputDistribution DROP CONSTRAINT UQ_FVN_OutputDistribution_Execution;
    CREATE UNIQUE INDEX UX_FVN_OutputDistribution_Active ON MES.FVN_ProductionOutputDistribution(OperationExecutionId) WHERE Status='RECORDED';
END;
GO
/* Lưu lại sau khi hủy: bản đã hủy không còn chặn. */
DECLARE @d nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_Save'));
DECLARE @a nvarchar(200)=N'FROM MES.FVN_ProductionOutputDistribution WITH (UPDLOCK,HOLDLOCK)';
IF @d NOT LIKE N'%G257%'
BEGIN
    IF CHARINDEX(@a,@d)=0 THROW 58802,N'Không tìm thấy điểm sửa trong Distribution_Save.',1;
    SET @d=REPLACE(@d,@a,N'FROM (SELECT * FROM MES.FVN_ProductionOutputDistribution WITH (UPDLOCK,HOLDLOCK) WHERE Status=''RECORDED'') G257');
    SET @d=STUFF(@d,CHARINDEX(N'CREATE',@d),6,N'ALTER');
    EXEC(@d);
END;
GO
CREATE PROCEDURE MES.usp_FVN_ProductionOutputDistribution_SaveWithLabels
    @OperationExecutionId bigint,@LinesJson nvarchar(max),@ActorCode nvarchar(100),@IdempotencyKey nvarchar(180)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    BEGIN TRAN;
    EXEC MES.usp_FVN_ProductionOutputDistribution_Save @OperationExecutionId,@LinesJson,@ActorCode,@IdempotencyKey;
    UPDATE l SET LabelMode=j.LabelMode,
        QtyPerCarton=CASE WHEN j.LabelMode='SINGLE' THEN CONVERT(int,l.Qty) ELSE l.QtyPerCarton END,
        QtyPerPallet=CASE WHEN j.LabelMode='FULL' THEN l.QtyPerPallet ELSE CONVERT(int,l.Qty) END
    FROM MES.FVN_ProductionOutputDistribution d
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionId=d.DistributionId
    JOIN OPENJSON(@LinesJson) WITH([LineNo] int '$.lineNo',LabelMode varchar(10) '$.labelMode') j ON j.[LineNo]=l.[LineNo]
    WHERE d.OperationExecutionId=@OperationExecutionId AND d.Status='RECORDED' AND j.LabelMode IS NOT NULL
      AND NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputPalletVoucher v WHERE v.DistributionLineId=l.DistributionLineId);
    COMMIT;
END;
GO
CREATE PROCEDURE MES.usp_FVN_ProductionOutputDistribution_Cancel
    @OperationExecutionId bigint,@Reason nvarchar(400),@ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58803,N'Bắt buộc nhập lý do hủy.',1;
    BEGIN TRAN;
    DECLARE @Id bigint=(SELECT DistributionId FROM MES.FVN_ProductionOutputDistribution WITH(UPDLOCK,HOLDLOCK)
                        WHERE OperationExecutionId=@OperationExecutionId AND Status='RECORDED');
    IF @Id IS NULL THROW 58804,N'Không có phân chia còn hiệu lực.',1;
    IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputDistributionLine l WITH(UPDLOCK,HOLDLOCK)
              WHERE l.DistributionId=@Id AND (l.ReceivedQty>0 OR EXISTS(SELECT 1 FROM MES.FVN_ProductionOutputReceipt r
                    WHERE r.DistributionLineId=l.DistributionLineId AND r.ReceiptStatus<>'CANCELLED')))
        THROW 58805,N'Kho đã nhận hàng của lần phân chia này; không thể hủy.',1;
    UPDATE h SET HandlingUnitStatus='VOID'
    FROM MES.FVN_HandlingUnit h
    JOIN MES.FVN_ProductionOutputCarton c ON c.HandlingUnitId=h.HandlingUnitId
    JOIN MES.FVN_ProductionOutputPallet p ON p.PalletId=c.PalletId
    JOIN MES.FVN_ProductionOutputPalletVoucher v ON v.VoucherId=p.VoucherId
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    WHERE l.DistributionId=@Id;
    UPDATE v SET PackageStatus='CANCELLED'
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    WHERE l.DistributionId=@Id;
    UPDATE MES.FVN_ProductionOutputDistribution
       SET Status='CANCELLED',CancelledAtUtc=SYSUTCDATETIME(),CancelledBy=@ActorCode,CancelReason=@Reason
     WHERE DistributionId=@Id;
    COMMIT;
END;
GO
CREATE PROCEDURE MES.usp_FVN_ProductionOutput_ResolveScan @SiteCode nvarchar(30),@Qr nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT v.QrPayload AS VoucherQr,h.QrPayload AS CartonQr
    FROM MES.FVN_ProductionOutputPalletVoucher v
    JOIN MES.FVN_ProductionOutputDistributionLine l ON l.DistributionLineId=v.DistributionLineId
    JOIN MES.FVN_ProductionOutputPallet p ON p.VoucherId=v.VoucherId
    JOIN MES.FVN_ProductionOutputCarton c ON c.PalletId=p.PalletId
    JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=c.HandlingUnitId
    WHERE v.SiteCode=@SiteCode AND v.PackageStatus<>'CANCELLED'
      AND ((l.LabelMode='CARTON' AND h.QrPayload=@Qr) OR (l.LabelMode='SINGLE' AND @Qr IN(v.QrPayload,p.QrPayload)));
END;
GO
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('257',N'Production output: cancel/replace voucher, label mode');
GO
