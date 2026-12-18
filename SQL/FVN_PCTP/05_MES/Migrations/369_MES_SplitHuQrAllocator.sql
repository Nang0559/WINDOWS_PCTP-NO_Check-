/*
 Migration 369: route both live split writers through the shared HU QR allocator.
 - FG split: allocator respects FG emit switch and preserves source MergedLotCode (including GH-).
 - Component remainder split: allocator respects COMPONENT emit switch and preserves source MergedLotCode.
 - With canonical emission disabled, both procedures retain FVN-HU:<GUID> and do not consume a tem number.
 - Quantity, idempotency, repack/split genealogy and event behavior are unchanged.
 Requires 350 (shared allocator), 362 (FG split baseline) and 368.
 SQL Server 2016. Forward-only repair; do not edit historical migrations.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 64900,N'Migration 369 chỉ chạy trong FVN_PCTP.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='369') RETURN;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='350')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='362')
   OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='368')
    THROW 64901,N'Cần migrations 350, 362 và 368 trước migration 369.',1;
IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_AllocateQr',N'P') IS NULL
   OR COL_LENGTH(N'MES.FVN_HandlingUnit',N'MergedLotCode') IS NULL
    THROW 64902,N'Thiếu shared allocator hoặc cột MergedLotCode trên MES.FVN_HandlingUnit.',1;
IF OBJECT_ID(N'MES.usp_FVN_FgHU_SplitMulti',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ComponentTem_Split',N'P') IS NULL
    THROW 64903,N'Thiếu một trong hai procedure split cần vá.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;
    DECLARE @d nvarchar(max), @old nvarchar(max), @new nvarchar(max), @occ int, @p int;

    /* ---------- FG split ---------- */
    SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgHU_SplitMulti',N'P'));
    IF @d IS NULL THROW 64904,N'Không đọc được định nghĩa usp_FVN_FgHU_SplitMulti.',1;
    IF CHARINDEX(N'/* 369_FG_ALLOCATOR */',@d)=0
    BEGIN
        SET @old=N'DECLARE @HuId bigint,@PartNo nvarchar(100),@LotId bigint,@LotNo nvarchar(120),@Prod nvarchar(120),@Eff decimal(19,6),                  '+
                 N'@Free bit,@Rows int,@LotType varchar(12);';
        SET @new=N'DECLARE @HuId bigint,@SourceMergedLotCode nvarchar(120),@PartNo nvarchar(100),@LotId bigint,@LotNo nvarchar(120),@Prod nvarchar(120),@Eff decimal(19,6),'+
                 N'@Free bit,@Rows int,@LotType varchar(12);';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64905,N'Không khớp duy nhất khai báo biến trong FG split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @old=N'SELECT @HuId=h.HandlingUnitId FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK) WHERE h.SiteCode=@SiteCode AND h.QrPayload=@SourceQrPayload;';
        SET @new=N'SELECT @HuId=h.HandlingUnitId,@SourceMergedLotCode=h.MergedLotCode FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK) WHERE h.SiteCode=@SiteCode AND h.QrPayload=@SourceQrPayload;';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64906,N'Không khớp duy nhất truy vấn HU nguồn trong FG split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @old=N'DECLARE @Seq int=2,@Qty decimal(19,6),@OpId bigint,@SrcLine bigint,@Uid uniqueidentifier,@Code nvarchar(80),@Qr nvarchar(120),'+
                 N'@TgtHu bigint,@TgtLine bigint;';
        SET @new=N'DECLARE @Seq int=2,@Qty decimal(19,6),@OpId bigint,@SrcLine bigint,@Uid uniqueidentifier,@Code nvarchar(80),@Qr nvarchar(120),'+
                 N'@AllocatedMergedLotCode nvarchar(120),@AllocatedQr nvarchar(120),@TemNo int,@ChildMergedLotCode nvarchar(120),@QrLotCode nvarchar(120),'+
                 N'@TgtHu bigint,@TgtLine bigint; /* 369_FG_ALLOCATOR */';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64907,N'Không khớp duy nhất khai báo vòng lặp trong FG split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @old=N'DECLARE @Tem362 int; EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@Tem362 OUTPUT; SET @Qr=COALESCE(MES.ufn_FVN_BuildTemQr(''FG'',@LotNo,@Tem362),@Qr);';
        SET @new=N'SET @ChildMergedLotCode=@SourceMergedLotCode; SET @QrLotCode=COALESCE(@SourceMergedLotCode,@LotNo); SET @AllocatedMergedLotCode=NULL; SET @AllocatedQr=NULL; SET @TemNo=NULL; '+
                 N'EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@SiteCode,@OperationId=NULL,@LotType=''FG'','+
                 N'@LotCode=@QrLotCode,@MergedLotCode=@AllocatedMergedLotCode OUTPUT,'+
                 N'@QrPayload=@AllocatedQr OUTPUT,@TemNo=@TemNo OUTPUT; IF @AllocatedQr IS NOT NULL SET @Qr=@AllocatedQr;';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64908,N'Không khớp duy nhất đoạn cấp QR cũ trong FG split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @old=N'CreatedBy,SealedBy,SealedAtUtc)';
        SET @new=N'CreatedBy,SealedBy,SealedAtUtc,MergedLotCode)';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64909,N'Không khớp duy nhất danh sách cột INSERT HU trong FG split.',1;
        SET @d=REPLACE(@d,@old,@new);
        SET @old=N'VALUES(@Uid,@SiteCode,@Code,@Qr,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME());';
        SET @new=N'VALUES(@Uid,@SiteCode,@Code,@Qr,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME(),@ChildMergedLotCode);';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64910,N'Không khớp duy nhất VALUES INSERT HU trong FG split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @p=CHARINDEX(N'CREATE PROCEDURE',UPPER(@d));
        IF @p>0 SET @d=STUFF(@d,@p,6,N'ALTER');
        ELSE
        BEGIN
            SET @p=CHARINDEX(N'CREATE PROC',UPPER(@d));
            IF @p>0 SET @d=STUFF(@d,@p,6,N'ALTER');
            ELSE IF CHARINDEX(N'ALTER PROCEDURE',UPPER(@d))=0 AND CHARINDEX(N'ALTER PROC',UPPER(@d))=0
                THROW 64911,N'Không nhận ra CREATE/ALTER trong FG split.',1;
        END;
        EXEC sys.sp_executesql @d;
    END;

    /* ---------- Component remainder split ---------- */
    SET @d=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentTem_Split',N'P'));
    IF @d IS NULL THROW 64912,N'Không đọc được định nghĩa usp_FVN_ComponentTem_Split.',1;
    IF CHARINDEX(N'/* 369_COMPONENT_ALLOCATOR */',@d)=0
    BEGIN
        SET @old=N'DECLARE @HuId bigint, @HuSite nvarchar(30), @HuStatus varchar(16), @Container nvarchar(80);';
        SET @new=N'DECLARE @HuId bigint, @HuSite nvarchar(30), @HuStatus varchar(16), @Container nvarchar(80), @SourceMergedLotCode nvarchar(120);';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64913,N'Không khớp duy nhất khai báo biến HU nguồn trong ComponentTem_Split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @old=N'SELECT @HuId = HandlingUnitId, @HuSite = SiteCode, @HuStatus = HandlingUnitStatus, @Container = ContainerCode';
        SET @new=N'SELECT @HuId = HandlingUnitId, @HuSite = SiteCode, @HuStatus = HandlingUnitStatus, @Container = ContainerCode, @SourceMergedLotCode = MergedLotCode';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64914,N'Không khớp duy nhất SELECT HU nguồn trong ComponentTem_Split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @old=N'DECLARE @i int = 1, @qty decimal(19,6), @uid uniqueidentifier, @child bigint;';
        SET @new=N'DECLARE @i int = 1, @qty decimal(19,6), @uid uniqueidentifier, @child bigint,'+
                 N' @AllocatedMergedLotCode nvarchar(120), @AllocatedQr nvarchar(120), @TemNo int, @ChildQr nvarchar(120), @QrLotCode nvarchar(120); /* 369_COMPONENT_ALLOCATOR */';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64915,N'Không khớp duy nhất khai báo vòng lặp ComponentTem_Split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @old=N'SET @uid = NEWID();';
        SET @new=N'SET @uid = NEWID(); SET @ChildQr=N''FVN-HU:'' + CONVERT(nvarchar(36),@uid); '+
                 N'SET @QrLotCode=COALESCE(@SourceMergedLotCode,@LotNo); SET @AllocatedMergedLotCode=NULL; SET @AllocatedQr=NULL; SET @TemNo=NULL; '+
                 N'EXEC MES.usp_FVN_HandlingUnit_AllocateQr @SiteCode=@SiteCode,@OperationId=NULL,@LotType=''RAW'','+
                 N'@LotCode=@QrLotCode,@MergedLotCode=@AllocatedMergedLotCode OUTPUT,'+
                 N'@QrPayload=@AllocatedQr OUTPUT,@TemNo=@TemNo OUTPUT; IF @AllocatedQr IS NOT NULL SET @ChildQr=@AllocatedQr;';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64916,N'Không khớp duy nhất điểm tạo child HU trong ComponentTem_Split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @old=N'QrPayload, HandlingUnitType, HandlingUnitStatus, CreatedBy, SealedBy, SealedAtUtc)';
        SET @new=N'QrPayload, HandlingUnitType, HandlingUnitStatus, CreatedBy, SealedBy, SealedAtUtc, MergedLotCode)';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64917,N'Không khớp duy nhất danh sách cột INSERT HU trong ComponentTem_Split.',1;
        SET @d=REPLACE(@d,@old,@new);
        SET @old=N'N''FVN-HU:'' + CONVERT(nvarchar(36), @uid), ''BOX'', ''SEALED'', @Actor, @Actor, SYSUTCDATETIME());';
        SET @new=N'@ChildQr, ''BOX'', ''SEALED'', @Actor, @Actor, SYSUTCDATETIME(), @SourceMergedLotCode);';
        SET @occ=(LEN(@d)-LEN(REPLACE(@d,@old,N'')))/NULLIF(LEN(@old),0);
        IF ISNULL(@occ,0)<>1 THROW 64918,N'Không khớp duy nhất VALUES INSERT HU trong ComponentTem_Split.',1;
        SET @d=REPLACE(@d,@old,@new);

        SET @p=CHARINDEX(N'CREATE PROCEDURE',UPPER(@d));
        IF @p>0 SET @d=STUFF(@d,@p,6,N'ALTER');
        ELSE
        BEGIN
            SET @p=CHARINDEX(N'CREATE PROC',UPPER(@d));
            IF @p>0 SET @d=STUFF(@d,@p,6,N'ALTER');
            ELSE IF CHARINDEX(N'ALTER PROCEDURE',UPPER(@d))=0 AND CHARINDEX(N'ALTER PROC',UPPER(@d))=0
                THROW 64919,N'Không nhận ra CREATE/ALTER trong ComponentTem_Split.',1;
        END;
        EXEC sys.sp_executesql @d;
    END;

    /* Post-patch assertions: no direct split writer remains in either procedure. */
    IF CHARINDEX(N'/* 369_FG_ALLOCATOR */',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgHU_SplitMulti',N'P')))=0
       OR CHARINDEX(N'/* 369_COMPONENT_ALLOCATOR */',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentTem_Split',N'P')))=0
        THROW 64920,N'Kiểm tra marker sau vá thất bại; rollback migration.',1;
    IF CHARINDEX(N'usp_FVN_Tem_NextTemNo',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgHU_SplitMulti',N'P')))>0
        THROW 64921,N'FG split vẫn còn gọi trực tiếp NextTemNo.',1;

    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('369',N'Split HU QR allocator: FG and component remainder splits');
    COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='369';
GO
