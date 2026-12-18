/*
 Migration 370: route MES.usp_FVN_HandlingUnit_Create through the shared HU QR allocator.
 - Covers FG, WIP and component MaterialLot rows.
 - Keeps FVN-HU:<GUID> when the relevant canonical prefix is not enabled.
 - Does not consume a tem number while canonical emission is disabled.
 - Preserves the existing transaction requirement when canonical emission is enabled.
 - Does not change HU identity, container code, status, or result shape.
 Requires 350 (shared allocator) and 369 (split writers already routed).
 SQL Server 2016. Forward-only repair; do not edit historical migrations.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64930,N'Migration 370 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='370') RETURN;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='350')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='369')
    THROW 64931,N'Cần migrations 350 và 369 trước migration 370.',1;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AllocateQr',N'P') IS NULL
    THROW 64932,N'Thiếu MES.usp_FVN_HandlingUnit_AllocateQr.',1;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Create',N'P') IS NULL
    THROW 64933,N'Thiếu MES.usp_FVN_HandlingUnit_Create.',1;
IF OBJECT_ID(N'dbo.FVN_QrPrefix',N'U') IS NULL
    THROW 64934,N'Thiếu dbo.FVN_QrPrefix.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    DECLARE @d nvarchar(max),@old nvarchar(max),@new nvarchar(max),@occ int,@p int;
    SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Create',N'P'));
    IF @d IS NULL THROW 64935,N'Không đọc được định nghĩa usp_FVN_HandlingUnit_Create.',1;

    IF CHARINDEX(N'/* 370_HU_CREATE_ALLOCATOR */',@d)=0
    BEGIN
        /* Add allocator output variables while retaining the procedure's existing local naming. */
        SET @old=N'DECLARE @Lot353 nvarchar(120),@Kind353 varchar(20),@Tem353 int,@Qr353 nvarchar(120);';
        SET @new=N'DECLARE @Lot353 nvarchar(120),@Kind353 varchar(20),@Merged353 nvarchar(120),@AllocatedQr353 nvarchar(120),@Tem353 int; /* 370_HU_CREATE_ALLOCATOR */';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64936,N'Không khớp duy nhất khai báo biến LOT trong HandlingUnit_Create.',1;
        SET @d=REPLACE(@d,@old,@new);

        /* Map all non-FG/WIP material lots to the COMPONENT prefix family. */
        SET @old=N'CASE LotType WHEN ''FG'' THEN ''FG'' WHEN ''WIP'' THEN ''WIP'' END';
        SET @new=N'CASE LotType WHEN ''FG'' THEN ''FG'' WHEN ''WIP'' THEN ''WIP'' ELSE ''COMPONENT'' END';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64937,N'Không khớp duy nhất ánh xạ LotType trong HandlingUnit_Create.',1;
        SET @d=REPLACE(@d,@old,@new);

        /* Replace the direct sequence/build path with the shared allocator. */
        SET @old=N'IF EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE Kind=@Kind353 AND IsLegacy=0 AND IsEmitted=1)
        BEGIN
            IF @@TRANCOUNT=0 THROW 65310,N''Cấp số tem phải chạy trong giao dịch.'',1;
            EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@Lot353,@TemNo=@Tem353 OUTPUT;
            SET @Qr353=MES.ufn_FVN_BuildTemQr(@Kind353,@Lot353,@Tem353);
            IF @Qr353 IS NULL THROW 65311,N''Mã lô không dựng được QR tem (rỗng hoặc có ký tự |).' ',1;
            SET @QrPayload=@Qr353;
        END;';
        /* Normalize the one known punctuation spacing in the live THROW text before matching. */
        IF CHARINDEX(@old,@d)=0
        BEGIN
            SET @old=N'IF EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE Kind=@Kind353 AND IsLegacy=0 AND IsEmitted=1)
        BEGIN
            IF @@TRANCOUNT=0 THROW 65310,N''Cấp số tem phải chạy trong giao dịch.'',1;
            EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@Lot353,@TemNo=@Tem353 OUTPUT;
            SET @Qr353=MES.ufn_FVN_BuildTemQr(@Kind353,@Lot353,@Tem353);
            IF @Qr353 IS NULL THROW 65311,N''Mã lô không dựng được QR tem (rỗng hoặc có ký tự |).' ',1;
            SET @QrPayload=@Qr353;
        END;';
        END;
        SET @new=N'IF EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE Kind=@Kind353 AND IsLegacy=0 AND IsEmitted=1)
        BEGIN
            IF @@TRANCOUNT=0 THROW 65310,N''Cấp số tem phải chạy trong giao dịch.'',1;
            SET @Merged353=NULL; SET @AllocatedQr353=NULL; SET @Tem353=NULL;
            EXEC MES.usp_FVN_HandlingUnit_AllocateQr
                @SiteCode=@SiteCode,@OperationId=NULL,@LotType=@Kind353,@LotCode=@Lot353,
                @MergedLotCode=@Merged353 OUTPUT,@QrPayload=@AllocatedQr353 OUTPUT,@TemNo=@Tem353 OUTPUT;
            IF @AllocatedQr353 IS NOT NULL SET @QrPayload=@AllocatedQr353;
        END;';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64938,N'Không khớp duy nhất đoạn cấp QR cũ trong HandlingUnit_Create; dừng để tránh vá sai.',1;
        SET @d=REPLACE(@d,@old,@new);

        /* OBJECT_DEFINITION returns CREATE PROCEDURE even when the source was originally ALTER. */
        SET @p=CHARINDEX(N'CREATE PROCEDURE',UPPER(@d));
        IF @p>0 SET @d=STUFF(@d,@p,6,N'ALTER');
        ELSE
        BEGIN
            SET @p=CHARINDEX(N'CREATE PROC',UPPER(@d));
            IF @p>0 SET @d=STUFF(@d,@p,6,N'ALTER');
            ELSE IF CHARINDEX(N'ALTER PROCEDURE',UPPER(@d))=0 AND CHARINDEX(N'ALTER PROC',UPPER(@d))=0
                THROW 64939,N'Không nhận ra CREATE/ALTER trong HandlingUnit_Create.',1;
        END;
        EXEC sys.sp_executesql @d;
    END;

    DECLARE @after nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Create',N'P'));
    IF CHARINDEX(N'/* 370_HU_CREATE_ALLOCATOR */',ISNULL(@after,N''))=0
        THROW 64940,N'Thiếu marker allocator sau khi vá HandlingUnit_Create.',1;
    IF CHARINDEX(N'usp_FVN_Tem_NextTemNo',ISNULL(@after,N''))>0
       OR CHARINDEX(N'ufn_FVN_BuildTemQr',ISNULL(@after,N''))>0
        THROW 64941,N'HandlingUnit_Create vẫn còn đường cấp STT/QR trực tiếp.',1;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('370',N'HandlingUnit_Create shared QR allocator');

    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='370';
GO
