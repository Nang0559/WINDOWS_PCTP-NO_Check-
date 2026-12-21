/* Rollback 391: trả DestinationRule_Save và Distribution_Save về định nghĩa trước 391 (lấy từ MES.FVN_Migration391Backup).
   Cột FVN_ProductionPackSpec.QtyPerPallet chỉ được trả về NOT NULL khi KHÔNG còn dòng nào NULL; nếu còn, script dừng ở bước đó
   (hai thủ tục đã được trả về bản cũ nên không còn nhận dòng không có quy cách palet). Không xóa dữ liệu. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67230,N'Chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='391') THROW 67231,N'391 chưa được áp dụng.',1;
IF OBJECT_ID(N'MES.FVN_Migration391Backup',N'U') IS NULL THROW 67232,N'Thiếu MES.FVN_Migration391Backup; không thể rollback tự động.',1;
GO
DECLARE @name sysname,@def nvarchar(max),@pk int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ModuleName,DefinitionBefore FROM MES.FVN_Migration391Backup;
OPEN c; FETCH NEXT FROM c INTO @name,@def;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @pk=CHARINDEX(N'PROCEDURE',@def);
    IF @pk=0 THROW 67233,N'Bản sao lưu không có từ khóa PROCEDURE.',1;
    EXEC(N'ALTER '+SUBSTRING(@def,@pk,2147483647));
    FETCH NEXT FROM c INTO @name,@def;
END
CLOSE c; DEALLOCATE c;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_ProductionPackSpec WHERE QtyPerPallet IS NULL)
BEGIN
    ALTER TABLE MES.FVN_ProductionPackSpec DROP CONSTRAINT CK_MES_FVN_ProductionPackSpec_Qty;
    ALTER TABLE MES.FVN_ProductionPackSpec ALTER COLUMN QtyPerPallet int NOT NULL;
    ALTER TABLE MES.FVN_ProductionPackSpec WITH CHECK ADD CONSTRAINT CK_MES_FVN_ProductionPackSpec_Qty
        CHECK (QtyPerCarton BETWEEN 1 AND 9999 AND QtyPerPallet BETWEEN 1 AND 9999);
END
ELSE PRINT N'Còn mã hàng không có SL / palet trong FVN_ProductionPackSpec: giữ cột NULL được; hai thủ tục đã trả về bản cũ.';
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='391';
PRINT N'Đã rollback 391.';
GO
