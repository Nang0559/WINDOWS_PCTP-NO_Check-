-- Hoàn tác 352: khôi phục định nghĩa từ MES.FVN_QrReader352Backup cho module còn mang dấu /* 352 */.
-- Chỉ chạy khi KHÔNG còn HU nào dùng QR FVNFG| (reader cũ sẽ không đọc được) và công tắc tiền tố mới đang TẮT.
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65250,N'Chỉ chạy trong FVN_PCTP.',1;
IF OBJECT_ID(N'MES.FVN_QrReader352Backup',N'U') IS NULL THROW 65251,N'Không có bảng sao lưu 352.',1;
IF EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE IsLegacy=0 AND IsEmitted=1 AND Kind IN('COMPONENT','FG','WIP'))
    THROW 65252,N'Đang bật tiền tố mới (usp_FVN_QrPrefix_SetEmit ... 0 trước); không rollback reader khi còn phát tem mới.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_HandlingUnit WHERE QrPayload LIKE N'FVNFG|%')
    THROW 65253,N'Đã có HU mang QR FVNFG|; không rollback reader (tem đã in sẽ không quét được).',1;
GO
DECLARE @n sysname,@d nvarchar(max),@pos int,@cur nvarchar(max);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ModuleName,DefinitionBefore FROM MES.FVN_QrReader352Backup ORDER BY ModuleName;
OPEN c; FETCH NEXT FROM c INTO @n,@d;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @cur=OBJECT_DEFINITION(OBJECT_ID(@n,N'P'));
    IF @cur IS NULL OR CHARINDEX(N'/* 352 */',@cur)=0
        PRINT CONCAT(N'352 rollback: bỏ qua ',@n,N' (không còn dấu /* 352 */, có thể đã bị sửa sau đó).');
    ELSE
    BEGIN
        SET @pos=CHARINDEX(N'ALTER',UPPER(LEFT(@d,400)));
        IF @pos=0 BEGIN SET @pos=CHARINDEX(N'CREATE',UPPER(LEFT(@d,400))); IF @pos>0 SET @d=STUFF(@d,@pos,6,N'ALTER'); END;
        EXEC sys.sp_executesql @d;
        DELETE MES.FVN_QrReader352Backup WHERE ModuleName=@n;
    END;
    FETCH NEXT FROM c INTO @n,@d;
END;
CLOSE c; DEALLOCATE c;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='352';
GO
