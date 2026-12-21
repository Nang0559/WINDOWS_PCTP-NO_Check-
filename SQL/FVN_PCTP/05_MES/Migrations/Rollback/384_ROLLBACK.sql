/* Rollback 384: khôi phục các thủ tục/hàm/trigger từ MES.FVN_Backup384 và gỡ các đối tượng mới của 384.
   Fail-closed: chặn xóa bảng/cột mới nếu đã phát sinh dữ liệu nghiệp vụ (FVN_PackagingSpec, FVN_HandlingUnitRelation,
   FVN_HandlingUnitContent.Uom, FVN_HandlingUnit.PackageSpecCode/Version). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66990,N'Rollback 384 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='384')
    THROW 66991,N'Migration 384 chưa được ghi nhận.',1;
IF OBJECT_ID(N'MES.FVN_Backup384',N'U') IS NULL
    THROW 66992,N'Thiếu bảng sao lưu MES.FVN_Backup384; không thể khôi phục định nghĩa trước 384.',1;
IF OBJECT_ID(N'MES.FVN_PackagingSpec',N'U') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_PackagingSpec)
    THROW 66993,N'ROLLBACK BLOCKED: MES.FVN_PackagingSpec đã có dữ liệu (hãy kiểm tra/rollback 385 trước hoặc dùng forward-fix).',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnitRelation',N'U') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitRelation)
    THROW 66994,N'ROLLBACK BLOCKED: MES.FVN_HandlingUnitRelation đã có dữ liệu pack/unpack. Dùng forward-fix.',1;
IF COL_LENGTH(N'MES.FVN_HandlingUnitContent',N'Uom') IS NOT NULL AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnitContent WHERE Uom IS NOT NULL)
    THROW 66995,N'ROLLBACK BLOCKED: MES.FVN_HandlingUnitContent.Uom đã có dữ liệu. Dùng forward-fix.',1;
IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'PackageSpecCode') IS NOT NULL
   AND EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE PackageSpecCode IS NOT NULL OR PackageSpecVersion IS NOT NULL)
    THROW 66996,N'ROLLBACK BLOCKED: MES.FVN_HandlingUnit.PackageSpecCode/Version đã có dữ liệu. Dùng forward-fix.',1;
GO

BEGIN TRY
    BEGIN TRANSACTION;

    /* 1. Khôi phục toàn bộ proc / function / trigger từ MES.FVN_Backup384 */
    DECLARE @Name nvarchar(300),@Kind nvarchar(12),@Def nvarchar(max),@Up nvarchar(max),@p int,@q int,@found int,@kw nvarchar(12);
    DECLARE rc CURSOR LOCAL FAST_FORWARD FOR
        SELECT ObjectName,ObjectKind,DefinitionBefore FROM MES.FVN_Backup384 ORDER BY ObjectKind,ObjectName;
    OPEN rc; FETCH NEXT FROM rc INTO @Name,@Kind,@Def;
    WHILE @@FETCH_STATUS=0
    BEGIN
        IF OBJECT_ID(@Name) IS NOT NULL AND @Def IS NOT NULL
        BEGIN
            SET @kw=CASE @Kind WHEN N'trigger' THEN N'TRIGGER' WHEN N'function' THEN N'FUNCTION' ELSE N'PROC' END;
            SET @Up=UPPER(@Def); SET @p=1; SET @found=0;
            WHILE 1=1
            BEGIN
                SET @p=CHARINDEX(N'CREATE',@Up,@p);
                IF @p=0 BREAK;
                SET @q=@p+6;
                WHILE SUBSTRING(@Up,@q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @q+=1;
                IF SUBSTRING(@Up,@q,LEN(@kw))=@kw BEGIN SET @found=@p; BREAK; END;
                SET @p+=6;
            END;
            IF @found>0 SET @Def=STUFF(@Def,@found,6,N'ALTER');
            EXEC sys.sp_executesql @Def;
        END;
        FETCH NEXT FROM rc INTO @Name,@Kind,@Def;
    END;
    CLOSE rc; DEALLOCATE rc;

    /* 2. Gỡ các thủ tục mới của Phần B */
    IF OBJECT_ID(N'MES.usp_FVN_Label_History',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Label_History;
    IF OBJECT_ID(N'MES.usp_FVN_Label_ResolveV1',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_Label_ResolveV1;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Unpack',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_Unpack;
    IF OBJECT_ID(N'MES.usp_FVN_HandlingUnit_Pack',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_HandlingUnit_Pack;
    IF OBJECT_ID(N'MES.usp_FVN_PackagingSpec_Resolve',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_PackagingSpec_Resolve;
    IF OBJECT_ID(N'MES.usp_FVN_PackagingSpec_Upsert',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_PackagingSpec_Upsert;

    /* 3. Gỡ bảng/index/ràng buộc/cột mới của Phần B */
    IF OBJECT_ID(N'MES.FVN_HandlingUnitRelation',N'U') IS NOT NULL DROP TABLE MES.FVN_HandlingUnitRelation;
    IF OBJECT_ID(N'MES.FVN_PackagingSpec',N'U') IS NOT NULL DROP TABLE MES.FVN_PackagingSpec;

    IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HandlingUnit_PackageSpecPair' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnit'))
        ALTER TABLE MES.FVN_HandlingUnit DROP CONSTRAINT CK_FVN_HandlingUnit_PackageSpecPair;
    IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'PackageSpecVersion') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnit DROP COLUMN PackageSpecVersion;
    IF COL_LENGTH(N'MES.FVN_HandlingUnit',N'PackageSpecCode') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnit DROP COLUMN PackageSpecCode;

    IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_HUContent_UomClean' AND parent_object_id=OBJECT_ID(N'MES.FVN_HandlingUnitContent'))
        ALTER TABLE MES.FVN_HandlingUnitContent DROP CONSTRAINT CK_FVN_HUContent_UomClean;
    IF COL_LENGTH(N'MES.FVN_HandlingUnitContent',N'Uom') IS NOT NULL
        ALTER TABLE MES.FVN_HandlingUnitContent DROP COLUMN Uom;

    /* 4. Gỡ ghi nhận migration 384 (giữ MES.FVN_Backup384 để đối chiếu lịch sử) */
    DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='384';

    COMMIT TRANSACTION;
    SELECT N'384 rollback complete; MES.FVN_Backup384 retained for audit.' AS Result;
END TRY
BEGIN CATCH
    IF CURSOR_STATUS('local','rc')>=0 CLOSE rc;
    IF CURSOR_STATUS('local','rc')>-3 DEALLOCATE rc;
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
